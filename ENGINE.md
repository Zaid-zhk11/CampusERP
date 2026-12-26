# Campus ERP — Four-Engine Guide

Combined reference for the four engine branches integrated into `main`:

- [Engine 1 · Data & Integrity](#engine-1--data--integrity) (`engine-1-data-integrity`)
- [Engine 2 · Logic & Rule](#engine-2--logic--rule) (`engine-2-logic-rule`)
- [Engine 3 · Interface & Access](#engine-3--interface--access) (`engine-3-interface-access`)
- [Engine 4 · Testing & Validation](#engine-4--testing--validation) (`engine-4-testing-validation`)

---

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

---

# Engine 2 · Logic & Rule

**Subject:** Data Structures & Programming · **Owner:** Member 2 · **Branch:** `engine-2-logic-rule`

This branch is where Member 2 works on the rules and calculations. It holds the whole project, so the app still runs (`npm run demo`), but changes made here should stay inside the files listed below. Open a pull request into `main` when a change is ready; Member 4 reviews and merges it.

## Job

Hold the main rules and calculations: the hall ticket rule, fee holds, results, the permission check, and the structures and algorithms in TypeScript.

## Files this engine owns

| Path | What it is |
| --- | --- |
| `supabase/migrations/017_identity_map_and_rbac_helpers.sql` | Rule helpers: `can_student`, `can_global`, `fin_hold_active`, `svc_hold_check` |
| `supabase/migrations/019_my_context_rpc.sql` | Read functions, including `my_context()` |
| `supabase/migrations/021_finance_rpcs.sql` | Write functions, including `svc_request_create` and `svc_request_decide` |
| `supabase/migrations/073_hall_ticket_rules.sql` | `hall_ticket_rule` table, term attendance helper, initial multi-reason `svc_request_create` |
| `supabase/migrations/074_hall_ticket_per_subject_and_preview.sql` | Moves `hall_ticket_rule` to `sims_private`, adds programme rule overrides, per-course attendance, `HALL_TICKET` hold check on create, `hall_ticket_eligibility` preview RPC |
| `src/features/structure/hierarchy.ts` | Institution hierarchy graph (`Map` adjacency list and edge lookup) |
| `src/components/command-palette.tsx` | Multi-token ranked page search (Ctrl K) |
| `src/lib/nav.ts` | Which sidebar items a user sees (set filter) |
| `src/features/calendar/calendar-documents.ts` | Calendar matrix and Word/PDF export |

Migrations 017, 019 and 021 are generated and shared with Engine 1; agree on changes there together and put new rule changes in additive migrations (073+).

## The one rule

`svc_request_create('HALL_TICKET', term)` (delegating to `sims_private.hall_ticket_evaluate`, also exposed read-only via `public.hall_ticket_eligibility`):

1. The caller is the student, or staff with `DOCUMENT.ALL.CREATE` over the student (`42501`).
2. The student has a `REGISTERED` or `APPROVED` registration in that term.
3. No active `EXAMINATION` or `HALL_TICKET` fee hold.
4. Per-course attendance meets the active `hall_ticket_rule` threshold (programme override if set, otherwise `'DEFAULT'` at `75.00%`; courses with 0 conducted sessions are skipped).
5. No other open hall ticket request (`SUBMITTED` or `APPROVED`; `unique_violation` guard retained for concurrency).

All failing business rules (2–5) are collected into one list and returned together as `ERRCODE = '45000'`.

`svc_request_decide` checks `DOCUMENT.ALL.APPROVE`, allows approve or reject only on SUBMITTED, needs a reason to reject, checks for a HALL_TICKET hold again on approve and issue, and issues `HT-YYYY-NNNNNN`.

## What it gives the other engines

- **To Engine 3:** a new id or reference number on success; on failure an error with a code (42501 not authorised, 22023 bad input, 45000 rule broken) and a message the page shows as is.

## Check your work

```
npm run test:unit
npm run test:db
```

---

# Engine 3 · Interface & Access

**Subject:** Web Technologies · **Owner:** Member 3 · **Branch:** `engine-3-interface-access`

This branch is where Member 3 works on the screens. It holds the whole project, so the app still runs (`npm run demo`), but changes made here should stay inside the files listed below. Open a pull request into `main` when a change is ready; Member 4 reviews and merges it.

## Job

Screens for each role, the requests they send, and making sure the server checks again. Nothing the browser says is trusted.

## Files this engine owns

| Path | What it is |
| --- | --- |
| `src/app/` | Every page (55), the sign-in pages, error and not-found pages |
| `src/components/` | App shell, sidebar, header, design system (`ui/`) |
| `src/features/*/…-client.tsx` | Forms and lists on each page |
| `src/proxy.ts` | Sends anyone without a session to sign-in |
| `src/lib/server-context.ts`, `src/lib/supabase/` | Loads the signed-in user, creates the database client |
| `src/app/globals.css` | Colours, type and spacing tokens |

## Request path

1. `src/proxy.ts` refreshes the session; no session → `/login`.
2. The page calls `requireContext()` → `my_context()` for the user, roles and readable modules.
3. The form checks the obvious things for a quick message.
4. It calls `supabase.rpc('svc_request_create', …)` with the user's token.
5. The database checks everything again (Engine 2).
6. Success → confirmation; refusal → the database's message in a red panel.

## What it gives and receives

- **Sends to Engine 2:** function calls with named arguments and the user's token, never a user id the browser chose.
- **Receives:** rows, ids, reference numbers, or an error message to show.

## Check your work

```
npm run lint
npm run typecheck
npm run test:e2e
```

---

# Engine 4 · Testing & Validation

**Subject:** Software Engineering & SDLC · **Owner:** Member 4 · **Branch:** `engine-4-testing-validation`

This branch is where Member 4 works on tests and documentation. It holds the whole project, so the app still runs (`npm run demo`), but changes made here should stay inside the files listed below. Member 4 also reviews the other engines' pull requests and merges them into `main`.

## Job

Prove the other three engines work, record what failed and why, and keep the version history and the report.

## Files this engine owns

| Path | What it is |
| --- | --- |
| `tests/unit/` | 97 unit tests (Vitest) |
| `tests/db/` | 90 database tests (Vitest + PGlite) |
| `tests/e2e/` | 114 browser tests (Playwright) |
| `vitest.config.ts`, `playwright.config.ts` | Test settings |
| `tools/validate/` | Validation scripts |
| `docs/RTM.md` | Requirements traceability |
| `docs/project-guide/` | The project guide (PDF), including the defect log |

## Boundary cases for the hall ticket rule

| # | Input | Expected |
| --- | --- | --- |
| T1 | Registered in the term, no holds | Saved as SUBMITTED |
| T2 | Not registered in that term | Refused: needs a registration |
| T3 | Registration only SUBMITTED | Refused: same as T2 |
| T4 | Active EXAMINATION hold | Refused: fee hold |
| T5 | Hold placed then released | Accepted |
| T6 | Second request while one is open | Refused: open request exists |
| T7 | Student sends another student's id to the API | Refused: not authorised |
| T8 | HALL_TICKET hold placed before approval | Approval refused |
| T9 | Reject with empty reason | Refused: reason required |

## Merge rule

A pull request into `main` is merged only when `npm run lint`, `npm run typecheck`, `npm test` and `npm run test:e2e` pass.

## Check your work

```
npm test
npm run test:e2e
```
