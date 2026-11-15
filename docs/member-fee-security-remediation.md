# Member Fee Security Remediation

Date: 2026-10-25

## Summary

This remediation addresses the high-impact findings from
`docs/member-fee-security-audit.md` with the standalone app authentication
model or making the proof bucket public.

- Public lookup now creates an opaque, short-lived email verification
  challenge instead of returning roster identity or payment status.
- A verified challenge mints a short-lived submission token. The server and a
  database RPC derive the member and semester from the challenge; client
  `memberId`, email, status, and semester fields are not trusted.
- Submission insertion, status transition, and challenge consumption are
  atomic and locked in the database.
- The private proof bucket has no browser insert policy; uploads remain
  server-side through the service role.
- Review transitions and rejection-email attempts use database compare-and-set
  functions. Concurrent retries cannot claim the same failed notification at
  the same time. Delivery remains at-least-once, not exactly-once.
- Cross-column email identity uniqueness is backed by a normalized registry
  with a database unique constraint.
- CSV parsing has bounded bytes, rows, fields, and malformed quoting.
- Member Fee has a specific proxy rate-limit profile with per-email and
  verification-failure controls.
- Login return URLs are restricted to same-origin relative paths.

## Files and migrations

Application changes:

- `./src/app/api/member-fee/lookup/route.ts`
- `./src/app/api/member-fee/verify/route.ts`
- `./src/app/api/member-fee/submit/route.ts`
- `./src/app/api/member-fee/admin/route.ts`
- `./src/app/api/member-fee/admin/notifications/route.ts`
- `./src/app/api/member-fee/admin/import/route.ts`
- `./src/lib/member-fee.ts`
- `./src/lib/member-fee-csv.ts`
- `./src/lib/safe-redirect.ts`
- `./src/app/member-fee-form.tsx`
- `./src/app/login/page.tsx`

Forward-only database migrations:

1. `20261025000000_add_member_fee_management.sql`
2. `20261025010000_complete_member_fee_admin.sql`
3. `20261025020000_harden_member_fee_email_integrity.sql`
4. `20261025030000_harden_member_fee_submission_security.sql`
5. `20261025040000_fix_member_fee_security_rpc_ambiguity.sql`
6. `20261025050000_fix_member_fee_review_rpc_ambiguity.sql`
7. `20261025060000_persist_member_fee_challenge_attempts.sql`
8. `20261025070000_atomic_member_fee_challenge_replacement.sql`
9. `20261025080000_invalidate_verified_member_fee_challenges.sql`
10. `20261115000000_harden_member_fee_admin_state.sql`
11. `20261115010000_grant_member_fee_service_access.sql`

The last migration is intentionally separate: local RPC verification found an
ambiguous SQL identifier in the first hardening version, so it was corrected
forward rather than editing an applied migration.

## Security decisions

### Email possession

The public workflow now has three stages:

1. The member submits an email.
2. The server creates a challenge and sends a six-digit code to a matching
   roster address. The response is generic whether the address exists.
3. The verified challenge returns a short-lived token. Submission uses only
   that token and the server-side challenge relationship.

Issuing a replacement challenge is serialized by
`member_fee_issue_challenge`: it locks the active semester, invalidates prior
unconsumed challenges for the same normalized email/member, and inserts the
replacement in one database function. This includes verified-but-unconsumed
submission tokens, so older codes and tokens cannot be used after a resend.

For local development with `MEMBER_FEE_EMAIL_ENABLED=false`, the server
returns `devCode` only when `NODE_ENV=development`. This branch must never be
enabled in production. Production requires the existing SES configuration or
an intentionally configured compatible provider.

### Database boundary

`member_fee_verify_challenge`, `member_fee_create_submission`,
`member_fee_review_submission`, `member_fee_claim_notification`, and
`member_fee_finish_notification` are `SECURITY DEFINER` functions with
`search_path=public`. Execution is revoked from `PUBLIC`, `anon`, and
`authenticated`, and granted only to `service_role`. The application still
performs the Member Fee capability check before admin operations.

### Storage

`member-fee-proofs` remains private. Public/member browser clients do not get
direct upload or read permissions. Server routes generate UUID-based keys,
validate file content, and use the service client. The existing manager-only
read policy remains the only Member Fee Storage read policy.

### Email delivery

Review state is committed before an external email call. A notification is
claimed as `sending`, then finalized as `sent` or `failed`. A stale `sending`
claim can be recovered after ten minutes. If the provider accepts a message
but the final database update fails, the system reports an ambiguous outcome;
it does not claim exactly-once delivery.

## Local migration and verification

Do not reset the database. With local Supabase running:

```bash
cd /home/datnix/member-fee
supabase start
supabase migration up
```

For a fresh local database, the repository's normal migration workflow applies
all migrations. For an existing local database, `bun run sb:migrate` applies
only new migrations. Never reset a database containing user data.

Required local server variables are the existing local Supabase URL, anon key,
and server key. Keep:

```env
MEMBER_FEE_EMAIL_ENABLED=false
BASE_URL=http://localhost:7804
```

Then run:

```bash
cd /home/datnix/member-fee
bun run dev
bun test
bun run type-check
```

Local manual flow:

1. Open `/`.
2. Enter a local roster email.
3. Use the displayed development code.
4. Confirm the page shows member details only after verification.
5. Upload a valid local image.
6. Review the submission as an authorized admin.
7. Reject it with a reason and retry delivery while email remains disabled;
   the retry must report delivery failure without undoing the rejection.

## Deployment requirements requiring human approval

Before production:

1. Review the five migration files and apply them through the approved remote
   Supabase migration process. No remote migration was run by this task.
2. Resolve any pre-existing email identity conflicts reported by the registry
   migration; do not delete or silently rewrite members.
3. Set a strong server-only `MEMBER_FEE_VERIFICATION_SECRET`. Do not expose it
   through `NEXT_PUBLIC_*` variables.
4. Configure SES sender, region, credentials/role, and verified recipient
   domains. Keep `MEMBER_FEE_EMAIL_ENABLED=false` until delivery has been
   tested with an approved non-production provider or mailbox.
5. Verify the production edge overwrites client forwarding headers and that
   Upstash Redis is configured for the shared limiter. The existing abuse
   package falls back to process memory when Redis is unavailable; this is
   defense-in-depth, not a distributed production guarantee.
6. Run authenticated tests with an ordinary Supabase user and a Member Fee manager:
   direct table access, direct Storage upload/read/delete, all admin APIs,
   review races, notification retries, and export access.
7. Confirm backup/restore includes the challenge, identity-registry,
   submission, and Storage metadata tables before enabling the feature for a
   real semester.

## Remediation status

The audit report contains the per-finding status table and residual risks. The
implementation is not a production deployment approval: provider, edge,
remote migration, backup, and real-mail checks still require human review.
