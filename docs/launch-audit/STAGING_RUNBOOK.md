# Member Fee Staging Pilot Runbook

**Purpose:** Deploy the existing application to an isolated staging environment and prepare a controlled EBMB pilot. This is not production deployment. Staging has not yet been deployed or verified. Keep the launch verdict NO-GO until the staging test plan passes and EBMB signs off.

## Safety rules

1. Create a new Supabase project and web deployment explicitly named `member-fee-staging`. Confirm its project ref and HTTPS URL with a second operator before linking or running any remote command.
2. Never link this checkout to production. Never use production URLs, API keys, database passwords, SES credentials, Redis tokens, real member roster, real bank details, real QR codes, or proof images.
3. Use only the synthetic CSV in `synthetic-member-roster.csv`, replacing its reserved `.invalid` email addresses with individually controlled staging aliases before import. Do not use club members' personal emails.
4. Use a clearly fake receiving account and synthetic transaction records. Do not transfer money. Put `STAGING TEST ONLY — NO REAL TRANSFER` in the fake bank description and all generated proof images. No staged payment state represents real funds.
5. Never run `supabase db reset`, `migration down`, `migration repair`, or destructive SQL against a hosted environment. Never use a production project ref in a command.
6. Keep secrets in hosting/Supabase secret stores. Do not paste values into docs, chat, shell history, screenshots, or logs.

## Scope and migration review

The repository currently contains 18 ordered migrations from `20261025000000` through `20261115080000`. The local audit reports the latest five remediation migrations applied locally; no hosted migration has been verified. Reviewed migration responsibilities:

| Range | Purpose / staging checks |
|---|---|
| `20261025000000`–`20261025010000` | Standalone manager, semester, roster, submission schema; private proof bucket; service-only RPC patterns and active collection invariant. Verify no dependency on the former host application. |
| `20261025020000`–`20261025080000` | Cross-column normalized email uniqueness; email ownership challenge; server-only challenge/submission/review; RPC ambiguity fixes; persisted attempt limits; serialized challenge replacement and invalidation. Verify challenge locks, attempt limits and auth email configuration. |
| `20261115000000`–`20261115010000` | Active collection state fix and explicit service-role grants. Ensure service key is staging-only and unavailable client-side. |
| `20261115020000` | Draft/open/closed lifecycle, immutable fee snapshots, private proof/transaction/reminder/audit records, audit guards, create/edit/transition/import/verification/payment/reminder RPCs and RLS. Migration includes backfills/updates: review affected staging row counts before applying. |
| `20261115030000` | Draft roster correction RPC with manager authorization/audit. Check function grants and test correction before opening a collection. |
| `20261115040000` | Closed-period resubmission metadata and chain, receiving-account bank identity, scoped stable/fallback indexes, atomic confirmation, second-manager fallback, reminder recovery, audit additions. Check existing-row backfills and duplicate/index failures. |
| `20261115050000` | Forward fix for qualified payment update predicates. |
| `20261115060000` | Deterministic challenge member selection and fallback finalizer validation. |
| `20261115070000` | Preserve rejected fallback association, allow exact scoped locator reuse only after rejection, and authorize resubmission through the existing rejected submission. |
| `20261115080000` | Config/roster revision tracking; private short-lived import previews; hashed manager-bound tokens; exact preview payload/reference commit; serialized, transactional and idempotent import; revoke direct service-role access to the underlying insert RPC. |

Before applying, inspect the migration diff and staging migration history. Migration SQL contains table alterations, data backfills/updates, index replacement, constraints, function replacements and grants. The CSV migration adds revision counters/triggers, an RLS-protected preview table and revised RPC grants. Do not skip versions or edit applied migration files. The synthetic empty project should have no legacy conflicts, but verify rather than assume.

The staging push follows Supabase's [database migration deployment guide](https://supabase.com/docs/guides/deployment/database-migrations); its CLI supports a dry run before applying. The repository migration list and local application do not establish remote staging state.

## Prerequisites

- Staging Supabase project and a separately named scratch Supabase project for restore verification.
- Staging web host with HTTPS and a protected preview/staging URL.
- Staging AWS SES sender and controlled test inboxes; SES sandbox or isolated account preferred.
- Separate Upstash Redis REST database.
- Supabase CLI matching the repository toolchain, Bun, and `psql`/`pg_dump` only if doing an approved logical backup.
- Two EBMB testers, two controlled manager mailboxes, 12 controlled member aliases, one developer/operator and a second-person migration reviewer.
- Generated synthetic proof/QR image assets marked as test-only.

## Release preflight

From the reviewed release commit, run `bun install --frozen-lockfile`, `bun test`, `bun run type-check`, `bun audit`, and `bun run build` with staging-shaped environment values. Review the generated build output and deployment diff. These checks establish build readiness only; they do not establish staging behavior. No lint script is currently configured.

## Provision staging

1. Create a fresh Supabase project. Choose a region approved for the pilot's data handling. Record project ref, region, Postgres version and creation date in the team's restricted staging inventory (not this repo).
2. Confirm the staging project is empty of imported production data. Do not restore or clone production.
3. Set Auth Site URL to the exact staging origin; add only required HTTPS staging redirects. Keep public signup disabled. Configure isolated Auth email delivery for manager magic links.
4. Configure the staging secrets listed in [`STAGING_ENV_CHECKLIST.md`](STAGING_ENV_CHECKLIST.md). `MEMBER_FEE_EMAIL_ENABLED` stays false until the sender and recipient allowlist are checked; then set true for the pilot.
5. Create a separate Upstash database and confirm an isolated staging SES identity/permissions. Attach credentials through the host's secret manager or workload identity.
6. Create the web staging deployment from the intended release commit. Set `BASE_URL` to its exact HTTPS origin and verify TLS/cookie settings. Ensure no production alias is attached.
7. Add `SUPABASE_SERVICE_KEY` server-side only. Confirm it is absent from client chunks, build logs, browser network responses and source maps. Check all `NEXT_PUBLIC_*` values point to staging.

## Apply migrations safely

Use a clean shell with only the staging CLI credentials. Do not put a database password in command arguments or commit `.supabase` state. The CLI commands below target a remote explicitly; stop if the printed ref is not the staging ref.

```sh
supabase login
supabase link --project-ref <STAGING_PROJECT_REF>
supabase migration list --remote
supabase db push --dry-run --remote
```

Review the dry-run list against the 18 repository migrations and confirm the target project in the CLI output. Only the assigned migration operator proceeds:

```sh
supabase db push --remote
supabase migration list --remote
```

Do not pass `--include-all` or `--include-seed` unless a reviewed change explicitly requires it. Do not run this on production. Verify all expected migration timestamps are present through `20261115080000`; inspect RLS enablement, grants, private bucket and indexes using the checklist/test plan. If a migration fails, stop; preserve logs with secrets redacted and restore/repair only after DBA review. Never manually mark a failed migration applied to get past the error.

## Provision two manager accounts

Use these synthetic role labels; the `.invalid` addresses are placeholders and must be replaced with controlled inbox aliases before invitation:

| Test identity | Placeholder only | Purpose |
|---|---|---|
| Manager A | `staging-manager-a@example.invalid` | Collection setup, first review, reminders, export. |
| Manager B | `staging-manager-b@example.invalid` | Independent settings check and fallback second review. |
| Non-manager | `staging-observer@example.invalid` | Optional negative authorization checks; never add to manager table. |

1. In **staging Auth only**, invite/create two accounts using controlled inboxes. Do not copy production manager IDs or accounts. Keep signup disabled.
2. Retrieve each new Auth user UUID from the staging Auth dashboard.
3. An authorized staging DBA inserts the two UUIDs into `public.member_fee_managers` with `enabled=true` through the staging SQL editor. The table intentionally has no browser grants; ordinary users must not get direct write access. Record who performed the change in the staging evidence log. Never grant either account on production as part of this runbook.
4. Send a staging magic link to each controlled inbox; verify both users can sign in and that a third non-manager Auth user cannot access admin endpoints.

## Create collection and synthetic roster

1. Sign in as manager A and create a draft named `STAGING PILOT — Synthetic Collection 01`.
2. Use a clearly fabricated fee such as `120000 VND`, an upcoming Asia/Ho_Chi_Minh deadline, bank label `STAGING TEST BANK`, account `0000000000`, holder `SYNTHETIC ONLY`. Do not configure a real bank/QR. Upload only a generated test QR explicitly containing a test-only watermark if QR display needs validation.
3. Import the 12-row synthetic roster CSV. First replace `.invalid` emails with controlled test aliases and verify no alias belongs to a real member. Inspect the parsed preview and row validations, then import.
4. Use draft correction on one synthetic roster row and confirm the audit event. Check that importing duplicate emails fails transactionally.
5. Manager B independently reviews fee/deadline/account/roster/settings. Open the collection only after both operators agree the settings are synthetic and safe.

## Deploy application

1. Deploy the same reviewed commit used for the database migration. Avoid source edits in the middle of a pilot.
2. Confirm startup and `/` respond over staging HTTPS. Test manager login, member lookup, proof access and admin APIs; retain status and redacted logs.
3. Confirm production-mode rate limiting uses the dedicated Upstash Redis. Temporarily make Redis unavailable only if an approved controlled outage test is planned; expected behavior is fail closed in production mode.
4. Enable test SES delivery only after inbox allowlist and sender checks. Verify one challenge email and one admin-triggered reminder before continuing.

## Rollback and recovery

### Application rollback

- Roll the web deployment back only to an artifact explicitly reviewed as compatible with the already-applied schema/RPC signatures. Several migrations replace functions and change RPC signatures, so an older artifact may not be compatible. Prefer a forward application fix if compatibility is uncertain. Do not reverse migrations automatically.
- Disable `MEMBER_FEE_EMAIL_ENABLED` immediately if incorrect recipients, wrong links, excessive retries, or delivery ambiguity occurs. This stops app-initiated SES sends; it does not revoke already accepted email.
- Keep the pilot collection open or close it through the manager UI if member submissions should stop. Closing does not remove existing submissions and does not prevent review. Do not delete test submissions during evidence collection.

### Database rollback/recovery

- Do not use `migration down` as routine rollback. These migrations have data changes and no safe reverse sequence is established. Prefer forward fix migrations after DBA review.
- Before first migration and before the pilot, capture a staging backup and verify the backup artifact is readable. Use Supabase Dashboard **Database > Backups** for the platform-managed recovery point where available; also create a restricted logical dump for the application schema using the Supabase CLI. Never store backups in the repository or a public bucket.
- Supabase database backups contain Storage metadata, not the actual Storage objects. Because the pilot contains only synthetic assets, separately inventory/download the staging test bucket objects and record counts/checksums in a restricted staging evidence location.
- Restore test must target the separate scratch project, never production or the live staging pilot project. Restore the pre-pilot backup there using the provider-supported restore workflow, or replay migrations plus the approved logical dump into the scratch database. Recreate only the two synthetic Auth accounts if the selected backup scope excludes Auth. Verify migration history, manager IDs, collection/roster counts, payment/report totals, audit rows, proof metadata and that a generated synthetic proof object can be read by a manager but not anon/member roles. Do not claim a restore test passed until the scratch restore and these checks actually succeed.
- If staging itself must be recovered, freeze writes/email, preserve current evidence, record the recovery point, restore only the **staging** project following Supabase support/DBA instructions, redeploy compatible code and rerun smoke tests. Do not perform a destructive restore without a second-person confirmation of project ref.

Supabase documents that [database backups exclude Storage object bytes](https://supabase.com/docs/guides/platform/backups) and describes [Storage object download options](https://supabase.com/docs/guides/storage/management/download-objects). Treat database and object recovery as two separate restore checks.

## Evidence and exit criteria

Keep a restricted staging evidence log with timestamp, tester role, commit SHA, Supabase project ref (not keys), migration versions, test case ID, result, screenshots with synthetic-only content, and redacted errors. EBMB must sign the manual transaction comparison, reminders, collection settings and operating procedure. A staging pass is not production verification and does not change the launch verdict until the separate launch decision is recorded.

Run every case in [`STAGING_TEST_PLAN.md`](STAGING_TEST_PLAN.md). Any P1 failure, real data/credential exposure, unexpected email, public proof access, incorrect money status, broken restore, or uncertain fallback bank row stops the pilot.

## Known blockers before pilot sign-off

- No actual staging project, host, SES sender/inboxes, Upstash instance or restore destination has been provisioned or verified as part of this preparation.
- CSV preview/commit has local consistency evidence; its migration, service-role RPC revocations, actor binding and stale-revision behavior have not yet been checked in hosted staging.
- Manual fallback locators cannot guarantee unique real bank-transaction identity; EBMB must define a statement-row procedure and two-person confirmation. Ambiguous rows remain unconfirmed.
- SES acceptance and database outcome recording are separate; an `unknown` attempt requires human provider-log reconciliation and may have at-least-once delivery risk.
- Mobile viewports, storage policies, hosted RLS/manager identities, Auth redirects/log redaction, Redis fail-closed behavior, totals/backfill and restore have not been verified in a hosted staging environment.
- No staging results exist yet. This runbook prepares, but does not complete, a staging pilot or authorize production launch.
