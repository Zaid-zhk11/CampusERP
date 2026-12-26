-- =============================================================================================
-- 074 - Per-subject attendance check, programme rule overrides, HALL_TICKET hold & preview RPC
-- =============================================================================================
-- Engine 2 (Logic & Rule):
--   1. Moves `hall_ticket_rule` into `sims_private` (matching `sims_private.student_service_request`
--      and other internal rule/state tables) so the `public` surface and policy counts stay intact.
--   2. Adds optional `programme_id` override column to `sims_private.hall_ticket_rule` so a
--      programme can set its own active attendance threshold while falling back to `'DEFAULT'`.
--   3. Adds `sims_private.hall_ticket_evaluate(p_student_id, p_term_id)` as the single source
--      of truth for hall ticket eligibility:
--        - REGISTERED or APPROVED term registration
--        - No active EXAMINATION hold AND no active HALL_TICKET hold
--        - No existing open hall ticket request (SUBMITTED or APPROVED)
--        - Per-course attendance >= rule threshold (skips courses with 0 conducted sessions)
--   4. Exposes read-only `public.hall_ticket_eligibility(p_term_id, p_student_id)` so Engine 3
--      can display live eligibility reasons before submit.
--   5. Updates `public.svc_request_create` to delegate `HALL_TICKET` checks to
--      `sims_private.hall_ticket_evaluate` while keeping the `unique_violation` guard.
-- =============================================================================================

DROP POLICY IF EXISTS hall_ticket_rule_select ON public.hall_ticket_rule;
DROP POLICY IF EXISTS hall_ticket_rule_manage ON public.hall_ticket_rule;
ALTER TABLE public.hall_ticket_rule DISABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hall_ticket_rule FROM authenticated;
ALTER TABLE public.hall_ticket_rule SET SCHEMA sims_private;
GRANT ALL ON TABLE sims_private.hall_ticket_rule TO postgres, service_role;

ALTER TABLE sims_private.hall_ticket_rule
    ADD COLUMN IF NOT EXISTS programme_id integer REFERENCES public.programme(programme_id);

CREATE UNIQUE INDEX IF NOT EXISTS uq_hall_ticket_rule_programme_active
    ON sims_private.hall_ticket_rule (programme_id)
    WHERE programme_id IS NOT NULL AND is_active;

CREATE OR REPLACE FUNCTION sims_private.hall_ticket_evaluate(
    p_student_id bigint,
    p_term_id bigint
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_has_reg boolean;
    v_programme_id integer;
    v_rule_code text;
    v_min_att numeric(5,2);
    v_req_att boolean;
    v_overall_pct numeric;
    v_low_courses jsonb := '[]'::jsonb;
    v_low_summary text;
    v_reasons text[] := ARRAY[]::text[];
BEGIN
    SELECT pto.programme_id
      INTO v_programme_id
      FROM public.student_term_registration tr
      JOIN public.student_programme_enrolment e
        ON e.enrolment_id = tr.enrolment_id
      JOIN public.programme_term_offering pto
        ON pto.programme_term_offering_id = tr.programme_term_offering_id
     WHERE e.student_id = p_student_id
       AND pto.academic_term_id = p_term_id
       AND tr.registration_status IN ('REGISTERED', 'APPROVED')
     ORDER BY tr.term_registration_id DESC
     LIMIT 1;

    v_has_reg := FOUND;

    IF NOT v_has_reg THEN
        v_reasons := array_append(
            v_reasons,
            'no REGISTERED or APPROVED registration in that academic term'
        );
    END IF;

    IF sims_private.fin_hold_active(p_student_id, 'EXAMINATION') THEN
        v_reasons := array_append(
            v_reasons,
            'blocked by a fee hold (examination) — please contact the fee office'
        );
    END IF;

    IF sims_private.fin_hold_active(p_student_id, 'HALL_TICKET') THEN
        v_reasons := array_append(
            v_reasons,
            'blocked by a fee hold (hall ticket) — please contact the fee office'
        );
    END IF;

    SELECT r.rule_code, r.min_attendance_pct, r.require_attendance
      INTO v_rule_code, v_min_att, v_req_att
      FROM sims_private.hall_ticket_rule r
     WHERE r.is_active
       AND (
           (v_programme_id IS NOT NULL AND r.programme_id = v_programme_id)
           OR r.rule_code = 'DEFAULT'
       )
     ORDER BY CASE WHEN r.programme_id IS NOT NULL THEN 0 ELSE 1 END
     LIMIT 1;

    IF v_has_reg THEN
        v_overall_pct := sims_private.student_term_attendance_pct(p_student_id, p_term_id);

        IF v_rule_code IS NOT NULL AND v_req_att THEN
            WITH course_stats AS (
                SELECT
                    cc.course_code::text AS course_code,
                    cc.course_title::text AS course_title,
                    count(cs.class_session_id)::integer AS conducted,
                    count(*) FILTER (WHERE st.counts_as_present)::integer AS present,
                    round(
                        100.0 * count(*) FILTER (WHERE st.counts_as_present) / count(cs.class_session_id),
                        2
                    ) AS attendance_pct
                  FROM public.student_programme_enrolment e
                  JOIN public.student_term_registration tr
                    ON tr.enrolment_id = e.enrolment_id
                   AND tr.registration_status IN ('REGISTERED', 'APPROVED')
                  JOIN public.programme_term_offering pto
                    ON pto.programme_term_offering_id = tr.programme_term_offering_id
                   AND pto.academic_term_id = p_term_id
                  JOIN public.student_course_registration cr
                    ON cr.term_registration_id = tr.term_registration_id
                   AND cr.registration_status IN ('REGISTERED', 'APPROVED', 'COMPLETED')
                  JOIN public.course_offering co
                    ON co.course_offering_id = cr.course_offering_id
                  JOIN public.course_catalog cc
                    ON cc.course_id = co.course_id
                  JOIN public.course_offering_section_student r
                    ON r.course_registration_id = cr.course_registration_id
                   AND r.roster_status = 'ACTIVE'
                  JOIN public.class_session cs
                    ON cs.course_offering_section_id = r.course_offering_section_id
                   AND cs.session_status = 'CONDUCTED'
                  LEFT JOIN public.student_attendance a
                    ON a.class_session_id = cs.class_session_id
                   AND a.course_offering_section_student_id = r.course_offering_section_student_id
                  LEFT JOIN public.attendance_status st
                    ON st.attendance_status_id = a.attendance_status_id
                 WHERE e.student_id = p_student_id
                 GROUP BY cc.course_code, cc.course_title
                HAVING count(cs.class_session_id) > 0
            ),
            failing AS (
                SELECT *
                  FROM course_stats
                 WHERE attendance_pct < v_min_att
                 ORDER BY course_code
            )
            SELECT
                COALESCE(
                    jsonb_agg(
                        jsonb_build_object(
                            'course_code', f.course_code,
                            'course_title', f.course_title,
                            'conducted', f.conducted,
                            'present', f.present,
                            'attendance_pct', f.attendance_pct
                        )
                        ORDER BY f.course_code
                    ),
                    '[]'::jsonb
                ),
                string_agg(
                    format('%s (%s%%)', f.course_code, to_char(f.attendance_pct, 'FM990.00')),
                    ', '
                    ORDER BY f.course_code
                )
              INTO v_low_courses, v_low_summary
              FROM failing f;

            IF v_low_summary IS NOT NULL THEN
                v_reasons := array_append(
                    v_reasons,
                    format(
                        'attendance below the required %s%% in %s',
                        to_char(v_min_att, 'FM990.00'),
                        v_low_summary
                    )
                );
            END IF;
        END IF;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM sims_private.student_service_request sr
         WHERE sr.student_id = p_student_id
           AND sr.request_kind = 'HALL_TICKET'
           AND COALESCE(sr.academic_term_id, 0::bigint) = COALESCE(p_term_id, 0::bigint)
           AND sr.request_status IN ('SUBMITTED', 'APPROVED')
    ) THEN
        v_reasons := array_append(
            v_reasons,
            'an open hall ticket request already exists for that academic term'
        );
    END IF;

    RETURN jsonb_build_object(
        'eligible', cardinality(v_reasons) = 0,
        'has_registration', v_has_reg,
        'rule_code', v_rule_code,
        'min_attendance_pct', v_min_att,
        'require_attendance', COALESCE(v_req_att, false),
        'overall_attendance_pct', v_overall_pct,
        'low_attendance_courses', v_low_courses,
        'reasons', to_jsonb(v_reasons)
    );
END $function$;

REVOKE EXECUTE ON FUNCTION sims_private.hall_ticket_evaluate(bigint, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION sims_private.hall_ticket_evaluate(bigint, bigint) TO postgres, service_role;

CREATE OR REPLACE FUNCTION public.hall_ticket_eligibility(
    p_term_id bigint,
    p_student_id bigint DEFAULT NULL::bigint
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_student bigint := COALESCE(p_student_id, sims_private.current_student_id());
BEGIN
    IF v_student IS NULL OR NOT (
        sims_private.is_me_student(v_student)
        OR COALESCE(
            sims_private.can_student(
                ARRAY['DOCUMENT.ALL.READ', 'DOCUMENT.ALL.CREATE', 'DOCUMENT.ALL.APPROVE']::text[],
                v_student,
                false
            ),
            false
        )
    ) THEN
        RAISE EXCEPTION 'Not authorised (DOCUMENT.ALL.READ)' USING ERRCODE = '42501';
    END IF;

    IF p_term_id IS NULL THEN
        RAISE EXCEPTION 'Select the academic term for the hall ticket' USING ERRCODE = '22023';
    END IF;

    RETURN sims_private.hall_ticket_evaluate(v_student, p_term_id);
END $function$;

REVOKE EXECUTE ON FUNCTION public.hall_ticket_eligibility(bigint, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hall_ticket_eligibility(bigint, bigint) TO authenticated, postgres, service_role;

CREATE OR REPLACE FUNCTION public.svc_request_create(
    p_kind text,
    p_term_id bigint DEFAULT NULL::bigint,
    p_planned_date date DEFAULT NULL::date,
    p_detail text DEFAULT NULL::text,
    p_student_id bigint DEFAULT NULL::bigint
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_student bigint := COALESCE(p_student_id, sims_private.current_student_id());
    v_id bigint;
    v_eval jsonb;
    v_reason_text text;
BEGIN
    IF v_student IS NULL OR NOT (
        sims_private.is_me_student(v_student)
        OR COALESCE(sims_private.can_student(ARRAY['DOCUMENT.ALL.CREATE']::text[], v_student, true), false)
    ) THEN
        RAISE EXCEPTION 'Not authorised (DOCUMENT.ALL.CREATE)' USING ERRCODE = '42501';
    END IF;

    IF p_kind NOT IN ('HALL_TICKET', 'HOSTEL_CHECKOUT', 'GRADUATION') THEN
        RAISE EXCEPTION 'Unknown request kind' USING ERRCODE = '22023';
    END IF;

    IF length(COALESCE(p_detail, '')) > 500 THEN
        RAISE EXCEPTION 'The note is limited to 500 characters' USING ERRCODE = '22023';
    END IF;

    IF p_kind = 'HALL_TICKET' THEN
        IF p_term_id IS NULL THEN
            RAISE EXCEPTION 'Select the academic term for the hall ticket' USING ERRCODE = '22023';
        END IF;

        v_eval := sims_private.hall_ticket_evaluate(v_student, p_term_id);
        IF NOT (v_eval ->> 'eligible')::boolean THEN
            SELECT string_agg(r.value, '; ')
              INTO v_reason_text
              FROM jsonb_array_elements_text(v_eval -> 'reasons') AS r(value);
            RAISE EXCEPTION 'Cannot create hall ticket request: %', v_reason_text
                USING ERRCODE = '45000';
        END IF;
    ELSE
        p_term_id := NULL;
    END IF;

    IF p_kind = 'HOSTEL_CHECKOUT' AND (p_planned_date IS NULL OR p_planned_date < current_date) THEN
        RAISE EXCEPTION 'Give the planned check-out date (today or later)' USING ERRCODE = '22023';
    END IF;
    IF p_kind <> 'HOSTEL_CHECKOUT' THEN
        p_planned_date := NULL;
    END IF;

    IF p_kind <> 'HALL_TICKET' THEN
        PERFORM sims_private.svc_hold_check(v_student, p_kind, 'request');
    END IF;

    BEGIN
        INSERT INTO sims_private.student_service_request (
            request_number, request_kind, student_id, academic_term_id, planned_date, detail
        )
        VALUES (
            'SR-' || to_char(now(), 'YYYY') || '-' || lpad(nextval('sims_private.service_request_seq')::text, 6, '0'),
            p_kind,
            v_student,
            p_term_id,
            p_planned_date,
            NULLIF(btrim(p_detail), '')
        )
        RETURNING service_request_id INTO v_id;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'There is already an open request of this kind' USING ERRCODE = '45000';
    END;

    INSERT INTO activity_audit (user_id, module_code, action_code, entity_name, entity_id, details)
    VALUES (
        sims_private.current_user_id(),
        'DOCUMENT',
        'SERVICE_REQUESTED',
        'student_service_request',
        v_id::text,
        jsonb_build_object('kind', p_kind, 'student_id', v_student)
    );

    RETURN v_id;
END $function$;
