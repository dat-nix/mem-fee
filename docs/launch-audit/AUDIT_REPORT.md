# Member Fee Post-Remediation Audit

**Review date:** 2026-11-15  
**Launch verdict:** **NO-GO**  
**Scope:** Rechecked the audit docs, current source, and forward migrations. The remediation now changes application code, adds five forward migrations, and includes local integration tests through migration `20261115080000`. It did not access staging/production, send real email, or use real member/payment data.

## Executive summary

The previous P1 remediation remains locally verified. This update also fixes the CSV preview/commit mismatch: references and validated row payloads are generated once, held server-side behind a short-lived manager-bound token, checked against collection and roster revisions, and committed atomically through the existing insert-only RPC. Preview references now match database records in local integration tests, including concurrent retries.

Launch remains NO-GO. Fallback statement locators are still manually entered and can describe the same transfer differently; the second review reduces risk but cannot mathematically prove the bank’s identity. External Resend behavior, staging RLS/auth/storage, production migration/backfill, mobile browser behavior, and the staging pilot remain unverified.

## Architecture and verification boundary

- Next.js 16 App Router / TypeScript, Bun, Supabase Postgres/Auth/Storage, Resend, optional shared Upstash Redis.
- New forward migrations: `20261115040000_member_fee_p1_remediation.sql`, `20261115050000_member_fee_confirmation_alias_fix.sql`, `20261115060000_member_fee_resubmission_selection_and_fallback_guard.sql`, `20261115070000_member_fee_reject_fallback_and_resubmit.sql`, and `20261115080000_member_fee_import_preview_commit.sql`. Earlier applied migrations were not edited.
- Server manager routes use `requireMemberFeeManager`; the security-definer review/claim RPCs recheck enabled manager membership. New RPC execution remains revoked from `anon` and `authenticated` and granted to `service_role`.
- Local stack reported migrations through `20261115080000`. This is local evidence only.

## Finding status legend

`fixed` means implemented and supported by the listed local checks; it does not imply staging or production verification. `partially fixed` means a known limitation remains. `open` means current behavior still violates a requirement. `not verified` means the behavior requires unavailable environment evidence.

## Recheck of prior audit findings

| Finding | Severity | Status | Current evidence and verification | Remaining risk |
|---|---|---|---|---|
| P1-01 Lifecycle/deadline/configuration | P1 | Partially fixed | Draft/open/closed lifecycle and locked financial settings remain in `20261115020000`; closed submissions remain reviewable. Local integration verifies confirmation after close. | Lifecycle/opening concurrency and hosted migration/backfill were not tested in this sprint. |
| P1-02 Bank evidence/deduplication | P1 | Partially fixed | New receiving-account fields, scoped unique indexes and two-manager fallback path in `20261115040000`; database tests cover duplicates and races. | Fallback locator can be mis-entered or refer to the same transfer using a different locator. Second-person review is a control, not proof of uniqueness. |
| P1-03 Reminders | P1 | Partially fixed | Claims lock the member, recheck current status, and serialize concurrent attempts. `sending`/`unknown` cannot expire into automatic retry; provider errors are classified as definite failure only with an HTTP 4xx response. | Resend acceptance and database recording remain separate. If accepted but not recorded, a manager must inspect provider evidence and reconcile; this is an at-least-once delivery boundary. No Resend staging test. |
| P1-04 CSV preview/roster correction | P1 | Fixed locally | Exact generated references and normalized payload are displayed from the server-stored preview; one-use token is bound to manager, collection configuration revision and roster revision. Commit reuses that payload and the existing insert-only transaction. Unit/database tests cover consistency, staleness, replay, duplicate data, rollback and concurrent use. | Hosted concurrency and import role policies remain unverified. CSV preview displays the first 200 rows and reports truncation; all invalid-row errors are listed. |
| P1-05 Production config gates | P1 | Partially fixed | Build passed with synthetic local-only values; shared Redis remains required in production. | No deployed secrets, Resend, Redis, edge headers or production startup were verified. |
| P2-01 Historical fee drift | P2 | Partially fixed | Existing per-submission fee snapshots and export logic remain. | Production backfill/totals not reconciled. |
| P2-02 Audit history | P1 | Partially fixed | This sprint adds audit events for resubmission authorization, replacement proof, transaction association/verification, confirmation and reminder start/outcome/reconciliation. New tests verify audit role grants. | Database owner/superuser can disable triggers or alter records. Audit is append-only for ordinary app roles, not tamper-proof against privileged operators. Existing unrelated legacy mutators may still bypass events. |
| P2-03 Rejection/resubmission | P1 | Fixed locally | Rejection records explicit request timestamp/actor/reason. Closed replacement must reference that rejected submission and verified member challenge. Local SQL test verifies repeated linked replacements preserve history. | Staging email/member flow not verified. |
| P2-04 Admin status/review UX | P2 | Partially fixed | Admin can perform a distinct second review of fallback evidence; detail includes account, period, locator, amount, description, counterparty and proof. | No narrow viewport browser check; Chromium was unavailable in the prior review. |
| P2-05 Auth callback code logging | P2 | Not verified | No edge log redaction configuration was available. | Hosted access/referrer logs may retain callback codes. |
| P2-06 Shared rate limiting | P2 | Partially fixed | Production code requires shared Redis. | Deployed Redis and trusted proxy configuration were not tested. |
| P2-07 CSP/headers | P2 | Partially fixed | Production build succeeds; existing CSP remains. | `unsafe-inline` remains and edge behavior is unverified. |

## Remediation findings

| ID | Severity | Status | Relevant files/migrations and verification | Remaining risk |
|---|---|---|---|---|
| R-01 Closed-period replacement proof | P1 | Fixed locally | `20261115040000_member_fee_p1_remediation.sql`, `20261115060000_member_fee_resubmission_selection_and_fallback_guard.sql`, and `20261115070000_member_fee_reject_fallback_and_resubmit.sql` preserve proof/transaction history and allow closed-period replacement only for the explicitly requested existing member/submission relationship. `src/app/api/member-fee/submit/route.ts`, `src/app/member-fee-form.tsx`, `src/app/admin/admin-dashboard.tsx`. Local DB tests cover new-after-close rejection, missing request, wrong member, unauthorized manager, repeat replacement, fallback rejection, and replacement resubmission. | API/database integration passed locally; actual email/member browser flow not staged. |
| R-02 Stable bank transaction ID scope | P1 | Fixed | Migration adds bank/account snapshots and unique index on normalized bank + receiving account + normalized transaction ID. SQL suite verifies duplicate within account is rejected and same ID is accepted for a different receiving account. | Existing production duplicate IDs may make index creation fail safely; reconcile before applying migration. |
| R-03 Fallback transaction identity | P1 | Partially fixed | Migrations `20261115040000` and `20261115070000` store receiving bank/account, statement-period dates, locator, transaction time, amount, description, counterparty, attestation and review state. Scoped uniqueness blocks an identical locator/period/account while an association is active; rejected associations remain historical and do not prevent retry against replacement proof. A distinct enabled manager must review. UI provides a reject/request-new-proof action when fallback identity cannot be established. | A free-form locator is not bank-authenticated. Different period boundaries or alternate row labels may represent the same transaction; second review cannot establish absolute uniqueness. Do not confirm without a specific independently inspectable statement row. |
| R-04 Confirmation atomicity and concurrency | P1 | Fixed locally | `member_fee_confirm_submission` locks submission/member, verifies enabled manager and attestation, inserts transaction, updates payment/member, and writes audit in one transaction. `20261115060000` checks fallback data; `20261115070000` preserves/rejects fallback associations; `20261115050000` fixes ambiguous updates. Separate Postgres sessions tested both transaction reuse across submissions and same-submission confirmation races; injected failure tested rollback. | Hosted role setup, connection behavior and production data remain unverified. |
| R-05 Reminder race/recovery | P1 | Partially fixed | Migration serializes claim by member, excludes confirmed/currently ineligible status, blocks unresolved `sending`/`unknown`, and records starts/outcomes. `src/app/api/member-fee/admin/reminders/route.ts` marks ambiguous provider results unknown; manager reconciliation requires a reason and is audited. Integration suite exercises concurrent claims, confirmed exclusion, failure, unresolved quarantine, reconciliation and cooldown. | Resend/database dual-write remains at-least-once. A delivered email whose finish RPC fails needs provider-log reconciliation; staging Resend failure behavior is unverified. |
| R-06 Audit event coverage and access | P1 | Partially fixed | Migration emits requested action events; `actor_kind` records verified member proof replacement without misattributing the member to a manager. Tests inspect RLS, role grants, and no ordinary app update/delete access to audit events. | Superuser/owner can bypass the trigger; audit event coverage for legacy unrelated mutation RPCs remains incomplete. No reversal flow exists. |
| R-07 Function/RLS authorization | P1 | Fixed locally | Integration SQL checks RLS on proofs, transactions, reminders and audit tables; denies browser table access and anon/authenticated execution of submission/confirmation RPCs; verifies service role grants and enabled-manager rejection. | Does not prove hosted Supabase policies or manager route sessions in staging/production. |
| R-08 CSV preview/commit consistency | P1 | Fixed locally | `src/lib/member-fee-csv.ts` prepares one normalized row payload, generated reference and validation result. `src/app/api/member-fee/admin/import/route.ts` hashes an opaque random token and persists the exact payload; commit submits only the token. `src/app/admin/admin-dashboard.tsx` shows all committed fields and references; source CSV “No” is labelled not stored. Migration `20261115080000_member_fee_import_preview_commit.sql` adds collection-config/roster revisions, private preview storage, manager-bound creation/commit RPCs, serialization, expiry, idempotent replay and revokes direct service-role access to the underlying import RPC. Local Vitest and Postgres tests cover reference parity, repeated previews, expiration, manager binding, config/roster staleness, duplicate import, rollback and concurrent token commits. | Local only. Hosted RLS, request body limits/timeout, Supabase RPC behavior, and deployment migration compatibility still require staging. Expired preview payload cleanup is opportunistic on later preview activity; token use itself is denied after 15 minutes. |

## Transaction locator limitations

- Stable IDs are normalized and unique within the stored receiving bank/account identity.
- Without a stable ID, the database uniquely rejects the same normalized locator for the same receiving bank/account and exact statement-period dates.
- The database cannot determine whether two different manually entered locators refer to one transaction, or whether two overlapping statement periods describe one row. Amount/date/description/counterparty are supporting details, not a unique key.
- Therefore fallback confirmation is staged: first manager records and attests the observed bank row; a different enabled manager independently reopens the banking app, checks the proof and statement row, then confirms. When either reviewer cannot identify one specific row, the payment remains pending.

## Tests and local checks

- `bun test`: **13 passed, 0 failed, 42 assertions**.
- `bash scripts/test-member-fee-db.sh`: passed against local Supabase Postgres with synthetic-only fixture records; sequential SQL assertions passed.
- Concurrency method: the script opened separate `docker exec ... psql` sessions, held each successful call’s transaction open with `pg_sleep`, and overlapped the competing call. Tested same bank ID across two submissions (one commit), same submission/two managers (one commit), and same member/category reminder claim (one attempt).
- Also tested duplicate stable ID, duplicate scoped fallback locator, different receiving account scope, same-reviewer fallback rejection, distinct-reviewer fallback success, invalid amount, forced later-step failure rollback, closed collection confirmation, replacement authorization/history, confirmed reminder exclusion, failed/unknown reminder outcomes, and audit/RLS grants.
- Also tested fallback transaction rejection with its association retained, explicit resubmission after closure, reuse of its locator only after rejection, distinct-manager confirmation of the replacement, and audit event retention.
- CSV import DB assertions verify exact committed reference/payload, preview supersession, expired and cross-manager token rejection, safe idempotent replay, duplicate-email rejection, stale config/roster rejection, and full rollback after a later-row unique-reference failure. Concurrent independent sessions submitted the same preview token; both observed the same idempotent result and exactly one member row was committed.
- `bun run type-check`: passed.
- `bun audit`: no vulnerabilities found.
- `bun run build`: passed with synthetic local-only environment values.
- `./node_modules/.bin/supabase migration list --local`: migrations through `20261115080000` listed on local Supabase.
- Lint: no lint script is configured in `package.json`.
- The DB test runner restores the prior local active collection and removes its synthetic users, members, submissions, bank/reminder rows, and audit events. Cleanup was checked after the run.

## Locally verified, staging verified, production verified

| Level | Evidence |
|---|---|
| Locally verified | Source and migration inspection, 13 unit tests, local Postgres SQL/RLS and concurrent-session tests, type check, audit, build, migration list through `20261115080000`. |
| Staging verified | None. No staging deployment, Resend provider, browser/member pilot, or hosted role tests were performed. |
| Production verified | None. No production database/configuration/data/email/bank records were accessed. |

## Launch verdict

**NO-GO.** The target code-level blockers are materially remediated and tested locally, but fallback identity remains a manual two-person control and all hosted behavior is unverified. Do not launch until migrations/backfill are reviewed against staging data, staging authorization/storage/Resend tests pass, unresolved reminder recovery is rehearsed, and EBMB completes a synthetic pilot. Existing CSV/mobile/logging findings also remain. Do not treat local Postgres tests as production verification.

See [`WORKFLOW_GAPS.md`](WORKFLOW_GAPS.md), [`LAUNCH_CHECKLIST.md`](LAUNCH_CHECKLIST.md), and [`SEVEN_DAY_PLAN.md`](SEVEN_DAY_PLAN.md) for remaining actions.
