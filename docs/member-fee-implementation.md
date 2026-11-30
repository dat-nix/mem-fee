# Member Fee Management

## MVP checklist

- [x] Standalone public payment portal and administrator login.
- [x] Additive semester, member, and submission schema with RLS enabled.
- [x] Stable member reference codes and private proof storage.
- [x] Server-side administrator capability using `member_fee_managers`.
- [x] Rejection/resubmission history and protected CSV export.
- [x] Add the admin semester/settings UI, proof signed-view endpoint, and email retry workflow.
- [ ] Configure a real semester, bank details, storage migration, and mail provider.
- [x] Run Supabase locally and execute the available integration/security checks.

## Standalone application

The application is a standalone program with its own deployment. Its public
page is `/`, admin pages are under `/admin`, and API
routes are under `/api/member-fee`. It does not use the Hub navigation or
layout. Admins sign in to the app with a Supabase email magic link; access requires
an enabled row for their user ID in `public.member_fee_managers`.

Migrations `20261025000000_add_member_fee_management.sql`,
`20261025010000_complete_member_fee_admin.sql`,
`20261025020000_harden_member_fee_email_integrity.sql`,
`20261025030000_harden_member_fee_submission_security.sql`,
`20261025040000_fix_member_fee_security_rpc_ambiguity.sql`,
`20261025050000_fix_member_fee_review_rpc_ambiguity.sql`, and
`20261025060000_persist_member_fee_challenge_attempts.sql`, and
`20261025070000_atomic_member_fee_challenge_replacement.sql`,
`20261025080000_invalidate_verified_member_fee_challenges.sql`,
`20261115000000_harden_member_fee_admin_state.sql`, and
`20261115010000_grant_member_fee_service_access.sql` are additive. All Member
Fee tables have RLS enabled without public policies; server routes use the existing
server-only service client only after checking the Supabase session and capability.
Proofs belong to the private `member-fee-proofs` bucket. The admin proof route
checks the authenticated capability, submission relationship, and semester
prefix before issuing a five-minute signed URL.

Roster import accepts the documented headers, validates in memory, and now
provides an admin preview/confirm flow before importing rows for the selected
semester through a service-role-only transactional RPC. Existing payment
submissions are never deleted. The final integrity migration also rejects an
email collision across the Oldbies and Newbies columns.

Public submission now requires a short-lived email verification challenge. The
lookup response is intentionally generic and does not expose member identity;
only the verified challenge can mint a submission token. Local development
returns a code only when `NODE_ENV=development` and email delivery is disabled.
Requesting a replacement code invalidates older unconsumed challenges for the
same member/email/active-semester context atomically in the database.
Verified-but-unconsumed submission tokens are invalidated as well.
Rejections are persisted before delivery is attempted. Delivery is disabled by
default (`MEMBER_FEE_EMAIL_ENABLED=false`); failed notifications are retained
with compare-and-set attempt states and can be retried from the admin
dashboard. Resend acceptance is recorded as sent, not as confirmed inbox delivery.

## Deployment requirements

Apply all Member Fee migrations in order, insert authorized user IDs into
`member_fee_managers`, configure the active
semester and bank information through `/admin/settings`, and
provision the existing `SUPABASE_SERVICE_KEY` server environment variable.
Set a strong server-only `MEMBER_FEE_VERIFICATION_SECRET` in production; the
service key fallback exists for backward-compatible local configuration only.
For production rejection emails, set `MEMBER_FEE_EMAIL_ENABLED=true` and
configure `RESEND_API_KEY`, `SOURCE_EMAIL`, and `SOURCE_NAME` from
`./.env.example`; `SOURCE_EMAIL` must use a verified Resend domain. Keep it
false for local development and use Mailpit for verification. No real account
number or member data belongs in source control.

Local Supabase setup and app checks:

```bash
bun run dev
bun test
bun run type-check
bun run build
```

For local development, `bun run dev` starts the repository-local Supabase CLI,
loads its process-only credentials, and runs the app on port 7804. Supabase
Auth emails are captured by Mailpit at `http://localhost:54324`. A manually
managed deployment can use `.env.local` with the variables in `.env.example`.

The current standalone checks are recorded in
`security_best_practices_report.md`; they include the focused test suite,
TypeScript, dependency audit, production build, local migration status, and
browser flows for the public portal and admin dashboard.
