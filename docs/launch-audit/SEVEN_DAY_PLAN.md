# Seven-Day Launch Readiness Plan — After P1 Remediation

**Status:** Code-level remediation and local Postgres race tests are complete. The plan below now focuses on validating the changes and closing remaining operational gaps. Seven days is conditional on staging, SES sandbox, Redis, database and EBMB access being available immediately. Verdict stays NO-GO until the pilot passes.

## Day 1 — Review migration and operating rules

**Completed locally:** Read current audit/source; added forward-only migrations through `20261115080000`, including fallback rejection/history and tokenized CSV preview/commit. No earlier applied migration was edited.

**Still needed:** DBA reviews the unique indexes against staging legacy rows, confirms receiving bank/account identity mapping, and reviews the fallback statement-period/locator convention. EBMB names two reviewers for fallback matches.

**Acceptance:** Migration can apply without deleting confirmed history; duplicate conflicts, if any, have an approved manual resolution plan.

## Day 2 — Closed resubmission and payment verification

**Completed locally:** Explicit request actor/time/reason; replacement chain; challenge/member binding; server and RPC closure enforcement; stable ID scope; fallback second-manager review; atomic transaction/payment/member/audit updates; fallback decline path preserves transaction history and permits a requested replacement.

**Still needed:** Staging test with two managers and a synthetic member: reject/request after close, verify by email, upload a replacement, inspect both proofs, confirm payment. Verify unauthorized members and disabled managers are denied.

**Acceptance:** Closed collections accept only a replacement for the specifically requested latest rejected submission; all prior submissions and proof references remain available.

## Day 3 — Confirmation races and audit coverage

**Completed locally:** Concurrent sessions tested same submission, same stable transaction on different submissions, and rollback after an injected later-step database failure. Local role tests check RLS/RPC grants/audit update-delete restrictions.

**Still needed:** Repeat races against staging with actual manager sessions. Inventory any remaining legacy service-role mutators that bypass audit records. Review owner/superuser override risk and backup/log retention.

**Acceptance:** Exactly one confirmation per submission and bank-account transaction under contention; action history contains request, replacement, transaction association/verification and confirmation events.

## Day 4 — Reminder delivery failure and recovery

**Completed locally:** Claim state is rechecked under lock; duplicate concurrent claims blocked; confirmed excluded; failed and unknown outcomes, cooldown and manager reconciliation tested. Ambiguous sends are not automatically retried.

**Still needed:** Run with SES sandbox/test provider. Test definite rejection, network timeout, accepted send with failed database finish, bounce/rejection visibility and manual evidence-based resolution. Record who owns unresolved attempts.

**Acceptance:** No silent retry of an unknown result; definite failures can be safely retried after reconciliation; sent reminders remain in cooldown.

## Day 5 — Remaining product/security gaps

**Completed locally:** CSV references are generated once and held with the validated payload behind an opaque, expiring, single-use manager token. Config/roster revision mismatch rejects commit; DB import remains transactional and insert-only. Unit and local Postgres tests cover stale previews, repeated/duplicate imports, rollback and concurrent retries.

**Still needed:** Run mobile member/admin flows at 320, 375 and 390 CSS px. Verify auth callback redaction, Redis across instances, CSP/TLS and private storage URLs. Staging must verify the import RPC grants and behavior.

**Likely areas:** `src/app/api/member-fee/admin/import/route.ts`, `src/app/admin/admin-dashboard.tsx`, `src/app/member-fee-form.tsx`, deployment logging/edge and storage configuration.

**Acceptance:** No horizontal overflow or broken member upload/review interaction; CSV values reviewed match committed data; hosted authorization and provider evidence captured.

## Day 6 — EBMB staging pilot

**Tasks:** Use synthetic roster, test bank configuration/QR and test email. Two admins complete draft/config review, open, member verification/submission, rejection, close, authorized replacement, stable/fallback transaction review, reminders, export and historical review. Run duplicate confirmation/claim races and reconcile an unknown reminder result.

**Dependencies:** Days 1–5 accepted; staging Supabase, test email, Redis, supported browser and EBMB participants.

**Acceptance:** No direct database edits or external spreadsheet needed for the normal process; all exceptions are visible and have a named operator.

## Day 7 — Go/no-go decision

**Tasks:** Re-run full tests, database integration/concurrency script, type check, dependency audit and production build on release commit. Review actual staging migration state, RLS/grants, historical totals, backup/restore, email evidence and operational runbook. Second-person-check real collection settings before any launch.

**Acceptance:** All P1 gates have staging evidence and EBMB sign-off. If any gate is open or fallback row identity cannot be independently verified, remain NO-GO and defer launch.

## Local verification already completed

- `bun test`: 13 passed, 0 failed, 42 assertions.
- `bash scripts/test-member-fee-db.sh`: sequential DB assertions plus four overlapping-session concurrency cases (same transaction, same payment, reminder claim, and idempotent preview import) passed.
- `bun run type-check`, `bun audit`, production build with synthetic local values, and local migration list through `20261115080000`: passed.
- No staging or production verification has been performed. Bank APIs, SePay, automated matching, scheduled reminders and native apps remain out of scope.
