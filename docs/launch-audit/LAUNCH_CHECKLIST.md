# Member Fee Launch Checklist — P1 Remediation Sprint

**Review date:** 2026-11-15. **Current verdict: NO-GO.** Local code/database blockers are remediated and tested, but the staging pilot has not happened. Checked items below are local evidence only.

## Locally verified

- [x] `bun test`: 10 passed, 0 failed, 28 assertions.
- [x] `bun run type-check`: passed.
- [x] `bun audit`: no vulnerabilities found.
- [x] Production build with synthetic local-only variables: passed.
- [x] Local migrations through `20261115080000` are applied; a local migration list shows it applied.
- [x] CSV reference consistency: unit and database tests confirmed the visible generated reference equals the committed database value. Commit accepts only a manager-bound preview token; repeated previews supersede earlier tokens, and replay is idempotent.
- [x] CSV stale/duplicate/rollback checks: config and roster changes stale the preview; existing/duplicate members do not overwrite; late DB failure rolls back batch and token state; simultaneous token commits produce exactly one member row.
- [x] CSV validation and bounded input: shared validator produces preview payload; invalid rows receive actionable row-level messages, files are capped at 5 MiB and parser at 5,000 parsed rows; the first 200 member rows render and truncation is explicit.
- [x] Closed-period lifecycle integration: new closed-period submission rejected; no-request, wrong-member, unauthorized-manager replacement rejected; authorized repeated replacements link to and preserve prior submissions/proofs.
- [x] Stable transaction identity: duplicate ID rejected for the same receiving account; same ID accepted for a different receiving account.
- [x] Fallback identity: duplicate scoped statement locator rejected; first review does not confirm; same manager and unauthorized user cannot finalize; distinct enabled manager can finalize.
- [x] Fallback rejection recovery: explicit rejection preserves the old association; only then can the member submit replacement proof and the same locator be reviewed against it; audit history remains.
- [x] Atomic confirmation: closed-period confirmation, invalid data, forced later-step failure rollback, stable duplicate, and fallback review checked in local Postgres.
- [x] Real concurrency tests used overlapping Postgres sessions: duplicate bank ID across two submissions (one commit), two admins on one submission (one commit), and reminder claim (one attempt).
- [x] Reminder eligibility/recovery: confirmed member excluded; failed attempt recorded; unknown delivery blocks automatic retry; manager reconciliation and cooldown checked.
- [x] RLS/authorization assertions: workflow tables have RLS, browser-role reads/RPC execution are denied, service-role grants exist, audit update/delete unavailable to ordinary app roles.
- [x] Test runner cleanup: synthetic data removed and original local active collection restored after test run.
- [ ] Staging/production verification: none performed.
- [ ] Mobile browser run: still unverified; Chromium was unavailable in the previous viewport attempt.

## Remaining P1 launch gates

- [ ] **Migrations/backfill:** Review existing transaction ID collisions before creating scoped unique indexes in staging; review account backfill and production row counts without deleting confirmed records.
- [ ] **Closed resubmission:** Pilot member lookup, verification, post-close requested replacement, preserved old proof/history, and unauthorized cross-member attempts in staging.
- [ ] **Confirmation:** Run same-submission and same-transaction two-admin races against staging Postgres; verify exact manager sessions, transaction rollback, and confirmed-payment invariant.
- [ ] **Fallback locator procedure:** EBMB defines locator source and statement-period boundaries. Require two distinct managers to independently inspect the same bank row. Block confirmation if no specific row can be identified. Amount/date/description are not unique keys.
- [ ] **Reminder/Resend:** Test accepted, definite 4xx rejection, network/unknown outcome, successful-send/failed-finish reconciliation, bounce visibility, and manager resolution in a Resend test setup. Never automatically retry an unknown outcome.
- [ ] **Audit/access:** Verify route-level manager auth and RLS with anonymous, member, manager and disabled-manager identities. Inventory legacy privileged mutators; document that database owners can override audit triggers.
- [ ] **Staging pilot:** Have two EBMB admins and synthetic members complete the manual collection workflow without production data or real bulk email.
- [ ] **Other prior launch gaps:** Execute mobile member/admin flows at 320/375/390 CSS px; verify callback log redaction, Redis, TLS, CSP, backup/restore and export totals.

## Staging readiness (not verified)

- [ ] Apply migrations through `20261115080000` to isolated staging; inspect duplicate transaction IDs before migration and validate account-scoped unique indexes and import-preview table/RPC grants.
- [ ] Verify function execute grants and RLS using real anonymous/member/manager/disabled-manager role contexts. Confirm proof storage remains private and signed URLs expire as expected.
- [ ] Exercise open → close → existing submission review → requested replacement while closed. Confirm unrelated members remain blocked.
- [ ] Race two manager sessions on same submission and same bank transaction. Confirm one committed result and matching audit events.
- [ ] Verify fallback two-manager workflow and record EBMB’s actual statement locator procedure.
- [ ] Verify fallback rejection, retained transaction/history, post-close replacement, and re-review against the same bank row using two staging managers.
- [ ] Run reminder delivery/failure/reconciliation checks with Resend test infrastructure; retain delivery evidence.
- [ ] Test image upload and admin review in mobile browsers; check overflow, focus, touch targets and retry behavior.
- [ ] Import the synthetic roster; verify each reference shown in preview equals the stored value, invalid-row errors are actionable, stale previews fail, duplicate import is rejected, and concurrent commits yield one batch.
- [ ] Verify staged Redis rate limiting, trusted proxy headers, login query redaction, CSP/TLS, backup and restore.

## Production readiness (not verified)

- [ ] Review production migration/rollback and backup plan; compare actual legacy transaction duplicates and fee snapshots before applying.
- [ ] Configure only through approved secret management: Supabase URL/anon key, server-only service key, verification secret, BASE_URL, Resend, and shared Redis.
- [ ] Verify production Auth redirect URLs, manager roster, private bucket policy, rate limits and edge headers.
- [ ] Second-person-check actual collection fee, deadline, receiving bank/account, QR and roster before opening.
- [ ] Obtain EBMB and engineering sign-off after successful staging pilot; keep launch NO-GO until then.

## Evidence definitions

- **Locally verified:** source, local Supabase, synthetic fixtures, tests/build. It does not establish hosted provider behavior.
- **Staging verified:** isolated hosted environment with test identities, provider integrations and retained evidence.
- **Production verified:** only evidence directly observed in production. None was gathered for this sprint.
