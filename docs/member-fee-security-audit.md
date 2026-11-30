# Member Fee MVP Security Audit

> Historical note: This audit predates the move into `.`. Its route and database findings remain relevant; Hub navigation and login references describe the former integration. The standalone app now has its own Supabase email-code login.

Date: 2026-10-25  
Scope: Member Fee pages, route handlers, directly used authentication,
authorization, Supabase policies/RPCs/storage, rate limiting, and rejection
email code only.

No application code, migrations, policies, production resources, or database
data were modified during this audit. The only file written was this report.

## Executive summary

Overall risk: **High for an internet-facing deployment until the public
identity and submission workflow is strengthened**.

The admin authorization boundary is consistently present in the Member Fee
route handlers and the database RPCs are restricted to `service_role`. Local
RLS checks also showed that anonymous clients cannot read the Member Fee
tables or list the private bucket.

The largest issue is that public lookup returns a member's name, reference
code, and payment status for any known email, and the public submission route
accepts that same email/name/member-ID combination as sufficient proof of
identity. An attacker can therefore enumerate roster members and submit any
valid image for them, moving them to `pending`; the unique pending constraint
then prevents the real member from submitting a proof until an administrator
intervenes. The global IP rate limit is not a sufficient defense against
distributed abuse or an attacker who can influence proxy IP headers.

Other confirmed issues are a broad authenticated Storage insert policy that
covers the private proof bucket, retry/review races that can cause duplicate
rejection emails and false success responses, an unbounded CSV parser, and a
cross-column email uniqueness race in the trigger design.

## Attack-surface inventory

| Entry point | Auth | Authorization/object check | Sensitive operation |
|---|---|---|---|
| `GET /` | Anonymous | None | Reads active semester configuration server-side and renders a signed QR URL; no roster returned |
| `POST /api/member-fee/lookup` | Anonymous | Email lookup only | Uses service role to return active semester, member name, reference code, and effective status |
| `POST /api/member-fee/submit` | Anonymous | Client email + member ID + full-name match; active semester selected in application code | Uploads proof with service role, inserts submission, updates effective status |
| `GET /admin` | Supabase session | `requireMemberFeeManager()` | Admin dashboard shell |
| `GET /admin/settings` | Supabase session | `requireMemberFeeManager()` | Settings shell |
| `GET /api/member-fee/admin` | Supabase session | Enabled row in `member_fee_managers` | Lists active-semester roster and submission metadata |
| `POST /api/member-fee/admin` | Supabase session | Same capability; submission status must be `pending` | Confirm/reject submission; sends rejection notification |
| `GET /api/member-fee/admin/proof/:id` | Supabase session | Same capability; submission path prefix check | Creates a 300-second signed proof URL |
| `GET/POST/PATCH/PUT /api/member-fee/admin/semesters` | Supabase session | Same capability | Reads/creates/edits/activates semesters |
| `POST /api/member-fee/admin/qr` | Supabase session | Same capability; semester ID existence | Uploads private QR and changes semester QR path |
| `POST /api/member-fee/admin/import` | Supabase session | Same capability; semester existence | Parses CSV and invokes transactional import RPC |
| `POST /api/member-fee/admin/notifications` | Supabase session | Same capability; submission must be rejected | Sends/retries rejection email |
| `GET /api/member-fee/admin/export` | Supabase session | Same capability | Exports active-semester personal and payment data |
| `member_fee_import_members(jsonb)` | Database function | `service_role` execute only | Inserts an entire roster in one transaction |
| `member_fee_set_active_semester(uuid)` | Database function | `service_role` execute only | Switches active semester |
| `storage.objects` for `member-fee-proofs` | Supabase Storage/RLS | Manager select policy; broad existing authenticated insert policy | Direct object access outside application routes |

## Findings

### MF-001 — Public email lookup is also a public member-impersonation primitive

Severity: **High**  
Confidence: **High**

Location:

- `./src/app/api/member-fee/lookup/route.ts:20-41`
- `./src/app/api/member-fee/submit/route.ts:43-117`
- `supabase/migrations/20261025010000_complete_member_fee_admin.sql:5-6`

Evidence:

```ts
// lookup route
const { data: member } = await db
  .from('member_fee_members')
  .select('id, full_name, reference_code, effective_status')
  ...
return NextResponse.json({ semester, member });
```

```ts
// submission route
member.full_name.trim().toLowerCase() !== name.toLowerCase()
// and
![member.oldbies_email_normalized, member.newbies_email_normalized]
  .includes(email)
```

The lookup response supplies the member ID, name, reference code, and current
status to anyone who knows an Oldbies/Newbies email. The subsequent write only
requires those public values plus a valid image signature. It does not prove
control of the email address or require an authenticated member/session.

The database then enforces one pending submission per member:

```sql
CREATE UNIQUE INDEX ... ON public.member_fee_submissions (member_id)
WHERE status = 'pending';
```

Attack scenario:

1. An attacker submits known or harvested emails to the lookup endpoint.
2. The response reveals the name, member ID, reference, and status.
3. The attacker uploads any valid PNG/JPEG/WebP under 5 MB with the returned
   name and ID.
4. The member is moved to `pending`; the legitimate member receives a 409 and
   cannot submit a proof until EBMB reviews the attacker-created submission.

Impact:

- Roster-wide denial of payment submission is possible with distributed or
  low-rate automation.
- False proofs can create administrative workload and confuse payment records.
- A public endpoint acts as a privileged service-role write proxy without
  possession verification.

Remediation:

- Add an email possession step, preferably a short-lived signed lookup token
  delivered to the selected address or an OTP/magic link. Bind submission to
  the verified email, member, and active semester.
- Do not return the member UUID or full status before possession is verified.
- Keep generic lookup responses and add account/member-level throttles in
  addition to IP throttling.
- Add tests proving that a known email/name cannot submit without the
  possession token and that an attacker cannot lock a member into `pending`.

### MF-002 — Rate limiting is too generic for public lookup/submission and can
be bypassed or fail to protect the abuse case

Severity: **Medium**  
Confidence: **High**

Location:

- `./src/proxy.ts:12-21`
- `packages/utils/src/api-proxy-guard.ts:248-349`
- Member Fee route handlers listed above; none add a Member Fee-specific guard

Evidence:

- All `/api` requests share the `default` mutation policy, currently 12/min,
  120/hour, and 400/day when Upstash is configured
  (`api-proxy-guard.ts:72-76, 110-117`).
- Lookup and submission share the same IP bucket; there is no per-email,
  per-member, per-account, or operation-specific control.
- GET requests use an empty read profile (`api-proxy-guard.ts:52, 112-114`),
  so proof-view and admin GET traffic has no rate limit from this guard.
- Development explicitly bypasses the guard when Upstash is absent
  (`api-proxy-guard.ts:252-255`).
- IP extraction trusts the first syntactically valid client-provided
  `cf-connecting-ip`, `true-client-ip`, `x-forwarded-for`, or `x-real-ip`
  header (`packages/utils/src/abuse-protection/edge.ts:42-62`).

Impact:

- Rotating IPs or spoofing a header when the deployment edge does not strip it
  defeats the shared limit.
- The global limit does not stop one attacker from consuming many members'
  pending slots.
- A single noisy API operation consumes the same bucket as unrelated APIs.
- Local development has no abuse protection by design; production behavior is
  dependent on correct Upstash and trusted-proxy configuration.

Remediation:

- Add Member Fee-specific limits: lookup by IP plus normalized-email hash;
  submission by IP plus verified member/token; admin email retry by admin and
  submission; import/QR/settings by admin identity.
- Ensure the edge overwrites, rather than trusts, client-supplied forwarding
  headers; otherwise rate limits must use the platform-provided connection
  identity.
- Add a bounded local limiter or explicit test mode for development and
  document that it is not a production control.
- Add alerts for lookup-to-submit anomalies and repeated pending creation
  failures.

### MF-003 — Lookup discloses roster identity and payment state to unauthenticated callers

Severity: **Medium**  
Confidence: **High**

Location: `./src/app/api/member-fee/lookup/route.ts:28-41`.

Evidence from a bounded local request for a fictional demo member:

```json
{
  "member": {
    "id": "<uuid>",
    "full_name": "<name>",
    "reference_code": "<reference>",
    "effective_status": "pending"
  }
}
```

The response also returns the entire active semester object, including bank
configuration and the QR storage path. An unknown email receives a different
404 response. The exact message is generic, but response existence, status,
body shape, and timing still permit membership and payment-state enumeration.

Impact:

- A leaked or guessed club email can be used to map members and statuses.
- Bulk enumeration exposes stable reference codes and whether a member has
  already submitted or been confirmed.

Remediation:

- Use a generic response for unknown and known addresses where practical, or
  require email possession before returning member details.
- Return only the minimum payment information needed after verification.
- Add response timing normalization where the threat model requires it and
  rate-limit lookup by email hash as well as IP.

### MF-004 — Authenticated users can directly insert arbitrary objects into the
private Member Fee bucket

Severity: **Medium**  
Confidence: **High**

Location:

- `supabase/migrations/20230329155454_add_workspace_presets_and_username.sql:84-87`
- `supabase/migrations/20261025000000_add_member_fee_management.sql:114-127`

Evidence:

```sql
create policy "Enable insert for authenticated users only"
on "storage"."objects" as permissive for insert to authenticated
with check (true);
```

The Member Fee migration creates a private bucket and only adds a scoped
manager SELECT policy. The pre-existing Storage INSERT policy has no
`bucket_id` condition, so it also permits any authenticated Hub user to upload
an object into `member-fee-proofs`, bypassing the Member Fee admin route and
its file/path conventions. Anonymous direct listing/read checks were blocked,
but this authenticated write path was verified from the local policy catalog.

Impact:

- Any authenticated Hub user can consume private proof-bucket storage.
- They can place arbitrary object names/content in the bucket, complicating
  retention, moderation, incident response, and path assumptions.
- This is a resource-exhaustion and cross-feature isolation weakness even
  though the bucket is not publicly readable.

Remediation:

- Replace the broad Storage INSERT policy with bucket-scoped policies for the
  features that need direct browser uploads.
- Prefer no direct authenticated insert policy for Member Fee proofs and QR
  files because the current server routes use the service role.
- Add a regression test that an authenticated non-manager cannot upload to
  `member-fee-proofs`, while the intended server route still works.

### MF-005 — Rejection review and notification retry are raceable and retry is
not idempotent

Severity: **Medium**  
Confidence: **High**

Location:

- `./src/app/api/member-fee/admin/route.ts:82-134, 137-166`
- `./src/app/api/member-fee/admin/notifications/route.ts:14-49`

Evidence:

- Review first reads `status`, then updates with `.eq('status', 'pending')`,
  but never checks the update count (`admin/route.ts:109-117`).
- A losing concurrent review still proceeds to `notifyRejection()` for a
  reject request and returns `{ ok: true }`.
- The retry endpoint checks only `status = rejected` and a reason, not
  `notification_state = failed` (`notifications/route.ts:19-22`).
- Email send and `notification_attempts` update are separate operations, with
  no compare-and-set state transition or idempotency key.

Impact:

- Two admins can race confirm/reject and receive success even when one action
  did not win the state transition.
- Concurrent or repeated direct retry requests can send duplicate rejection
  emails, including after a prior successful send.
- Submission state and member effective status are updated in separate writes;
  errors from the member update are ignored (`admin/route.ts:119-125`).

Remediation:

- Move review into a database RPC/transaction that atomically locks the
  pending submission, updates the submission and member status, and returns
  the winning transition count.
- Permit retry only from `failed`, atomically claim a notification attempt,
  and use an idempotency key/provider message ID where supported.
- Add tests for concurrent confirm/reject, two concurrent retries, and a
  failed member-status update.

### MF-006 — Cross-column email uniqueness is not concurrency-safe

Severity: **Medium**  
Confidence: **Medium**

Location:

- `supabase/migrations/20261025000000_add_member_fee_management.sql:43-45`
- `supabase/migrations/20261025020000_harden_member_fee_email_integrity.sql:28-45`

Evidence:

There are separate unique constraints for `oldbies_email_normalized` and
`newbies_email_normalized`, while cross-column uniqueness is enforced by a
trigger that performs a normal `EXISTS` query before the insert. Two concurrent
inserts can each fail to see the other uncommitted row, then commit the same
email in opposite columns. The column-level unique indexes do not catch that
case.

Impact:

- A semester can contain two members for one normalized email.
- Lookup can become ambiguous or return a database error, and submission
  ownership can be confused.
- The practical attacker is an authorized importer/admin or a concurrent
  import, not an anonymous caller.

Remediation:

- Normalize identities into a semester/email identity table with one unique
  `(semester_id, normalized_email)` constraint, or serialize the trigger with
  a transaction/advisory lock keyed by semester and email.
- Add a concurrent import test using two database connections.

### MF-007 — CSV parsing has no row-count or field-length bound

Severity: **Medium**  
Confidence: **High**

Location: `./src/app/api/member-fee/admin/import/route.ts:19-47,
49-144`.

Evidence:

- Only total file size is capped at 5 MB (`:61-64`).
- `parseCsv()` builds the complete `rows` array and complete cell strings in
  memory before validation (`:19-46`).
- There is no maximum row count, maximum field length, maximum column value
  length, or parser timeout.
- The full payload is then serialized into one JSON RPC argument (`:136-138`).

Impact:

- An authorized Member Fee admin, compromised admin session, or repeated
  request can cause high memory/CPU/JSON/database pressure.
- A 5 MB file can contain a very large number of rows or oversized fields.
- The production proxy's generic 200 KB content-length limit may mask this in
  some deployments, but chunked requests and local/dev behavior remain
  dependent on runtime limits.

Remediation:

- Enforce row and field limits before building the full payload.
- Reject malformed/unclosed quoting explicitly and stream or parse with a
  bounded CSV library.
- Add import-specific rate limits and tests for maximum rows, maximum field
  size, and chunked/oversized input.

### MF-008 — Public submission can race active-semester changes

Severity: **Low**  
Confidence: **High**

Location:

- `./src/app/api/member-fee/submit/route.ts:43-56, 95-117`
- `supabase/migrations/20261025010000_complete_member_fee_admin.sql:8-16`

Evidence:

The submission route reads the active semester once, then uploads and inserts
using that semester. Active-semester switching is a separate RPC. There is no
database check on the submission insert that the semester is still active.

Impact:

- A request started before a switch can complete into the now-inactive
  semester.
- A member may receive instructions for one semester while their proof is
  attached to another collection period.

Remediation:

- Use a database transaction/RPC that locks or rechecks the active semester
  immediately before inserting, or intentionally define and document a grace
  period.
- Add a switch/submission concurrency test.

### MF-009 — Login return URL is not constrained to same-origin paths

Severity: **Low**  
Confidence: **Medium**

Location: `./src/app/login/page.tsx:147-149`.

Evidence:

```ts
const nextUrl = searchParams.get('nextUrl');
router.push(nextUrl ?? '/');
```

Member Fee admin pages generate an internal `nextUrl`, but an attacker can
craft a login URL with an external value. Depending on Next router behavior
and the deployed auth flow, successful OTP login may navigate the victim to an
external site.

Impact:

- Phishing/open-redirect chain after a legitimate Hub login.
- This is not an authorization bypass, but it directly affects the Member Fee
  admin login entry point.

Remediation:

- Accept only same-origin relative paths beginning with `/`, reject protocol-
  relative URLs and absolute URLs, and ideally allowlist protected return
  routes.
- Add a test for `nextUrl=https://example.invalid` and
  `nextUrl=//example.invalid`.

## Authorization matrix

| Operation | Anonymous | Authenticated without capability | Authorized Member Fee manager | Service role |
|---|---|---|---|---|
| Read active public instructions | Allowed through page | Allowed | Allowed | Allowed |
| Lookup by email | Allowed | Allowed | Allowed | Allowed |
| Submit proof | Allowed through application validation | Same | Same | Direct DB/storage power |
| Read Member Fee tables through REST | RLS blocks rows | RLS blocks rows | RLS blocks rows directly; app service route allows admin data | Full |
| Admin roster/dashboard | 401/redirect | 401 or redirect | Allowed | Not a browser role |
| Confirm/reject | 401 | 401 | Allowed, but race weaknesses above | Full if directly used |
| Proof signed URL route | 401 | 401 | Allowed for any submission ID | Full |
| Semester CRUD/activate | 401 | 401 | Allowed | Full |
| CSV import | 401 | 401 | Allowed; RPC is service-role only | Allowed |
| QR upload | 401 | 401 | Allowed | Full |
| Export | 401 | 401 | Allowed for active semester | Full |
| Direct private-bucket read | Blocked | Blocked unless manager policy | Allowed by storage policy | Allowed |
| Direct private-bucket insert | Blocked as anonymous | **Allowed by broad existing authenticated policy** | Allowed | Allowed |

The route-level admin checks are consistently called through
`requireMemberFeeManager()` (`./src/lib/member-fee.ts:21-36`). The helper
first obtains the session user with the normal client, then checks the manager
row's `enabled` state using the server-only service
client. Navigation hiding is not the only control.

The main authorization caveat is architectural: public lookup and submission
are intentionally unauthenticated and use the service role. Their runtime
validation is therefore the effective public authorization boundary.

## Rate-limit and abuse-control matrix

| Endpoint/group | Limit present | Enforcement | Bypass/limitation | Assessment |
|---|---|---|---|---|
| Public lookup POST | Global default mutation limit if Upstash is configured | Proxy, IP key | Shared bucket, IP rotation/header trust, no email key | Insufficient for enumeration |
| Public submission POST | Same global mutation limit | Proxy, IP key; route validates 5 MB file | Same IP limitations; no member/token limit | Insufficient for roster lockout |
| Admin review/settings/import/QR/notification POST | Same global mutation limit | Proxy, IP key | No admin identity/operation-specific quota | Weak abuse containment |
| Admin GET/dashboard/export/proof | No read limit in default profile | No route-level limit | Can be repeatedly called; auth still required | Low/medium operational concern |
| CSV/parser | 5 MB file cap only | Route; also generic 200 KB proxy content-length where applicable | No rows/fields/streaming cap | Resource exhaustion risk |
| Development | Bypassed without Upstash | `NODE_ENV=development` branch | Expected local behavior | Not production-safe if misdeployed |
| Missing production Upstash | Fails with 500 on guarded requests | Proxy catch | Fail-closed availability behavior | Verify deployment prerequisite |

## RLS, RPC, and Storage matrix

Local catalog inspection on `supabase_db_nct` showed:

| Resource | RLS/definer state | Observed policy/grant | Assessment |
|---|---|---|---|
| `member_fee_semesters` | RLS enabled; no table policies | Broad table grants exist, but RLS denies rows/changes | Effective direct anon/auth access blocked; revoke broad grants for defense in depth |
| `member_fee_members` | RLS enabled; no table policies | Same | Effective direct anon/auth access blocked |
| `member_fee_submissions` | RLS enabled; no table policies | Same | Effective direct anon/auth access blocked |
| `member_fee_import_members(jsonb)` | `SECURITY DEFINER`, `search_path=public` | Execute only for `service_role` | Good; route must remain the only service-role caller |
| `member_fee_set_active_semester(uuid)` | `SECURITY DEFINER`, `search_path=public` | Execute only for `service_role` | Good; atomicity is transaction-level, but caller-side operation remains separate from other writes |
| `storage.objects` SELECT for Member Fee | RLS policy for authenticated managers | Bucket-scoped manager read | Good for reads |
| `storage.objects` INSERT | Existing authenticated `WITH CHECK (true)` | Not bucket-scoped | Confirmed finding MF-004 |

Anonymous REST verification returned empty arrays for direct selects of all
three Member Fee tables. Anonymous Storage listing returned an empty result,
and direct object access without a signed URL was not available. This did not
exercise an authenticated non-manager Storage upload because no second local
authenticated test identity was created.

## Business-logic and concurrency review

Positive controls observed:

- Reference code uniqueness is constrained per semester.
- A partial unique index prevents two pending submissions for one member.
- Review writes include a conditional pending-status predicate.
- Confirmed/rejected transitions are not accepted by the review route after
  the initial status check.
- Proof storage keys use server-generated UUIDs and are not client-supplied.
- Actual image signatures are checked for JPEG, PNG, and WebP in addition to
  MIME and size checks.
- The import RPC is transactional and its execute privilege is restricted.
- The active semester has a unique partial index and switching is delegated to
  a restricted RPC.

Remaining integrity concerns are MF-001, MF-005, MF-006, and MF-008 above.
The route updates submission/member status in separate operations, and several
database errors are ignored after the primary write. These should be made
atomic before treating the workflow as financially authoritative.

## Tests and verification

| Check | Result | Evidence |
|---|---|---|
| Member Fee unit/navigation tests | **PASS** | 2 files, 5 tests passed |
| Anonymous admin API request | **PASS** | `/api/member-fee/admin`, `/semesters`, `/export` returned 401 without session |
| Anonymous admin page request | **PASS** | `/admin` returned redirect without session |
| Known/unknown lookup behavior | **PASS** | Known demo email returned member/status; unknown returned generic 404 message |
| Direct anon REST reads | **PASS** | All three Member Fee table selects returned `[]` under local RLS |
| Direct anon Storage listing | **PASS** | Listing private bucket returned `[]` |
| Storage/RLS catalog inspection | **PASS** | RLS enabled on all three tables; RPC ACLs and Storage policies inspected via local Postgres |
| Unauthorized authenticated admin behavior | **NOT TESTED** | No second local authenticated ordinary-user session was created |
| Authenticated non-manager direct Storage upload | **NOT TESTED** | No second local authenticated identity; policy source proves broad insert exposure |
| Concurrent review/retry/import races | **NOT TESTED** | No high-volume or state-mutating concurrency test run; findings are source/database analysis |
| Real rejection email delivery | **NOT TESTED** | Email delivery was disabled; no real provider was contacted |
| Production proxy/header behavior | **BLOCKED** | Production edge/WAF configuration is outside this local repository |

## Prioritized remediation plan

### P0 — Before production public launch

1. Add email possession verification and bind a short-lived, single-use token
   to member, semester, and normalized email before accepting proof.
2. Make lookup responses minimally revealing and add per-email/member abuse
   controls.
3. Remove or bucket-scope the broad authenticated Storage INSERT policy for
   `member-fee-proofs`.
4. Add regression tests for roster-wide pending lockout, direct Storage
   access, and ordinary authenticated-user behavior.

### P1 — Before relying on the dashboard for authoritative collection state

1. Move review/status changes into atomic database transitions and check
   affected-row counts.
2. Make notification retry a compare-and-set/idempotent operation and require
   `notification_state = failed`.
3. Bound CSV rows/fields and add import-specific limits.
4. Serialize or redesign cross-column email identity uniqueness.

### P2 — Hardening and operational correctness

1. Constrain login return URLs to same-origin relative paths.
2. Recheck active-semester state atomically during submission.
3. Revoke unnecessary table grants for `anon` and `authenticated` as defense
   in depth, even though RLS currently blocks direct access.
4. Verify the production edge strips client forwarding headers and that
   Upstash rate-limit configuration is mandatory.
5. Add monitoring for lookup volume, repeated pending conflicts, failed email
   retries, and storage growth.

## Residual risks and limitations

- The audit did not create a second local user, so ordinary-authenticated-user
  behavior was verified statically and through database policy inspection, not
  by an authenticated HTTP session.
- Provider-side Resend behavior, email deliverability, production cookie
  attributes, reverse-proxy header handling, and WAF limits were not visible
  in the repository and must be verified in deployment configuration.
- No production endpoint, real member data, real email, destructive migration,
  or high-volume traffic was used.
- Remediation is documented below; remote deployment and provider checks remain
  outside this task.

## Remediation status

Updated after the security remediation implementation on 2026-10-25. The
status describes repository/local evidence only; it does not approve a remote
deployment.

| Finding | Status | Root cause | Changes and regression evidence | Residual risk |
|---|---|---|---|---|
| MF-001 public submission forgery/lockout | **FIXED** | Name/email/member ID were treated as identity proof and public routes wrote through the service role | Email challenge/token flow; `member_fee_verify_challenge` and `member_fee_create_submission` lock and derive ownership server-side; local lookup/verify/submit flow passed; forged legacy fields rejected; challenge attempt persistence corrected in `20261025060000` | Production requires a real email provider; local `devCode` exists only in development |
| MF-002 generic rate limiting | **PARTIALLY FIXED** | All APIs shared one IP mutation profile and public operations had no identity-aware limiter | Member Fee proxy policy, upload body allowance, existing OTP email/IP and failed-verification controls; security tests and local bounded checks passed | Existing abuse helper falls back to process memory if Redis is unavailable; trusted proxy header handling must be verified in deployment |
| MF-003 lookup privacy/enumeration | **FIXED** | Lookup returned semester/member identity and status before ownership verification | Lookup now returns only opaque challenge ID and generic message; member data appears after code verification; actual HTTP response verified locally | Timing and the fact of a code-delivery attempt can still be studied; provider/edge controls remain relevant |
| MF-004 broad Storage insert policy | **FIXED** | Existing global authenticated `WITH CHECK (true)` policy also covered the Member Fee bucket | Forward migration recreates the shared policy with `bucket_id <> 'member-fee-proofs'`; Member Fee remains server-side/private; local policy catalog verified | Authenticated non-manager upload still needs a real second-user HTTP test before remote deployment |
| MF-005 review/retry races | **FIXED** | Read-then-write review and unrestricted retry were not compare-and-set | Atomic review RPC; `sending` claim/finalize RPCs; stale claim recovery; direct RPC behavior verified locally; no real email sent | Resend/provider ambiguity is at-least-once and may require manual recovery |
| MF-006 cross-column email race | **FIXED** | Trigger `EXISTS` check was not an atomic cross-column uniqueness constraint | Normalized `(semester_id,email)` registry with unique primary key and trigger; migration backfill checks conflicts | Concurrent import test should be repeated against the approved production-like Postgres version |
| MF-007 CSV resource exhaustion | **FIXED** | Parser had only a total file-size limit | Bounded bytes, 5,000 rows, 2,000-character fields, and unterminated-quote rejection; adversarial parser tests pass | Generic proxy and runtime body limits still need deployment verification |
| MF-008 active-semester race | **FIXED** | Route read active semester and wrote later without an atomic recheck | Atomic submission RPC locks/rechecks active semester and consumes challenge with insert/status update | Operational policy for in-flight requests during a semester switch should be documented |
| MF-009 login open redirect | **FIXED** | Client pushed arbitrary `nextUrl` query value | Central `getSafeInternalPath` helper and regression tests for external/protocol-relative/encoded paths | Other unrelated login/callback consumers should adopt the helper separately if they accept arbitrary return URLs |

### Remediation verification

- `bun test -- src/__tests__/member-fee.test.ts src/__tests__/member-fee-navigation.test.tsx src/__tests__/member-fee-security.test.ts src/__tests__/safe-redirect.test.ts`: **PASS**, 4 files / 9 tests.
- `bun type-check`: **PASS**.
- `bun --filter @ncthub/utils type-check`: **PASS**.
- Local migrations `20261025030000`, `20261025040000`, `20261025050000`, and
  `20261025060000`: **PASS**, applied without reset.
- Local Supabase type generation: **PASS**, generated functions/tables are present.
- Direct RPC verification and atomic public flow: **PASS** with fictional local data.
- Invalid challenge verification increments the persisted attempt counter:
  **PASS** against the local database.
- Direct anonymous table reads and private Storage listing: **PASS**, no rows/objects exposed.
- Ordinary authenticated-user Storage upload and concurrent multi-session tests:
  **NOT TESTED**, because no second local authenticated identity was created.
- Real email/provider delivery and remote migration: **NOT TESTED** by design.
