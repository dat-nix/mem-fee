# Staging Environment Checklist

Use a dedicated staging Supabase project, deployment, SES identities, Redis database, and test inboxes. Never use production credentials or clone production data. Values below are names and requirements only; enter values in the hosting provider's secret manager, not this file or a committed `.env`.

## Application environment variables

| Variable | Required for staging? | Handling / purpose |
|---|---:|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Yes | Staging project URL. Public by design; must point to staging. |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Yes | Staging anon/publishable key. Public by design; keep staging RLS enabled. |
| `SUPABASE_SERVICE_KEY` | Yes | Staging service-role key; server only. Code also accepts `SUPABASE_SERVICE_ROLE_KEY`, but standardize on one. Never use in `NEXT_PUBLIC_*`, browser bundles, logs, or test artifacts. |
| `MEMBER_FEE_VERIFICATION_SECRET` | Yes | Random staging-only secret, at least 32 characters. Do not reuse local or production. |
| `BASE_URL` | Yes | Exact HTTPS staging origin. Used in email links and same-origin mutation checks. No trailing path. |
| `UPSTASH_REDIS_REST_URL` | Yes for production-mode deployment | Dedicated staging Upstash REST endpoint; shared rate limits fail closed in `NODE_ENV=production`. |
| `UPSTASH_REDIS_REST_TOKEN` | Yes for production-mode deployment | Token for the staging Redis database only. |
| `MEMBER_FEE_EMAIL_ENABLED` | Yes, set `true` for end-to-end mail tests | Enables challenge, admin notification, and reminder delivery. Leave `false` until SES and recipient controls are verified; with production `NODE_ENV`, no development code is returned. |
| `AWS_REGION` | Yes when using SES | SES region containing the staging identity and sandbox configuration. |
| `SOURCE_EMAIL` | Yes when using SES | Verified staging sender identity. Do not use an unapproved production sender. |
| `SOURCE_NAME` | Optional | Display name for staged Member Fee email. |
| `AWS_ACCESS_KEY_ID` | Conditional | Staging SES credentials if the hosting platform does not provide an attached IAM role/default AWS credential chain. |
| `AWS_SECRET_ACCESS_KEY` | Conditional | Pair with the access key above; server-only, minimum SES send permission. Prefer workload identity/role over long-lived keys. |
| `TRUST_PROXY_HEADERS` | Conditional | Set `true` only if the deployment edge overwrites client IP headers; otherwise leave `false`. |

`NODE_ENV=production` is expected from the hosting platform for a staging production build. Do not set a fake production `SUPABASE_SERVICE_KEY` in a developer browser environment. App config validates the Supabase URL, anon key, and `BASE_URL` at production build/startup; the remaining values must be operationally checked before enabling member flows.

## External services and dashboard settings

- **Supabase staging project:** Postgres 15-compatible project, Auth, private Storage. Confirm the project reference and URL independently before any remote CLI command.
- **Supabase Auth email:** The admin login uses `signInWithOtp`; configure staging Site URL and exact redirect allowlist (`https://<staging-host>/login` and the necessary staging callback path). Configure safe Auth email delivery so only the two controlled manager inboxes receive links. Signup remains disabled; manager users are provisioned explicitly.
- **Supabase Storage:** Verify private `member-fee-proofs` bucket exists; object access is manager-authorized and proof display uses short-lived signed URLs. Staging may contain only generated synthetic test images/QRs.
- **AWS SES:** Staging sender identity verified in `AWS_REGION`; use SES sandbox with only controlled, verified recipient inboxes, or an approved isolated test account. Check send quota, bounce/complaint feedback and suppression behavior. Never point staging at a production bulk-mail identity.
- **Upstash Redis:** Dedicated staging database, not shared with production. Validate REST connectivity and production-mode rate limiting before member tests.
- **Web host / edge:** HTTPS staging hostname, secure cookie behavior, correct forwarded headers, no production domain redirects, restricted access if available, and log redaction for auth callback codes/query strings.
- **Browser tooling:** Current Chrome/Chromium or Safari/Firefox on an actual phone for mobile scenarios. Local audit did not verify narrow viewport behavior.

## Before enabling staged email

- [ ] Verify exact staging project ref, host, SES region, sender and controlled recipient inboxes with a second operator.
- [ ] Confirm OTP, rejection, and reminder emails contain the staging URL and no production contact/data.
- [ ] Confirm no synthetic roster address is an actual member address.
- [ ] Confirm reminders are manually triggered and selected recipients are the synthetic test accounts only.
- [ ] Check a deliberately rejected SES test recipient and an ambiguous delivery path; record both in the test evidence log.

See [`STAGING_RUNBOOK.md`](STAGING_RUNBOOK.md) for deployment/rollback and [`STAGING_TEST_PLAN.md`](STAGING_TEST_PLAN.md) for the pilot script.
