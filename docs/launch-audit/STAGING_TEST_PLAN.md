# Member Fee Staging End-to-End Test Plan

**State:** Prepared, not executed. Use only the dedicated staging project and synthetic accounts/data. Do not claim staging verification until every required case has evidence and EBMB review.

## Actors and test data

- **Manager A / Manager B:** Two separate staging Auth accounts controlled by the EBMB pilot team; both enabled in `member_fee_managers`. They must use separate browsers/devices for race and second-review scenarios.
- **Non-manager:** Optional staging Auth account not in the manager table; proves role denial.
- **Members:** Twelve synthetic records from `synthetic-member-roster.csv`. Replace all reserved `.invalid` addresses with controlled, non-member staging aliases before importing. Use no real roster records.
- **Collection:** `STAGING PILOT — Synthetic Collection 01`, fake fee/deadline/receiving-account values. No real transfer or real bank/QR.
- **Proofs:** Generated test images marked `STAGING TEST ONLY — NOT A BANK RECEIPT`; no copied receipt or production image.
- **Fake transaction details:** Use IDs/locators prefixed `STAGING-ONLY-`. Do not enter actual bank references or imply money was received.
- **Email:** Resend isolated sender and controlled test inboxes only. Member challenge email uses the app's Resend path; manager login magic link uses Supabase Auth email configuration.

Record each result, date/time in Asia/Ho_Chi_Minh, build commit, browser/device, actor, case ID, expected/actual behavior, and redacted evidence. Stop if an email reaches an unapproved recipient.

## Script 0 — preflight and isolation

1. Compare staging Supabase project ref and URL with the staging inventory; second operator confirms neither is production.
2. Confirm hosting environment has staging-only Supabase keys, verification secret, Resend API key/sender and Redis token. Verify secrets are not in browser network/build artifacts.
3. Confirm `BASE_URL` is the staging HTTPS origin; Supabase Auth Site URL/redirects match it; signup is disabled; private `member-fee-proofs` bucket exists.
4. Confirm Resend recipients are controlled and allowed, and Upstash is a dedicated staging database.
5. Confirm no production data was restored/imported. Verify migration list reaches `20261115080000` and migration dry run has no remaining SQL.
6. Capture a pre-pilot backup and establish the separate scratch restore project. If isolation, backup artifact or email recipient scope is uncertain, stop.

**Pass:** All checks identify only staging; no secret appears in logs or client output; migration history is complete.

## Script 1 — manager access, draft setup, CSV preview/import

1. Manager A and B sign in through separate Supabase Auth magic links. Use separate sessions.
2. Non-manager visits `/admin`, `/admin/settings`, export, proof and reminder routes. Expect denied/redirected access and no member/proof/audit data.
3. A creates a draft collection using the synthetic settings in the runbook. Save and reload; confirm exact amount/deadline/bank label/account, draft state, and no real QR.
4. Open CSV import and preview the synthetic 12-row file. Inspect actual rows, emails, names, identifiers, generated reference preview, warnings and invalid count. Do not commit if preview errors or duplicate warnings appear.
5. Record the displayed generated reference for every synthetic row. Import; confirm all 12 rows exist in this collection and no row was overwritten. Compare committed references and normalized member fields to the preview; any mismatch is a **failed case and blocker**. Re-import the same file; expect actionable duplicate errors or a stale-preview response with no partial duplicate batch.
6. Preview a separate intentionally invalid synthetic file (missing name, malformed email, duplicate email). Expect row-level actionable errors and no commit.
7. Correct one draft record through the supported correction UI. Confirm audit event actor/time and updated record. Confirm the correction path rejects after collection opening.
8. Manager B reviews the configuration and roster independently. A opens the collection. Verify lifecycle state is open and settings remain fixed.

**Pass:** Only two authorized managers can administer; preview is row-level and displayed references/member fields exactly match committed values; imports are all-or-nothing and no silent overwrite occurs; draft/open changes are auditable.

## Script 2 — member verification, payment instructions and proof upload (mobile first)

Use two synthetic member accounts, Member 01 and Member 02.

1. At mobile widths in the device instructions below, open the staging home page as Member 01. Confirm collection, fake fee, deadline with Vietnam business time, test-only bank details, test QR if configured, unique member reference and status are obvious.
2. Request email verification for Member 01's controlled alias. Confirm one-time code arrives only there. Verify code and member association. Try wrong/expired/replayed code; expect generic failure and no unrelated member data.
3. Select 1–3 generated test images using camera/gallery or file picker. Verify preview, remove/replace, retry after a simulated network failure, progress and retained state. Submit proof once.
4. Confirm member sees `pending` and cannot mark payment confirmed. Reload and repeat submission; it must not create a second independent obligation.
5. Verify an unverified or cross-member challenge cannot submit for Member 02 or manipulate another member/submission ID.
6. Manager A opens proof detail. Confirm private images load with authorization and short-lived URLs. Test anon and Member 01 access to another member's proof; expect denied.

**Pass:** No horizontal overflow, form usable at narrow viewport, preview/retry works, server binds member identity, proof upload never confirms payment, private proof access enforced.

## Script 3 — stable-ID manual verification and concurrent attempts

These are synthetic state-transition tests, not evidence of real money or bank integration.

1. Manager A opens Member 01's proof, compares it with the **synthetic test scenario** (not a real bank app), enters `STAGING-ONLY-TX-0001`, time, exact synthetic amount and description, checks comparison attestation and confirms. Clearly label the entry test-only.
2. Verify status is confirmed only after the admin action; audit contains transaction association/verification/confirmation. Member sees confirmed.
3. Attempt same stable ID on Member 02; expect database conflict and no second confirmation.
4. With two separate managers/sessions and two pending synthetic submissions, concurrently attempt the same stable ID. Expect exactly one commit and one conflict; verify no partial transaction/audit/payment on the losing submission.
5. Concurrently attempt confirmation on the same submission with two managers. Expect exactly one success and one rejected transition.
6. Submit invalid amount/missing attestation/invalid transaction identity; expect no transaction/payment/audit partial writes.
7. Inject a controlled failure in a non-production test environment only if the DBA approved an integration harness. Verify transaction, submission/member state and audit writes roll back together. Do not install triggers or edit staging schema ad hoc for this case; if no safe test harness is available, mark it not run and keep as blocker.

**Pass:** Exact one transaction association per account-scoped bank ID, exact one confirmation per submission, losing attempts leave no partial state, manager audit evidence is present.

## Script 4 — fallback transaction and second reviewer

1. For Member 02, Manager A records a synthetic no-stable-ID transaction with receiving bank/account identity, precise timestamp, amount, description, counterparty if available, statement date range, and locator `STAGING-ONLY-STATEMENT-ROW-0002`. Explicitly attests independent observation in the test scenario.
2. Verify status stays pending awaiting second review. Manager A attempts to finalize; expect rejection. Non-manager attempts finalization; expect denial.
3. Manager B opens the same proof and recorded locator and independently confirms the test scenario. Expect confirmed state and both reviewer identities/audit entries.
4. Attempt the exact same scoped locator on another submission while active; expect uniqueness rejection. Try same locator with a different period and document that database uniqueness does not prove same/different real transaction identity.
5. For another pending synthetic submission, create a fallback row then use admin `Request new proof` with reason. Verify rejected association remains in history, explicit request is recorded, and payment remains unconfirmed.
6. Submit replacement proof after the collection is closed (Script 5), re-review the same locator; it should be available only after old row's explicit rejected state and still require Manager B.

**Pass:** No-ID fallback never confirms on one review; unauthorized/same reviewer denied; same active locator is blocked; rejection preserves prior association/history. EBMB confirms its proposed statement-row identification procedure is feasible and sufficiently unambiguous. If not, do not use fallback confirmations in pilot.

## Script 5 — close, deadline, existing review and resubmission

1. With collection open, make one submission and one unpaid synthetic member. Set a deadline in the past if the UI allows a test draft; otherwise use an isolated test collection. Verify deadline overdue indicator changes but lifecycle stays open and member can submit.
2. Manager A closes the collection. Verify brand-new submissions by Member 03 and a member without an existing obligation are rejected server-side.
3. Existing pending submission remains reviewable, rejectable, and confirmable after closure. Confirm a synthetic existing payment after close.
4. Reject a pending submission and request resubmission with a clear reason. Member sees reason/status after verifying email. Upload replacement proof; verify linked history and old proof remain.
5. For a closed-period fallback rejection, verify same-member replacement works only for the exact requested submission. Try missing request, wrong member, invalid parent ID and non-manager authorization; all must fail.
6. Reopen collection as authorized manager with a non-empty reason. Verify reason, actor, timestamp audit. Try reopen without reason and as non-manager; expect denial.

**Pass:** Deadline never closes; closed blocks only new obligations; approved replacement and existing review continue; historical records remain; reopen is reasoned/audited.

## Script 6 — reminders and failure recovery

Use only synthetic member aliases and controlled Resend test recipients.

1. Preview `unpaid`, `pending`, and `rejected` reminder categories. Confirm recipient set contains only current eligible synthetic records and no confirmed member.
2. Have Manager A send a reminder to one unpaid test member. Verify only the selected recipient receives it and message URL/reference/category are accurate.
3. Confirm Member 01's payment, then preview/send another unpaid reminder for that member. Expect the member excluded server-side even if the preview is stale.
4. Two managers simultaneously attempt the same member/category reminder. Expect only one claim/send; verify cooldown and audit.
5. Cause one definite provider rejection in a Resend test configuration. Confirm failure is recorded and visible; retry only after an explicit safe path.
6. Simulate timeout/ambiguous outcome. Confirm status becomes `unknown`/unresolved and is not automatically resent. Verify a manager can reconcile with documented Resend evidence and reason. Test accepted-send/failed-finish recovery only in isolated test infrastructure; otherwise mark unverified.
7. Verify rejected/resubmission reminders point to the requested correction. Verify no “unpaid” reminder reaches a confirmed member.

**Pass:** Eligibility is rechecked at claim time, confirmed members are excluded, concurrent cooldown cannot be bypassed, failures/unknown outcomes are recorded, no automatic duplicate retry. Record Resend’s at-least-once boundary as a residual risk.

## Script 7 — historical report/export and audit

1. Create and close a second synthetic collection with a different fee snapshot. Confirm historical closed collection remains selectable and totals do not change when the second collection's amount differs.
2. Check member counts, confirmed/pending/rejected/unpaid/overdue counts, expected and collected sums against the 12-row synthetic roster and known test confirmations.
3. Export CSV as Manager A; verify rows are collection-specific, amounts reflect snapshots, Unicode is intact, and formula-leading cells are neutralized. Attempt export as non-manager; expect denied.
4. Inspect audit events for create/configure/open/close/reopen, import/correction, resubmission authorization, proof replacement, transaction association/rejection/verification, confirmation, reminder attempts/outcomes. Ordinary application roles must not update/delete audit events.
5. Confirm member/public routes expose no audit rows or another member's private fields.

**Pass:** Figures reconcile exactly, closed history remains available, export access and formula safety hold, important actions are attributable and private.

## Script 8 — mobile browser matrix

Run on a real phone and a current desktop browser's responsive mode. Test CSS viewport widths **320, 360, 375, 390, and 430 px**; at minimum use one iOS Safari and one Android Chrome device if available.

- Member: landing, email entry, verification, payment instructions/QR, unique reference copy, proof file/camera selection, image preview/remove, upload progress/failure/retry, pending/rejected/confirmed status, post-close replacement.
- Admin: login, dashboard counts, filter/search, member detail, view all proof images, fallback review/rejection, confirmation form, reminder preview/send, CSV preview/import, historical export.
- At each width: verify no horizontal page scroll, no clipped modal/form controls, readable bank/reference data, usable date/time fields, visible focus, touch targets large enough, keyboard not covering action buttons, and safe signed image viewing.
- Capture screenshots only with synthetic records; redact auth codes, signed URL query tokens, emails, and IDs before sharing outside restricted evidence storage.

Record browser/version, viewport, device, case, result and defect. Any blocked core payment or admin review action is a pilot blocker.

## Script 9 — backup and restore verification

1. Capture a pre-pilot backup from the staging project's Supabase Dashboard backup feature and a restricted logical dump if the DBA has an approved method. Record timestamp, project ref, migration version and artifact checksum; never commit/upload publicly.
2. Record staging Storage object count and checksum for the generated test images/QR. Database backups contain Storage metadata but not object bytes; protect those separately.
3. Restore to a **separate disposable scratch Supabase project** using the platform-supported restore workflow. Never restore over the active staging project just to test recovery.
4. If the selected backup is a database logical dump, rebuild scratch schema from migrations and restore the approved synthetic application data using the DBA-reviewed method. Recreate synthetic Auth accounts when not included; do not copy production auth/member data.
5. Verify scratch migration history, manager membership, 12 synthetic roster rows, payment/rejection/resubmission states, fee totals, bank transaction/audit/reminder rows and proof metadata. Restore the synthetic test objects separately and verify a manager can open them while anon/member roles cannot.
6. Start the scratch app against scratch-only URL/keys and run read-only smoke flows. Ensure email is disabled on scratch to prevent any messages.
7. Record restore duration, errors, object counts/checksums, and expected/actual rows. Delete scratch only after evidence review using the cloud provider's normal project deletion controls and second-person ref confirmation.

**Pass:** Database and object recovery are both demonstrated in an isolated destination. If platform plan/permissions do not support restore to a separate scratch destination, record this as a blocker; a backup file alone is not a restore test.

## Manual EBMB verification/sign-off

EBMB must personally verify and initial the evidence for:

- Correct fee/deadline/bank account/QR display and recipient roster in staging, all explicitly fake.
- Member email usability and that each test alias maps to the expected synthetic record.
- Actual operational feasibility of the two-person bank statement locator procedure; never certify uniqueness from amount/date/description alone.
- Admin decision that proof image and bank-app transaction were compared before confirming.
- Reminder target preview, message tone, recipients and no reminder to confirmed members.
- Vietnamese/mobile wording, phone camera/gallery behavior and accessibility/readability.
- Report totals/CSV usability and retention/closure expectations.
- Restore evidence and who owns unresolved Resend `unknown` delivery attempts.

## Exit criteria

All P1 checklist items pass with retained staging evidence, no P0/P1 security/data-integrity defects remain, backup restore is demonstrated, two managers complete the pilot, and EBMB signs off. Any unrun or failed case remains open. Staging verification does not equal production verification; production migration/configuration is a separate change with its own backup, review and explicit approval.
