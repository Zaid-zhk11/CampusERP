# Engine 1 · Data & Integrity

**Subject:** Database Management Systems · **Owner:** Member 1 · **Branch:** `engine-1-data-integrity`

This branch is where Member 1 works on the database. It holds the whole project, so the app still runs (`npm run demo`), but changes made here should stay inside the files listed below. Open a pull request into `main` when a change is ready; Member 4 reviews and merges it.

## Job

Make sure bad data cannot get in, even if the form is skipped: tables, keys, constraints, triggers, row-level security, the audit trail and the demo data.

## Files this engine owns

| Path | What it is |
| --- | --- |
| `supabase/migrations/001…072` | The schema, applied in order. `001` tables and keys, `017` helper functions, `018` policies, `020` triggers, `064` reference data |
| `supabase/demo/demo-data.sql` | Demo data snapshot loaded by `npm run demo` |
| `tools/seed_demo.sql` | The script the demo data was built from |
| `supabase/config.toml` | Local database settings |
| `docs/SCHEMA.md`, `docs/RLS_SECURITY_MODEL.md`, `docs/RLS_POLICY_MAP.md` | Schema and policy documentation |

## What it gives the other engines

- **To Engine 2:** tables, foreign keys and CHECK constraints the rule functions rely on, such as `student_financial_hold.hold_type` limited to a fixed list.
- **To Engine 3:** rows filtered by row-level security, so a page never receives rows the user may not see.
- **To Engine 4:** a schema that builds from scratch (tested with PGlite in `tests/db`).

## What it receives

- From Engine 2: INSERT and UPDATE statements inside rule functions, in one transaction.

## The one rule, from this engine's side

`student_service_request` lives in the private schema `sims_private`. The API cannot reach it; only `svc_request_create` and `svc_request_decide` can write it. Triggers `sims_guard_term_registration_hold` and `sims_guard_certificate_hold` refuse registrations and certificates while a fee hold is active, even through a direct insert.

## Data integrity checklist

Before opening a pull request, confirm the schema still guarantees:

- **Keys and references:** primary and foreign keys hold, so a row can never point at a parent that does not exist.
- **Constraints:** CHECK constraints reject invalid values (for example the fixed list on `student_financial_hold.hold_type`) even when the form is bypassed.
- **Row-level security:** every public table has policies, so Engine 3 only ever receives rows the signed-in user may see.
- **Guard triggers:** `sims_guard_term_registration_hold` and `sims_guard_certificate_hold` refuse registrations and certificates while a fee hold is active, including on direct inserts.
- **Private writes:** `student_service_request` stays in `sims_private`, writable only through `svc_request_create` and `svc_request_decide` (Engine 2).
- **Audit trail:** schema writes are recorded, and the demo data (`supabase/demo/demo-data.sql`) still loads from scratch via `npm run demo`.

## Check your work

```
npm run test:db
```
