#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
db_container="supabase_db_member-fee"
fixture_semester="11111111-1111-4111-8111-111111111112"
second_account_semester="11111111-1111-4111-8111-111111111113"
import_semester="11111111-1111-4111-8111-111111111114"
prior_local_semester="11111111-1111-4111-8111-111111111111"
manager_a="22222222-2222-4222-8222-222222222221"
manager_b="22222222-2222-4222-8222-222222222222"
temp_dir="$(mktemp -d)"
cleanup() {
  docker exec -i "$db_container" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q <<SQL >/dev/null
BEGIN;
UPDATE public.member_fee_semesters SET is_active = false WHERE id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
ALTER TABLE public.member_fee_admin_audit_events DISABLE TRIGGER member_fee_prevent_audit_mutation;
DELETE FROM public.member_fee_admin_audit_events WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
ALTER TABLE public.member_fee_admin_audit_events ENABLE TRIGGER member_fee_prevent_audit_mutation;
DELETE FROM public.member_fee_reminder_attempts WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_bank_transactions WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_verification_challenges WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_submission_proofs WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_submissions WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_members WHERE semester_id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_semesters WHERE id IN ('$fixture_semester', '$second_account_semester', '$import_semester');
DELETE FROM public.member_fee_managers WHERE user_id IN ('$manager_a', '$manager_b', '22222222-2222-4222-8222-222222222223');
DELETE FROM auth.users WHERE id IN ('$manager_a', '$manager_b', '22222222-2222-4222-8222-222222222223');
UPDATE public.member_fee_semesters SET is_active = true WHERE id = '$prior_local_semester' AND status = 'open';
COMMIT;
SQL
  rm -rf "$temp_dir"
}
trap cleanup EXIT INT TERM

if ! docker inspect "$db_container" >/dev/null 2>&1; then
  echo "Local Supabase Postgres container '$db_container' is not running." >&2
  exit 2
fi
if ! docker inspect -f '{{.State.Running}}' "$db_container" | grep -qx true; then
  echo "Local Supabase Postgres container '$db_container' is not running." >&2
  exit 2
fi

db_psql() {
  docker exec -i "$db_container" psql -X -q -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}

echo "Applying isolated synthetic fixtures to local Supabase Postgres..."
db_psql < "$repo_dir/supabase/tests/member_fee_p1_setup.sql"
echo "Running lifecycle, transaction, rollback, authorization, audit and reminder integration assertions..."
db_psql < "$repo_dir/supabase/tests/member_fee_p1_assertions.sql"
echo "Running tokenized CSV preview/commit database assertions..."
db_psql < "$repo_dir/supabase/tests/member_fee_import_preview_assertions.sql"

run_confirmation() {
  local submission="$1" actor="$2" txn="$3"
  db_psql -Atqc "BEGIN;
SELECT status FROM public.member_fee_confirm_submission(
  '$submission', '$actor', '$txn', NULL, NULL, NULL, now() - interval '3 minutes',
  120000, 'Synthetic concurrent incoming transfer', 'Synthetic counterparty', NULL, true, false
);
SELECT pg_sleep(1);
COMMIT;"
}

run_two_way_race() {
  local label="$1" submission_a="$2" actor_a="$3" submission_b="$4" actor_b="$5" txn="$6"
  set +e
  run_confirmation "$submission_a" "$actor_a" "$txn" >"$temp_dir/a.out" 2>"$temp_dir/a.err" &
  pid_a=$!
  sleep 0.25
  run_confirmation "$submission_b" "$actor_b" "$txn" >"$temp_dir/b.out" 2>"$temp_dir/b.err" &
  pid_b=$!
  wait "$pid_a"; status_a=$?
  wait "$pid_b"; status_b=$?
  set -e
  success_a=0; success_b=0
  [[ "$status_a" -eq 0 ]] && grep -q '^confirmed$' "$temp_dir/a.out" && success_a=1
  [[ "$status_b" -eq 0 ]] && grep -q '^confirmed$' "$temp_dir/b.out" && success_b=1
  if [[ $((success_a + success_b)) -ne 1 ]]; then
    echo "$label failed: expected exactly one committed confirmation (exit codes $status_a/$status_b)." >&2
    cat "$temp_dir/a.err" "$temp_dir/b.err" >&2
    return 1
  fi
  echo "$label: one committed, one rejected (concurrent Postgres sessions)."
}

echo "Testing concurrent use of one stable bank transaction across two submissions..."
run_two_way_race "Different-submission transaction-ID race" \
  '44444444-4444-4444-8444-000000000020' "$manager_a" \
  '44444444-4444-4444-8444-000000000021' "$manager_b" 'BANK-TX-CONCURRENT-DIFFERENT'

echo "Testing two admins confirming the same submission concurrently..."
run_two_way_race "Same-submission race" \
  '44444444-4444-4444-8444-000000000023' "$manager_a" \
  '44444444-4444-4444-8444-000000000023' "$manager_b" 'BANK-TX-CONCURRENT-SAME'

echo "Testing concurrent reminder claims for the same member/category..."
set +e
db_psql -Atqc "BEGIN; SELECT attempt_id FROM public.member_fee_claim_reminder('$fixture_semester', '33333333-3333-4333-8333-000000000013', 'unpaid', '$manager_a'); SELECT pg_sleep(1); COMMIT;" >"$temp_dir/reminder-a.out" 2>"$temp_dir/reminder-a.err" &
pid_a=$!
sleep 0.25
db_psql -Atqc "BEGIN; SELECT attempt_id FROM public.member_fee_claim_reminder('$fixture_semester', '33333333-3333-4333-8333-000000000013', 'unpaid', '$manager_b'); COMMIT;" >"$temp_dir/reminder-b.out" 2>"$temp_dir/reminder-b.err" &
pid_b=$!
wait "$pid_a"; status_a=$?
wait "$pid_b"; status_b=$?
set -e
claim_count=0
grep -Eiq '^[0-9a-f-]{36}$' "$temp_dir/reminder-a.out" && claim_count=$((claim_count + 1))
grep -Eiq '^[0-9a-f-]{36}$' "$temp_dir/reminder-b.out" && claim_count=$((claim_count + 1))
if [[ $status_a -ne 0 || $status_b -ne 0 || $claim_count -ne 1 ]]; then
  echo "Reminder claim race failed: expected one successful claim, got $claim_count." >&2
  cat "$temp_dir/reminder-a.err" "$temp_dir/reminder-b.err" >&2
  exit 1
fi
echo "Reminder claim race: exactly one attempt claimed across concurrent sessions."

echo "Testing concurrent use of one server-stored CSV preview token..."
set +e
db_psql -Atqc "BEGIN; SELECT public.member_fee_commit_import_preview_v1(repeat('6', 64), '$manager_a'); SELECT pg_sleep(1); COMMIT;" >"$temp_dir/import-a.out" 2>"$temp_dir/import-a.err" &
pid_a=$!
sleep 0.25
db_psql -Atqc "SELECT public.member_fee_commit_import_preview_v1(repeat('6', 64), '$manager_a');" >"$temp_dir/import-b.out" 2>"$temp_dir/import-b.err" &
pid_b=$!
wait "$pid_a"; import_status_a=$?
wait "$pid_b"; import_status_b=$?
set -e
if [[ $import_status_a -ne 0 || $import_status_b -ne 0 ]] \
  || ! grep -Eq '^1$' "$temp_dir/import-a.out" \
  || ! grep -Eq '^1$' "$temp_dir/import-b.out"; then
  echo "Concurrent preview-token commit failed idempotently." >&2
  cat "$temp_dir/import-a.err" "$temp_dir/import-b.err" >&2
  exit 1
fi
echo "Concurrent import token race: both calls observed one successful idempotent import."

db_psql -Atqc "DO \$\$ BEGIN
  IF (SELECT count(*) FROM public.member_fee_bank_transactions WHERE bank_transaction_reference = 'BANK-TX-CONCURRENT-DIFFERENT') <> 1
    OR (SELECT count(*) FROM public.member_fee_bank_transactions WHERE bank_transaction_reference = 'BANK-TX-CONCURRENT-SAME') <> 1
    OR (SELECT count(*) FROM public.member_fee_reminder_attempts WHERE semester_id = '$fixture_semester' AND member_id = '33333333-3333-4333-8333-000000000013' AND category = 'unpaid') <> 1 THEN
    RAISE EXCEPTION 'Concurrent database uniqueness assertion failed';
  END IF;
  IF (SELECT count(*) FROM public.member_fee_members WHERE semester_id = '11111111-1111-4111-8111-111111111114' AND oldbies_email_normalized = 'concurrent-import@invalid.test') <> 1 THEN
    RAISE EXCEPTION 'Concurrent import duplicated or omitted its member row';
  END IF;
END \$\$;"

echo "Local Postgres P1 integration and concurrency tests passed."
