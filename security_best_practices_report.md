# Standalone Member Fee Security and Frontend Audit

**Audit date:** 2026-11-15  
**Scope:** the complete standalone application in this repository: Next.js pages, browser flows, API routes, Supabase migrations and permissions, local development infrastructure, dependencies, and runtime behavior.

## Executive summary

The application is now a self-contained standalone app. `bun run dev` starts the local Supabase stack, derives local credentials in memory, and starts Next.js on `http://localhost:7804`. It no longer depends on another Supabase project or a parent application.

The original startup blocker was a missing Supabase environment and an incomplete local database privilege setup. Both are fixed. The public payment flow, magic-link admin login, dashboard, settings, CSV import/export, payment review, and sign-out paths were exercised locally.

No unresolved critical or high-confidence exploitable finding remains in the reviewed application paths. The remaining items are operational hardening requirements for production, not blockers for local review.

## Application surface reviewed

### Browser pages

| Route | Purpose | Review status |
|---|---|---|
| `/` | Public member lookup, verification, payment instructions, proof upload | Exercised end to end |
| `/login` | Supabase email magic-link login | Exercised through local Mailpit |
| `/admin` | Submission review, roster search/import, metrics, CSV export | Exercised as a seeded manager |
| `/admin/settings` | Semester creation, editing, activation, QR upload | Exercised as a seeded manager |

### API and data paths

The review covered public lookup/verification/submission routes, manager-only review/export/import/notification/proof routes, semester management, QR uploads, Supabase Auth session refresh, private storage access, SQL RPCs, RLS/grants, and the local migration chain.

## Findings and remediations

| ID | Severity | Finding | Status and evidence |
|---|---|---|---|
| F-01 | High operational | The app previously threw `Supabase environment is incomplete` on every request and was coupled to an external/parent environment. | Fixed with [`scripts/dev-local.sh`](scripts/dev-local.sh), the standalone `bun run dev` script, Supabase CLI 3.1.0, and process-only local environment wiring. |
| F-02 | High functional/security boundary | The local `service_role` database privileges did not match the application RPC/data access model, causing false “no active semester” behavior and failed server reads. | Fixed by [`20261115010000_grant_member_fee_service_access.sql`](supabase/migrations/20261115010000_grant_member_fee_service_access.sql). Anonymous roles remain denied; service-role access is explicit. |
| F-03 | High | A proof file must not be accepted or stored before the member’s challenge has been verified. | Fixed in the submit flow: strict challenge/token checks, expiry/consumption checks, private storage, and atomic submission RPC. The public browser flow completed successfully. |
| F-04 | High | Admin search previously assembled a raw PostgREST `.or()` expression from user input, creating an injection risk. | Fixed by escaping each search value and using independent `.ilike()` filters plus an ID intersection. An injection-shaped browser query returned a normal empty result. |
| F-05 | High hardening | Next’s image optimizer could act as an unintended server-side proxy for arbitrary image URLs. | Fixed by disabling the optimizer in [`next.config.ts`](next.config.ts). The public `/_next/image` probe no longer exposed an image-proxy response. |
| F-06 | High integrity | Activating a nonexistent semester could clear the current active semester before failing. | Fixed in [`20261115000000_harden_member_fee_admin_state.sql`](supabase/migrations/20261115000000_harden_member_fee_admin_state.sql): target existence is checked before state is changed. Direct invalid-target testing preserved the active semester. |
| F-07 | Medium | Browser mutations lacked a consistent cross-site request check. | Fixed with same-origin Origin/Referer validation on admin and public mutations. Missing and foreign-origin requests returned `403`. |
| F-08 | Medium | Login redirects needed protection against external, protocol-relative, encoded, or malformed destinations. | Fixed in [`src/lib/safe-redirect.ts`](src/lib/safe-redirect.ts) with local-path, origin, control-character, and encoded-slash validation. Covered by tests. |
| F-09 | Medium | Rate limiting could grow with attacker-controlled keys, trust forwarding headers by default, or fail open when Redis was unavailable. | Fixed with config-scoped limiter instances, bounded local fallback, conservative client identification, and opt-in proxy-header trust. Multi-instance deployments still need a configured shared Redis limiter. |
| F-10 | Medium | Verification HMAC derivation could fall back to a broadly privileged service key in an unsafe environment. | Fixed with a dedicated `MEMBER_FEE_VERIFICATION_SECRET` requirement of at least 32 characters in production. The fallback is limited to development/test behavior. |
| F-11 | Medium | The login screen described a six-digit code while the configured local Auth flow sent a magic link. | Fixed by enabling the local email provider while keeping public signups disabled, updating the UI to “Send sign-in link,” and exchanging the callback code for a session. The Mailpit login flow redirected to `/admin` successfully. |
| F-12 | Medium/low | Security response headers and browser policy were incomplete. | Fixed with `X-Content-Type-Options`, `X-Frame-Options`, strict referrer policy, Permissions Policy, and production CSP. CSP still uses `unsafe-inline` because of the current Next.js setup; nonce-based CSP is the next hardening step if required. |
| F-13 | Low | File, CSV, and form inputs needed bounded parsing and content validation. | Fixed with strict UUIDs, length/range/date limits, bounded CSV rows/fields, formula-safe CSV export, MIME/size checks, and JPEG/PNG/WebP magic-byte validation. |
| F-14 | Moderate | Dependency audit initially found an old vulnerable `postcss-selector-parser` path through Tailwind typography. | Fixed with dependency updates and the package override in [`package.json`](package.json). Current `bun audit` reports no vulnerabilities. |
| F-15 | Low | Admin sessions had no visible sign-out control across the full admin frontend. | Fixed with sign-out controls on both `/admin` and `/admin/settings`; both clear the Supabase browser session and return to `/login`. |

## OWASP Top 10 coverage

| Category | Result |
|---|---|
| A01 Broken Access Control | Hardened. Manager checks, service-role-only RPCs, private storage, and denied anonymous table access are in place. |
| A02 Cryptographic Failures | Hardened. Challenge-bound HMAC hashes use a dedicated secret; verification values are not stored in plaintext. Production secret management remains an operational requirement. |
| A03 Injection | Hardened. Search filters, CSV import, redirects, IDs, and form values are bounded/escaped. No unsafe HTML rendering was found in reviewed React paths. |
| A04 Insecure Design | Hardened. The challenge → verification → upload flow and atomic review/import operations enforce the intended state transitions. |
| A05 Security Misconfiguration | Hardened locally. Standalone startup, headers, CSP, private storage, and explicit grants are configured. Production values still need deployment review. |
| A06 Vulnerable Components | Current local dependency audit is clean after updates and the parser override. |
| A07 Identification and Authentication Failures | Supabase session refresh and manager authorization are enforced; the local magic-link flow was tested. Production email delivery and account lifecycle still need deployment testing. |
| A08 Software and Data Integrity Failures | Migration ordering, SQL function permissions, transaction boundaries, and active-semester invariants were checked. |
| A09 Security Logging and Monitoring Failures | Generic client errors avoid database leakage, but centralized security audit logging, alerting, and retention are not implemented in this repository. |
| A10 Server-Side Request Forgery | The public image optimizer is disabled and no user-controlled server-side fetch path was identified in the reviewed routes. |

## Verification performed

- `bun test`: **9 passed, 0 failed**, 25 expectations.
- `bun run type-check`: passed.
- `bun audit`: **No vulnerabilities found**.
- `bun run build`: passed; all page and API routes compiled.
- Local Supabase migrations are applied through `20261115010000`.
- Local browser verification covered the public payment flow, local magic-link login, admin dashboard, settings, roster UI, payment review surface, and sign-out controls.
- Runtime probes confirmed anonymous admin access is rejected, malformed verification IDs are rejected, foreign/missing mutation origins are rejected, and anonymous storage listing does not expose objects.
- Browser console review found no application errors. The only observed warning was a Firefox scheduling warning, not an application exception.

## Standalone runtime model

Use:

```bash
bun run dev
```

This starts the local Supabase stack and Next.js on port 7804. Useful companion commands are:

```bash
bun run sb:status
bun run sb:migrate
bun run sb:stop
```

Local Auth email is delivered to Mailpit at `http://localhost:54324`. Local credentials are derived at startup and are not written to `.env.local` or the repository. The optional Supabase pooler and image-proxy services may remain stopped; the application does not require them for this standalone flow.

## Residual production risks and recommendations

1. Set a unique production `MEMBER_FEE_VERIFICATION_SECRET` of at least 32 characters and rotate it through the deployment secret manager.
2. Configure production Supabase Auth email delivery, manager provisioning, private storage policies, and `SUPABASE_SERVICE_KEY` outside the repository.
3. Configure Upstash/Redis for a shared rate limiter when running more than one application instance. The local fallback is intentionally process-local.
4. Replace the current CSP `unsafe-inline` allowances with nonce-based policy if the deployment’s security baseline requires strict CSP.
5. Add structured security audit events for login failures, verification abuse, proof uploads, review decisions, and roster changes, with alerting and retention.
6. Before production launch, test real email delivery, concurrent submissions/reviews, backup/restore, deployment rollback, and a second independent manager account.

The two older security documents in `docs/` are historical work records. This report is the current consolidated assessment after the standalone infrastructure and frontend fixes.
