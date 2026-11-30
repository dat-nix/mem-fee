# Member Fee Security Verification

> Historical note: The recorded checks predate the standalone app extraction. They cover the application and database security logic; the new standalone deployment and email-code login flow were not covered by those checks.

Date: 2026-10-25  
Scope: Independent, read-only verification of the Member Fee remediation.

The initial verification was read-only. This follow-up records the targeted
remediation changes and their local verification evidence; no production or
remote resource was modified.

## Executive summary

The core public-submission forgery path is **verified fixed at the application
and database boundaries**. The public lookup now returns an opaque challenge,
email possession is required before member data is returned, and submission
creation derives member and semester ownership from a locked server-side
challenge. The Member Fee Storage bucket is private and the broad authenticated
insert policy now excludes it.

The remediation is not fully deployment-verified. Local evidence does not
include a second authenticated test identity, a submission/semester-switch race
test, real Resend/InBucket delivery, or production edge configuration. Bounded
database race checks for review, notification claims, and email uniqueness did
pass. Rate limiting is distributed only when Upstash is configured; the
application-level abuse helpers fall back to process memory when Redis is
unavailable.

The resend lifecycle issue identified in the first verification has now been
fixed locally with a forward-only database migration. Raw database details in
CSV import failure responses were also removed.

## Verification scope and attack surface

| Entry point/resource | Authentication | Server authorization | Sensitive operation |
|---|---|---|---|
| `POST /api/member-fee/lookup` | Anonymous | Email challenge creation | Reads active roster server-side and sends a code |
| `POST /api/member-fee/verify` | Anonymous | Challenge/code checked by service-role RPC | Mints a short-lived submission token |
| `POST /api/member-fee/submit` | Anonymous | Token, challenge, member, semester, and status checked by RPC | Uploads proof and creates a pending submission |
| `GET /api/member-fee/admin` | Supabase session | `requireMemberFeeManager()` | Reads roster and submission data |
| `POST /api/member-fee/admin` | Supabase session | Same capability plus pending-state CAS | Confirms/rejects submissions |
| `GET /api/member-fee/admin/proof/:submissionId` | Supabase session | Same capability plus submission path check | Mints a 300-second signed URL |
| Admin semester/import/QR/export routes | Supabase session | `requireMemberFeeManager()` | Mutates configuration, roster, storage, or exports data |
| `POST /api/member-fee/admin/notifications` | Supabase session | Same capability plus notification claim RPC | Sends a rejection notification |
| Member Fee SQL RPCs | Database caller | Execute restricted to `service_role` | Submission, review, import, active-semester, and notification writes |
| `storage.objects` / `member-fee-proofs` | Supabase Storage role | Manager SELECT; no authenticated insert policy for this bucket | Private QR/proof object access |

Relevant enforcement files:

- `./src/lib/member-fee.ts:32-82`
- `./src/app/api/member-fee/lookup/route.ts:15-113`
- `./src/app/api/member-fee/verify/route.ts:11-57`
- `./src/app/api/member-fee/submit/route.ts:12-111`
- `./src/app/api/member-fee/admin/route.ts:61-166`
- `./src/app/api/member-fee/admin/notifications/route.ts:6-57`
- `./src/app/api/member-fee/admin/proof/[submissionId]/route.ts:4-27`

## Findings by original audit ID

### MF-001 — Public submission forgery and member lockout

Status: **VERIFIED FIXED**  
Original severity: High  
Verification confidence: High for source/local database behavior; production
email delivery remains untested.

Original attack: an attacker supplied a known member email, name, member ID,
and arbitrary valid image to create the member's only pending submission.

Evidence:

- Lookup creates an opaque random challenge with a HMAC-bound code at
  `./src/app/api/member-fee/lookup/route.ts:51-63`.
- Verification mints a random 32-byte token only after the SQL verification
  function succeeds at `./src/app/api/member-fee/verify/route.ts:39-50`.
- Submission accepts only `challengeId`, `verificationToken`, name, and proof;
  it does not accept member ID, email, semester, status, or reference code at
  `./src/app/api/member-fee/submit/route.ts:12-34`.
- `member_fee_create_submission` locks the challenge, locks the active
  semester and member, checks the HMAC token, checks the name, checks status,
  validates the server-generated storage-key prefix, inserts the submission,
  updates status, and consumes the challenge in one database function:
  `supabase/migrations/20261025050000_fix_member_fee_review_rpc_ambiguity.sql:4-64`.
- The partial unique index on pending submissions is defined in
  `supabase/migrations/20261025010000_complete_member_fee_admin.sql:6-8`.

Checks:

- Local lookup → verification → submission flow: **PASS** with fictional data.
- Legacy forged request containing email/member ID/status but no challenge:
  **PASS**, rejected with a client error.
- Invalid challenge token and client-controlled IDs/statuses: **PASS** by
  source inspection and local RPC behavior.
- Same challenge replay: **PASS** by `consumed_at` and row locking in the RPC.
- Concurrent multi-session submission race: **NOT TESTED**; no second local
  identity/session was created. The database lock and unique index provide the
  expected enforcement, but an end-to-end race remains unexecuted.

Residual assumption: the email account is the product's identity proof. A
compromised member mailbox can still authorize that member's submission.

### MF-002 — Generic rate limiting and abuse bypass

Status: **PARTIALLY VERIFIED**  
Original severity: Medium  
Verification confidence: High for code; production deployment behavior is
unverified.

Evidence:

- Member Fee has a route-specific proxy profile of 10 mutations/minute and 60
  mutations/hour at `packages/utils/src/api-proxy-guard.ts:80-91`.
- Lookup and verification use existing per-IP/per-email OTP controls, while
  submit uses the MFA challenge limiter at
  `./src/lib/member-fee.ts:40-56`.
- Route responses include `429` and `Retry-After` at
  `./src/app/api/member-fee/lookup/route.ts:25-32` and
  `./src/app/api/member-fee/verify/route.ts:29-36`.
- The proxy intentionally bypasses its shared guard in development without
  Upstash at `packages/utils/src/api-proxy-guard.ts:266-269`.
- The abuse helper falls back to process memory when Redis is missing or
  errors, and IP extraction accepts forwarding headers in
  `packages/utils/src/abuse-protection/edge.ts:42-66` and
  `packages/utils/src/abuse-protection/index.ts:75-105`.

Checks:

- Static configuration and limiter-key review: **PASS** for the intended
  limits and fail-closed proxy behavior when production Upstash is absent.
- Local bounded rate-limit response: **PASS**; the running local environment
  returned `429` with `Retry-After` after the configured OTP threshold.
- Distributed production limiter: **NOT TESTED**; no production credentials
  or Upstash deployment were accessed.
- Forward-header trust at the production edge: **NOT TESTED**.

Residual risk: rotating IPs or spoofed forwarding headers can bypass limits if
the deployment edge does not overwrite those headers. The in-process fallback
is defense-in-depth, not a distributed limiter.

### MF-003 — Public lookup privacy and enumeration

Status: **VERIFIED FIXED**  
Original severity: Medium  
Verification confidence: High for response shape; timing analysis not performed.

Evidence:

- Lookup only returns `challengeId` and a generic message at
  `./src/app/api/member-fee/lookup/route.ts:97-106`.
- Member data is returned only after successful code verification at
  `./src/app/api/member-fee/verify/route.ts:46-50`.
- Known and unknown valid-format addresses use the same response shape; the
  unknown branch does not return a roster record.

Checks:

- Actual local known/unknown HTTP response comparison: **PASS** for no member
  ID/name/reference/status in the lookup response.
- Direct anonymous Member Fee table reads: **PASS**, empty under local RLS.
- Timing normalization and large-scale enumeration testing: **NOT TESTED** by
  design.

Residual risk: code-delivery behavior and timing may still provide a weak
oracle to a determined observer. Rate limiting and provider/edge controls are
required in production.

### MF-004 — Broad authenticated insert into the private proof bucket

Status: **VERIFIED FIXED**  
Original severity: Medium  
Verification confidence: High for local policy state; authenticated negative
HTTP testing remains unavailable.

Evidence:

- The current local Storage catalog contains only a bucket-scoped manager
  SELECT policy and an authenticated insert policy with
  `bucket_id <> 'member-fee-proofs'`.
- The bucket is private (`public = false`).
- The replacement policy is in
  `supabase/migrations/20261025030000_harden_member_fee_submission_security.sql:26-31`.
- Proof uploads use server-generated keys and the service client at
  `./src/app/api/member-fee/submit/route.ts:61-74`.
- The proof viewer checks the authenticated manager, submission relationship,
  semester prefix, and creates a 300-second signed URL at
  `./src/app/api/member-fee/admin/proof/[submissionId]/route.ts:8-27`.

Checks:

- Anonymous Storage listing/read: **PASS**, no public bucket access.
- Local policy and grants inspection: **PASS**.
- Anonymous upload: **NOT TESTED dynamically**, but no anonymous insert policy
  exists and the bucket is private.
- Authenticated non-manager upload/list/read/update/delete: **NOT TESTED**;
  no disposable second authenticated test identity was created.
- Authorized server upload and authorized proof route: **PASS** by local
  public-flow execution and route inspection.

Residual risk: complete role-separated Storage verification should be repeated
with an ordinary authenticated test user before production deployment.

### MF-005 — Review and rejection-email retry races

Status: **PARTIALLY VERIFIED**  
Original severity: Medium  
Verification confidence: High for SQL compare-and-set design; provider behavior
and multi-session execution are untested.

Evidence:

- Review locks only `status = 'pending'` rows and performs the submission and
  member status updates in one RPC at
  `supabase/migrations/20261025050000_fix_member_fee_review_rpc_ambiguity.sql:67-130`.
- Notification claim transitions `failed` or stale `sending` to `sending` in
  one conditional update at the same migration's lines 132-165.
- Finalization updates only rows currently in `sending` at
  `supabase/migrations/20261025030000_harden_member_fee_submission_security.sql:362-378`.
- External email sending occurs outside the database function at
  `./src/app/api/member-fee/admin/route.ts:124-166` and
  `./src/app/api/member-fee/admin/notifications/route.ts:23-57`.

Checks:

- Unauthorized review/retry HTTP requests: **PASS**, returned 401 locally.
- Invalid review state and missing rejection reason: **PASS** by SQL and route
  validation.
- Direct conditional notification claim behavior: **PASS** by local RPC
  inspection and bounded local checks.
- Two concurrent review actions and two concurrent retry requests: **NOT
  TESTED**; no multi-session race harness was run.
- Resend timeout/provider acceptance behavior: **NOT TESTED**; email was disabled.

The documented at-least-once semantics are accurate. If a provider accepts a
message and the final state update fails, a later retry can duplicate delivery.

### MF-006 — Cross-column email uniqueness race

Status: **PARTIALLY VERIFIED**  
Original severity: Medium  
Verification confidence: High for database constraint design; simultaneous
connection behavior was not dynamically exercised.

Evidence:

- `member_fee_member_emails` has a primary key on
  `(semester_id, email_normalized)` in
  `supabase/migrations/20261025030000_harden_member_fee_submission_security.sql:44-52`.
- The migration backfills identities and aborts if existing conflicts are
  found at lines 55-79.
- The synchronization trigger is `SECURITY DEFINER`, uses `search_path=public`,
  and inserts into the unique registry at lines 81-119.
- The local catalog shows the registry primary key and member/email unique
  index, with RLS enabled and no anonymous/authenticated table grants.

Checks:

- Existing local identity registry and constraints: **PASS**.
- Valid/non-conflicting local data: **PASS**.
- Two simultaneous conflicting imports: **NOT TESTED**; no concurrent import
  connections were run.
- Transactional rollback behavior: **PASS** by the restricted transactional
  import RPC design and source inspection; no destructive failure fixture was
  executed.

Residual risk is verification coverage, not a reproduced constraint bypass.

### MF-007 — CSV resource exhaustion

Status: **PARTIALLY VERIFIED**  
Original severity: Medium  
Verification confidence: High for parser limits; request-stream behavior is
runtime/deployment dependent.

Evidence:

- The parser bounds rows and fields in
  `./src/lib/member-fee-csv.ts:1-61`.
- The import route caps the file at 5 MiB and validates headers before the RPC
  at `./src/app/api/member-fee/admin/import/route.ts:17-57`.
- The proxy allows 6 MiB for import multipart overhead but only checks
  `Content-Length` at `packages/utils/src/api-proxy-guard.ts:271-284`.
- `request.formData()` executes before the route checks `file.size` at
  `./src/app/api/member-fee/admin/import/route.ts:13-22`; chunked or
  runtime-level request buffering therefore remains a deployment concern.
- Export formula protection is present at
  `./src/app/api/member-fee/admin/export/route.ts:4-8`.

Checks:

- Oversized field, over-limit rows, and unterminated quote unit tests: **PASS**.
- Formula-injection protection source review: **PASS**.
- Maximum accepted import and one-over-limit HTTP tests: **NOT TESTED**.
- Chunked request-body behavior and runtime memory limits: **NOT TESTED**.

The import route now returns a stable rollback message instead of raw database
errors. Parser and row-level validation remain actionable, while SQL constraint
names and duplicate values are not returned to clients.

### MF-008 — Active-semester race

Status: **PARTIALLY VERIFIED**  
Original severity: Low  
Verification confidence: High for locking/recheck source; concurrent execution
was not dynamically exercised.

Evidence:

- Submission RPC locks the challenge and active semester before inserting at
  `supabase/migrations/20261025050000_fix_member_fee_review_rpc_ambiguity.sql:19-39`.
- The database has a unique active-semester index in
  `supabase/migrations/20261025000000_add_member_fee_management.sql:23-24`.
- Activation is restricted to the service role and implemented by a database
  function in `supabase/migrations/20261025010000_complete_member_fee_admin.sql:8-22`.

Checks:

- Local schema and RPC inspection: **PASS**.
- Submission/activation concurrent race: **NOT TESTED**; no state-mutating
  multi-connection test was run.

Residual operational risk is limited to untested interleavings and the product
policy for requests already in flight during a semester switch.

### MF-009 — Login `nextUrl` open redirect

Status: **VERIFIED FIXED**  
Original severity: Low  
Verification confidence: High.

Evidence:

- Login uses `getSafeInternalPath()` at
  `./src/app/login/page.tsx:24,147-149`.
- The helper rejects external, protocol-relative, backslash, encoded-slash,
  and malformed paths at `./src/lib/safe-redirect.ts:1-14`.

Checks:

- Local unit tests cover safe local paths, query strings, absolute URLs,
  protocol-relative URLs, encoded bypasses, backslashes, and malformed values:
  **PASS** (`./src/__tests__/safe-redirect.test.ts`).
- Localized/non-localized internal Member Fee redirect construction: **PASS**.

## Additional verification observations

### V-001 — Older verification challenges remain valid after resend

Severity: Low/Medium residual risk  
Status: **VERIFIED FIXED** in the local environment.

`POST /api/member-fee/lookup` now calls the service-role-only
`member_fee_issue_challenge` RPC. The RPC locks the active semester and member,
invalidates prior unconsumed challenges, and inserts the replacement
atomically. Verification rejects `invalidated_at` challenges.

This preserves generic lookup responses and email-possession semantics while
making resends deterministic. A compromised mailbox can still authorize the
current challenge, which is an intentional product assumption.

Evidence: `20261025070000_atomic_member_fee_challenge_replacement.sql` was
applied locally. A transaction-scoped two-challenge test showed the first was
invalidated, the second verified, the first could not verify, failed attempts
persisted, and replay returned no row. A follow-up fixture verified that a
verified-but-unconsumed old token was also invalidated and rejected by
submission creation.

### V-003 — Database error details in CSV import responses

Severity: Medium residual risk  
Status: **VERIFIED FIXED** in the local environment.

The import route now returns a stable rollback message instead of
`error.message`. The regression test in
`./src/__tests__/member-fee-security.test.ts` verifies that table names,
SQL phrases, and email-like values are absent from the client-facing message.

### V-002 — Lookup filter input is weaker than roster/import validation

Severity: Informational/Low residual risk  
Status: **PARTIALLY VERIFIED**.

The lookup route only requires an `@` and a maximum length at
`./src/app/api/member-fee/lookup/route.ts:17-23`, then interpolates the
value into a PostgREST `.or()` filter at lines 45-48. The database trigger and
CSV import use stricter email syntax. A malformed value appears likely to cause
a bounded query error rather than disclose roster data, but no parser-fuzzing
or PostgREST injection test was run. This is an input-validation and
availability observation, not a confirmed data-access bypass.

## Authorization, RLS, RPC, and Storage verification matrix

| Resource/action | Anonymous | Authenticated without capability | Authorized manager | Service role |
|---|---|---|---|---|
| Member Fee table REST reads | RLS blocks | RLS blocks | Direct RLS access remains blocked; server route uses service client | Allowed |
| Public lookup/verify/submit | Application flow only | Same public flow | Same public flow | Internal route/RPC authority |
| Admin pages/APIs | 401 or redirect | 401 | Allowed after session + enabled capability check | Not a browser role |
| Review/settings/import/export/QR | 401 | 401 | Allowed through server route | RPC/storage authority |
| Proof bucket public read/list | Blocked | Blocked | Signed/admin route only | Allowed |
| Proof bucket direct insert | No policy | Current policy excludes bucket | No direct insert policy; server route works | Allowed |
| Member Fee RPC execute | Revoked | Revoked | Revoked directly | Granted |

Local Postgres policy inspection showed:

- `member_fee_semesters`, `member_fee_members`,
  `member_fee_submissions`, `member_fee_member_emails`, and verification
  challenges have RLS enabled.
- The proof bucket is private.
- Member Fee write RPCs have `SECURITY DEFINER`, `SET search_path TO public`,
  and execution ACLs for `service_role` (plus owner `postgres`), not anon or
  authenticated.
- The only current Member Fee Storage policy is manager SELECT; the shared
  authenticated INSERT policy explicitly excludes `member-fee-proofs`.

The local catalog also shows public execute privileges for trigger/helper
functions such as `member_fee_normalize_email` and
`member_fee_updated_at`. They are not data mutation RPCs exposed by the app;
the security-sensitive import, submission, review, activation, and
notification functions are service-role restricted.

## Rate-limit and abuse-control verification matrix

| Operation | Control | Server-side? | Result/limitation |
|---|---|---:|---|
| Lookup | Proxy IP + OTP send IP/email limiter | Yes | **PARTIALLY VERIFIED**; shared Redis and trusted edge headers untested |
| Code verify | Proxy IP + OTP verify IP/email + persisted DB attempts | Yes | **PASS** locally; distributed behavior untested |
| Submission | Proxy IP + MFA challenge limiter + DB token consumption | Yes | **PARTIALLY VERIFIED**; no multi-client race test |
| Admin mutation | Proxy route profile + capability check | Yes | **PASS** for authorization; no per-admin quota |
| Admin GET/proof/export | Auth capability; proxy read profile is 60/min for Member Fee | Yes | **PASS** by configuration; production Redis untested |
| CSV import | 6 MiB proxy content-length, 5 MiB file, row/field parser limits | Yes | **PARTIALLY VERIFIED** for chunked/body buffering |

## Migration and deployment readiness

The remediation migrations introduced are:

1. `20261025000000_add_member_fee_management.sql`
2. `20261025010000_complete_member_fee_admin.sql`
3. `20261025020000_harden_member_fee_email_integrity.sql`
4. `20261025030000_harden_member_fee_submission_security.sql`
5. `20261025040000_fix_member_fee_security_rpc_ambiguity.sql`
6. `20261025050000_fix_member_fee_review_rpc_ambiguity.sql`
7. `20261025060000_persist_member_fee_challenge_attempts.sql`
8. `20261025070000_atomic_member_fee_challenge_replacement.sql`
9. `20261025080000_invalidate_verified_member_fee_challenges.sql`

Local evidence:

- `SUPABASE_HOME=/tmp/nct-supabase bun sb:up`: **PASS**; migration 80000 was
  applied without a reset.
- Local type generation: **PASS**; generated Supabase types include the new
  tables/functions.
- Local RLS, grants, indexes, bucket, and function-definition catalog checks:
  **PASS**.
- `SUPABASE_HOME=/tmp/nct-supabase bun supabase migration list`: **BLOCKED**;
  the CLI requires a linked project reference for that command. This did not
  affect the local migration application command.
- Local database lint command completed but reports unrelated pre-existing
  errors in `search_users_by_name` and `update_session_total_score`, plus
  warnings in `search_users`. No Member Fee function appeared in those lint
  errors.

Existing data was preserved during the local checks. No reset, remote
migration, or production resource was used.

## Test and command outcomes

| Check | Outcome | Evidence |
|---|---|---|
| Full `bun run test` | **PASS** | 202 passed, 10 skipped, 3 todo |
| Member Fee/security targeted tests | **PASS** | Member Fee, navigation, security, and redirect tests passed |
| `bun type-check` | **PASS** | Exit code 0 |
| `bun --filter @ncthub/utils type-check` | **PASS** | Exit code 0 |
| `bun build` | **PASS** | Production build exit code 0 |
| `git diff --check` | **PASS** | No whitespace errors |
| Local migration application | **PASS** | Migration 80000 applied without reset |
| Local Supabase type generation | **PASS** | Generated successfully |
| Anonymous admin API requests | **PASS** | Admin routes returned 401 locally |
| Anonymous admin page | **PASS** | `/admin` redirected locally |
| Anonymous table/storage access | **PASS** | RLS/bucket inspection and prior bounded requests blocked access |
| Invalid verification attempt persistence | **PASS** | Local SQL fixture incremented `attempts` from 0 to 1 |
| Authenticated non-manager Storage tests | **NOT TESTED** | No disposable authenticated identity |
| Concurrent review operations | **PASS** | One local RPC won and one returned `Submission is no longer pending`; fixture restored |
| Concurrent notification claims | **PASS** | One local claim won and one returned empty; fixture restored |
| Concurrent email-identity inserts | **PASS** | One local insert succeeded and one hit the registry unique constraint; fixture removed |
| Concurrent submission/semester-switch operations | **NOT TESTED** | No safe two-connection fixture was run for this interleaving |
| Real email/provider tests | **NOT TESTED** | Email disabled; no provider contacted |
| Production edge/header/Upstash behavior | **NOT TESTED** | Production configuration out of scope |
| Local migration list command | **BLOCKED** | No linked Supabase project reference |
| Repository DB lint | **PARTIALLY BLOCKED** | Unrelated pre-existing schema-lint errors remain |

One initial chained command ran `bun run test` from `apps/db`, where no root
test script exists; that invocation failed due to the working directory. The
correct root command was then run successfully as recorded above.

## Deployment-readiness assessment

The remediation is suitable for further controlled staging verification, but
not independently certified for production yet.

Required before production approval:

1. Configure and verify a strong server-only `MEMBER_FEE_VERIFICATION_SECRET`.
2. Configure Resend or an approved local/staging mail adapter and test rejection
   and verification email delivery without real member mailboxes.
3. Verify Upstash/Redis shared limiter behavior and that the deployment edge
   overwrites client-supplied forwarding headers.
4. Create disposable local/staging ordinary-user and manager identities, then
   test direct Storage insert/read/update/delete and all admin endpoints.
5. Run a staging two-connection submission/active-semester-switch test.
6. Apply migrations only through the approved remote process after reviewing
   conflicts and backup/restore coverage.

No production deployment, remote migration, real email, destructive test, or
high-volume traffic was performed.
