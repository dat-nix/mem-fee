#!/usr/bin/env bash
set -euo pipefail

if ! command -v supabase >/dev/null 2>&1; then
  echo "Supabase CLI is required. Install it from https://supabase.com/docs/guides/cli"
  exit 1
fi

if ! supabase status >/dev/null 2>&1; then
  supabase start
fi

# Supabase prints local-only credentials here; keep them in the process
# environment and never write them to the repository or log them.
eval "$(supabase status -o env 2>/dev/null)"

export NEXT_PUBLIC_SUPABASE_URL="$API_URL"
export NEXT_PUBLIC_SUPABASE_ANON_KEY="$ANON_KEY"
export SUPABASE_SERVICE_KEY="$SERVICE_ROLE_KEY"
export BASE_URL="${BASE_URL:-http://localhost:7804}"
export MEMBER_FEE_EMAIL_ENABLED="${MEMBER_FEE_EMAIL_ENABLED:-false}"
export MEMBER_FEE_VERIFICATION_SECRET="${MEMBER_FEE_VERIFICATION_SECRET:-local-only-member-fee-verification-secret}"
export TRUST_PROXY_HEADERS="${TRUST_PROXY_HEADERS:-false}"

exec bun run dev:raw
