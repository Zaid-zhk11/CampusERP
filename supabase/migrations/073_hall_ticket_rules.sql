-- =============================================================================================
-- 073 - Hall ticket rule table and multi-reason eligibility checks
-- =============================================================================================
-- Engine 2 (Logic & Rule):
--   1. Moves the minimum hall ticket attendance threshold into `public.hall_ticket_rule`
--      so it is configurable instead of hardcoded.
--   2. Adds `sims_private.student_term_attendance_pct(student_id, academic_term_id)` to
--      compute a student's overall attendance percentage across conducted sessions in a term.
--   3. Updates `public.svc_request_create` so `HALL_TICKET` collects every failing business
--      rule (registration, EXAMINATION hold, attendance threshold, duplicate open request)
--      into a single ERRCODE `45000` message instead of stopping at the first failure.
--
-- Auth (42501) and input-shape (22023) checks still fail fast. The existing
-- `unique_violation` handler on INSERT is kept to guard against concurrent duplicates.
-- Migrations 017, 019 and 021 are generated files and are intentionally left untouched.
-- =============================================================================================

CREATE TABLE IF NOT EXISTS public.hall_ticket_rule (
    rule_code text PRIMARY KEY,
    min_attendance_pct numeric(5,2) NOT NULL
        CHECK (min_attendance_pct >= 0 AND min_attendance_pct <= 100),
    require_attendance boolean NOT NULL DEFAULT true,
    description text,
    is_active boolean NOT NULL DEFAULT true,
    updated_at timestamp with time zone NOT NULL DEFAULT CURRENT_TIMESTAMP
);

DROP TRIGGER IF EXISTS trg_hall_ticket_rule_updated_at ON public.hall_ticket_rule;
CREATE TRIGGER trg_hall_ticket_rule_updated_at
    BEFORE UPDATE ON public.hall_ticket_rule
    FOR EACH ROW
    EXECUTE FUNCTION public.sims_touch_updated_at();

INSERT INTO public.hall_ticket_rule (rule_code, min_attendance_pct, require_attendance, description)
VALUES (
    'DEFAULT',
    75.00,
    true,
    'Minimum overall term attendance percentage required to request a hall ticket.'
)
ON CONFLICT (rule_code) DO NOTHING;

ALTER TABLE public.hall_ticket_rule ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS hall_ticket_rule_select ON public.hall_ticket_rule;
CREATE POLICY hall_ticket_rule_select
    ON public.hall_ticket_rule
    AS PERMISSIVE
    FOR SELECT
    TO authenticated
    USING (sims_private.current_user_id() IS NOT NULL);

DROP POLICY IF EXISTS hall_ticket_rule_manage ON public.hall_ticket_rule;
CREATE POLICY hall_ticket_rule_manage
    ON public.hall_ticket_rule
    AS PERMISSIVE
    FOR ALL
    TO authenticated
    USING (sims_private.can_global(ARRAY['DOCUMENT.ALL.CONFIGURE']::text[]))
    WITH CHECK (sims_private.can_global(ARRAY['DOCUMENT.ALL.CONFIGURE']::text[]));

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.hall_ticket_rule TO authenticated;
GRANT ALL ON TABLE public.hall_ticket_rule TO postgres, service_role;

CREATE OR REPLACE FUNCTION sims_private.student_term_attendance_pct(
    p_student_id bigint,
    p_term_id bigint
)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
    SELECT CASE
        WHEN count(cs.class_session_id) = 0 THEN NULL
        ELSE round(
            100.0 * count(*) FILTER (WHERE st.counts_as_present) / count(cs.class_session_id),
            2
        )
    END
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
    WHERE e.student_id = p_student_id;
$function$;

REVOKE EXECUTE ON FUNCTION sims_private.student_term_attendance_pct(bigint, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION sims_private.student_term_attendance_pct(bigint, bigint) TO postgres, service_role;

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
    v_has_reg boolean;
    v_att_pct numeric;
    v_min_att numeric(5,2);
    v_req_att boolean;
    v_reasons text[] := ARRAY[]::text[];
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

        SELECT EXISTS (
            SELECT 1
            FROM student_term_registration tr
            JOIN student_programme_enrolment e ON e.enrolment_id = tr.enrolment_id
            JOIN programme_term_offering o ON o.programme_term_offering_id = tr.programme_term_offering_id
            WHERE e.student_id = v_student
              AND o.academic_term_id = p_term_id
              AND tr.registration_status IN ('REGISTERED', 'APPROVED')
        ) INTO v_has_reg;

        IF NOT v_has_reg THEN
            v_reasons := array_append(
                v_reasons,
                'no REGISTERED or APPROVED registration in that academic term'
            );
        END IF;

        IF sims_private.fin_hold_active(v_student, 'EXAMINATION') THEN
            v_reasons := array_append(
                v_reasons,
                'blocked by a fee hold (examination) — please contact the fee office'
            );
        END IF;

        IF v_has_reg THEN
            SELECT r.min_attendance_pct, r.require_attendance
              INTO v_min_att, v_req_att
              FROM public.hall_ticket_rule r
             WHERE r.rule_code = 'DEFAULT'
               AND r.is_active;

            IF FOUND AND v_req_att THEN
                v_att_pct := sims_private.student_term_attendance_pct(v_student, p_term_id);
                IF v_att_pct IS NOT NULL AND v_att_pct < v_min_att THEN
                    v_reasons := array_append(
                        v_reasons,
                        format(
                            'attendance is %s%%, below the required %s%%',
                            to_char(v_att_pct, 'FM990.00'),
                            to_char(v_min_att, 'FM990.00')
                        )
                    );
                END IF;
            END IF;
        END IF;

        IF EXISTS (
            SELECT 1
            FROM sims_private.student_service_request sr
            WHERE sr.student_id = v_student
              AND sr.request_kind = 'HALL_TICKET'
              AND COALESCE(sr.academic_term_id, 0::bigint) = COALESCE(p_term_id, 0::bigint)
              AND sr.request_status IN ('SUBMITTED', 'APPROVED')
        ) THEN
            v_reasons := array_append(
                v_reasons,
                'an open hall ticket request already exists for that academic term'
            );
        END IF;

        IF cardinality(v_reasons) > 0 THEN
            RAISE EXCEPTION 'Cannot create hall ticket request: %', array_to_string(v_reasons, '; ')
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
