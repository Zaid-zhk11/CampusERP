-- =============================================================================================
-- 074 - enforce REPORTING.ALL.READ in global_search (gap G-1)
-- =============================================================================================
-- Engine 1 (Data & Integrity):
-- The REPORTING module (37) declares 11 permissions, but no RLS policy and no
-- function checked any of them (docs/RTM.md G-1, docs/RLS_SECURITY_MODEL.md S-1).
-- The /reporting page gates the screen in the UI only (canReadModule), and the
-- ten reporting views are security_invoker, so they inherit base-table RLS -
-- but public.global_search (migration 019) checked no permission code at all
-- and is granted to every authenticated caller, so the RPC could be called
-- directly over the API, bypassing the screen gate.
--
-- This migration redefines global_search with the same check every other
-- SECURITY DEFINER read RPC in 019 already makes, e.g. audit_get:
--     IF NOT sims_private.can_global(ARRAY['REPORTING.ALL.READ'])
--     THEN RAISE EXCEPTION 'Not authorised (REPORTING.ALL.READ)' USING ERRCODE = '42501';
--
-- The function deliberately stays SECURITY INVOKER (no DEFINER change), so
-- the rows it returns are still decided by each base table's own row level
-- policies; the only change is the permission gate. The search body is
-- otherwise identical to migration 019, and CREATE OR REPLACE preserves the
-- EXECUTE grants from migration 021. Migration 073 is already used by the
-- Engine 2 branch (hall_ticket_rule), hence 074.
-- =============================================================================================

CREATE OR REPLACE FUNCTION public.global_search(p_q text, p_limit integer DEFAULT 8)
RETURNS TABLE(kind text, id bigint, title text, subtitle text)
LANGUAGE plpgsql
STABLE
SET search_path TO 'public', 'pg_temp'
AS $function$
#variable_conflict use_column
BEGIN
    IF NOT sims_private.can_global(ARRAY['REPORTING.ALL.READ']::text[]) THEN
        RAISE EXCEPTION 'Not authorised (REPORTING.ALL.READ)' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH q AS (SELECT '%' || replace(replace(replace(lower(btrim(COALESCE(p_q, ''))), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat, length(btrim(COALESCE(p_q, ''))) AS n, LEAST(GREATEST(p_limit, 1), 25) AS lim)
    SELECT * FROM (
        (SELECT 'student'::text, s.student_id::bigint, s.display_name::text, s.student_number::text FROM student s, q WHERE q.n >= 2 AND (lower(s.display_name) LIKE q.pat OR lower(s.student_number) LIKE q.pat) ORDER BY s.display_name LIMIT (SELECT lim FROM q))
        UNION ALL
        (SELECT 'employee'::text, e.employee_id::bigint, e.display_name::text, e.employee_number::text FROM employee e, q WHERE q.n >= 2 AND (lower(e.display_name) LIKE q.pat OR lower(e.employee_number) LIKE q.pat) ORDER BY e.display_name LIMIT (SELECT lim FROM q))
        UNION ALL
        (SELECT 'course'::text, c.course_id::bigint, c.course_title::text, c.course_code::text FROM course_catalog c, q WHERE q.n >= 2 AND (lower(c.course_title) LIKE q.pat OR lower(c.course_code) LIKE q.pat) ORDER BY c.course_title LIMIT (SELECT lim FROM q))
        UNION ALL
        (SELECT 'programme'::text, p.programme_id::bigint, p.programme_name::text, p.programme_code::text FROM programme p, q WHERE q.n >= 2 AND (lower(p.programme_name) LIKE q.pat OR lower(p.programme_code) LIKE q.pat) ORDER BY p.programme_name LIMIT (SELECT lim FROM q))
        UNION ALL
        (SELECT 'department'::text, d.department_id::bigint, d.department_name::text, d.department_code::text FROM department d, q WHERE q.n >= 2 AND (lower(d.department_name) LIKE q.pat OR lower(d.department_code) LIKE q.pat) ORDER BY d.department_name LIMIT (SELECT lim FROM q))
    ) r;
END;
$function$;
