# NCT Member Fee

Standalone Next.js application for member fee payments and administration. It
has its own source, dependencies, database migrations, UI primitives, and
deployment configuration; it does not depend on the NCT Hub repository.

## Local development

This repository is self-contained. With the Supabase CLI installed, start the
local database and app together:

    bun run dev

The site runs at http://localhost:7804. The public payment portal is /;
authorized managers sign in at /login and manage payments at /admin.

`bun run dev:local` is an alias for the same self-contained local workflow. Local
Supabase Auth emails are captured by Mailpit at http://localhost:54324; open the
sign-in link there when checking the manager flow.

The local script reads credentials from the Supabase CLI process only; it does
not copy secrets into .env.local or depend on the NCT Hub workspace. For a
manually managed Supabase deployment, copy .env.example to .env.local and run
bun dev.

## Deployment

Deploy this project as its own Next.js application. The included
`netlify.toml` uses Bun and the Next.js build command. Set `BASE_URL` to the
Netlify production URL and configure the Supabase, Resend, and Upstash
variables from `.env.example`.

Use a verified Resend sending domain for `SOURCE_EMAIL`, set
`MEMBER_FEE_EMAIL_ENABLED=true`, and configure the same provider as custom
SMTP for Supabase Auth so admin magic links can reach real addresses.

Apply the Member Fee migrations in `supabase/migrations` to the hosted
Supabase project before deploying. Grant manager access by inserting
authorized Supabase user IDs into `public.member_fee_managers` with
`enabled = true`.

Create or invite manager accounts in Supabase Auth first. The email-code login
does not create accounts, and Hub platform roles are not used by this project.
