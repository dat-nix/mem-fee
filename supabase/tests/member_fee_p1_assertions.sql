\set ON_ERROR_STOP on

BEGIN;
CREATE OR REPLACE FUNCTION public.test_member_fee_fail_member_update()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN ('member_fee_submission_proofs', 'member_fee_bank_transactions',
        'member_fee_reminder_attempts', 'member_fee_admin_audit_events')
      AND NOT c.relrowsecurity
  ) OR (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname IN ('member_fee_submission_proofs',
      'member_fee_bank_transactions', 'member_fee_reminder_attempts',
      'member_fee_admin_audit_events') AND c.relrowsecurity) <> 4 THEN
    RAISE EXCEPTION 'new workflow tables are not all protected by RLS';
  END IF;
  IF has_table_privilege('anon', 'public.member_fee_bank_transactions', 'SELECT')
    OR has_table_privilege('authenticated', 'public.member_fee_bank_transactions', 'SELECT')
    OR has_table_privilege('anon', 'public.member_fee_reminder_attempts', 'SELECT')
    OR has_table_privilege('authenticated', 'public.member_fee_admin_audit_events', 'SELECT') THEN
    RAISE EXCEPTION 'browser role can read private workflow data';
  END IF;
  IF NOT has_function_privilege('service_role',
    'public.member_fee_confirm_submission(uuid,uuid,text,text,date,date,timestamptz,integer,text,text,text,boolean,boolean)', 'EXECUTE')
    OR NOT has_function_privilege('service_role',
    'public.member_fee_finalize_fallback_confirmation(uuid,uuid,boolean)', 'EXECUTE') THEN
    RAISE EXCEPTION 'service role lacks the required server-side RPC grants';
  END IF;

  IF NEW.id = '33333333-3333-4333-8333-000000000019'::uuid
    AND current_setting('member_fee.test_fail_member_update', true) = 'on' THEN
    RAISE EXCEPTION 'synthetic rollback test';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER test_member_fee_fail_member_update
BEFORE UPDATE OF effective_status ON public.member_fee_members
FOR EACH ROW EXECUTE FUNCTION public.test_member_fee_fail_member_update();

DO $$
DECLARE result record;
DECLARE replacement_one uuid;
DECLARE replacement_two uuid;
DECLARE challenge_id uuid;
DECLARE failed boolean;
DECLARE transaction_count integer;
DECLARE reminder_id uuid;
BEGIN
  -- Closed collection rejects brand-new submissions and rejects replacement
  -- submissions without a request recorded on the exact predecessor.
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_create_submission_v2(
      '55555555-5555-4555-8555-000000000013', 'test-token-hash', 'P1 Test Member 13',
      '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000013/new.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
      NULL
    );
  EXCEPTION WHEN OTHERS THEN failed := position('closed' IN lower(SQLERRM)) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'closed collection accepted a new submission'; END IF;

  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_create_submission_v2(
      '55555555-5555-4555-8555-000000000012', 'test-token-hash', 'P1 Test Member 12',
      '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000012/new.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
      '44444444-4444-4444-8444-000000000012'
    );
  EXCEPTION WHEN OTHERS THEN failed := position('not requested' IN SQLERRM) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'closed collection accepted replacement without admin request'; END IF;

  -- Unlisted actor cannot authorize; browser roles cannot invoke the RPC.
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_reject_submission(
      '44444444-4444-4444-8444-000000000021', 'unauthorized test',
      '22222222-2222-4222-8222-222222222223'
    );
  EXCEPTION WHEN OTHERS THEN failed := position('enabled manager' IN SQLERRM) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'unauthorized actor authorized a replacement'; END IF;
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_create_submission_v2(
      '55555555-5555-4555-8555-000000000011', 'test-token-hash', 'P1 Test Member 11',
      '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000011/cross-member.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
      '44444444-4444-4444-8444-000000000012'
    );
  EXCEPTION WHEN OTHERS THEN failed := position('does not match' IN lower(SQLERRM)) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'verified member used another member submission relationship'; END IF;
  IF has_function_privilege('anon', 'public.member_fee_create_submission_v2(uuid,text,text,jsonb,uuid)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.member_fee_create_submission_v2(uuid,text,text,jsonb,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'browser role can invoke submission RPC';
  END IF;
  IF has_function_privilege('anon', 'public.member_fee_confirm_submission(uuid,uuid,text,text,date,date,timestamptz,integer,text,text,text,boolean,boolean)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.member_fee_confirm_submission(uuid,uuid,text,text,date,date,timestamptz,integer,text,text,text,boolean,boolean)', 'EXECUTE') THEN
    RAISE EXCEPTION 'browser role can invoke confirmation RPC';
  END IF;
  IF has_table_privilege('anon', 'public.member_fee_admin_audit_events', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.member_fee_admin_audit_events', 'DELETE')
    OR has_table_privilege('service_role', 'public.member_fee_admin_audit_events', 'UPDATE')
    OR has_table_privilege('service_role', 'public.member_fee_admin_audit_events', 'DELETE') THEN
    RAISE EXCEPTION 'ordinary application roles can mutate historical audit records';
  END IF;

  -- Explicitly requested closed-period replacement links to the existing row.
  SELECT * INTO result FROM public.member_fee_create_submission_v2(
    '55555555-5555-4555-8555-000000000011', 'test-token-hash', 'P1 Test Member 11',
    '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000011/replacement-a.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
    '44444444-4444-4444-8444-000000000011'
  );
  replacement_one := result.submission_id;
  IF result.member_id <> '33333333-3333-4333-8333-000000000011'::uuid THEN
    RAISE EXCEPTION 'replacement member identity mismatch';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.member_fee_submission_proofs
    WHERE submission_id = '44444444-4444-4444-8444-000000000011') THEN
    RAISE EXCEPTION 'original proof history was removed';
  END IF;
  SELECT * INTO result FROM public.member_fee_reject_submission(
    replacement_one, 'Second synthetic proof request',
    '22222222-2222-4222-8222-222222222221'
  );
  challenge_id := '55555555-5555-4555-8555-000000000031';
  INSERT INTO public.member_fee_verification_challenges (
    id, semester_id, member_id, email_normalized, code_hash,
    verification_token_hash, expires_at, verified_at
  ) VALUES (
    challenge_id, '11111111-1111-4111-8111-111111111112',
    '33333333-3333-4333-8333-000000000011', 'p1-member-11@invalid.test',
    'test-code-hash', 'test-token-hash', now() + interval '15 minutes', now()
  );
  SELECT * INTO result FROM public.member_fee_create_submission_v2(
    challenge_id, 'test-token-hash', 'P1 Test Member 11',
    '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000011/replacement-b.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
    replacement_one
  );
  replacement_two := result.submission_id;
  IF NOT EXISTS (SELECT 1 FROM public.member_fee_submissions
    WHERE id = replacement_two AND resubmission_of_submission_id = replacement_one)
    OR (SELECT count(*) FROM public.member_fee_submissions
      WHERE member_id = '33333333-3333-4333-8333-000000000011') <> 3 THEN
    RAISE EXCEPTION 'resubmission chain did not preserve all records';
  END IF;
  IF (SELECT count(*) FROM public.member_fee_admin_audit_events
    WHERE submission_id = replacement_two AND action = 'member_proof_replaced' AND actor_kind = 'member') <> 1
    OR (SELECT count(*) FROM public.member_fee_admin_audit_events
      WHERE submission_id = replacement_one AND action = 'resubmission_authorized') <> 1 THEN
    RAISE EXCEPTION 'resubmission authorization/replacement audit missing';
  END IF;

  -- Stable bank reference: successful confirmation is allowed after closure;
  -- same bank/account/reference cannot be used a second time.
  SELECT * INTO result FROM public.member_fee_confirm_submission(
    '44444444-4444-4444-8444-000000000014', '22222222-2222-4222-8222-222222222221',
    'BANK-TX-STABLE-1', NULL, NULL, NULL, now() - interval '1 hour', 120000,
    'TEST-14', 'Counterparty 14', NULL, true, false
  );
  IF result.status <> 'confirmed' THEN RAISE EXCEPTION 'closed collection confirmation failed'; END IF;
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_confirm_submission(
      '44444444-4444-4444-8444-000000000015', '22222222-2222-4222-8222-222222222221',
      'BANK-TX-STABLE-1', NULL, NULL, NULL, now() - interval '1 hour', 120000,
      'TEST-15', 'Counterparty 15', NULL, true, false
    );
  EXCEPTION WHEN unique_violation THEN failed := true;
  WHEN OTHERS THEN failed := position('already associated' IN SQLERRM) > 0; END;
  IF NOT failed OR EXISTS (SELECT 1 FROM public.member_fee_bank_transactions
    WHERE submission_id = '44444444-4444-4444-8444-000000000015') THEN
    RAISE EXCEPTION 'duplicate stable bank transaction was associated';
  END IF;
  SELECT * INTO result FROM public.member_fee_confirm_submission(
    '44444444-4444-4444-8444-000000000024', '22222222-2222-4222-8222-222222222221',
    'BANK-TX-STABLE-1', NULL, NULL, NULL, now() - interval '1 hour', 120000,
    'TEST-24', 'Counterparty 24', NULL, true, false
  );
  IF result.status <> 'confirmed' THEN
    RAISE EXCEPTION 'same bank transaction ID was not scoped to its different receiving account';
  END IF;

  -- Fallback locator is scoped by bank/account and explicit statement period;
  -- same admin cannot finalize it; another manager must independently inspect.
  SELECT * INTO result FROM public.member_fee_confirm_submission(
    '44444444-4444-4444-8444-000000000016', '22222222-2222-4222-8222-222222222221',
    NULL, 'statement-row-77', current_date - 1, current_date,
    now() - interval '2 hours', 120000, 'TEST-16', 'Counterparty 16', NULL, true, true
  );
  IF result.status <> 'awaiting_secondary_review' THEN RAISE EXCEPTION 'fallback did not require second review'; END IF;
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_finalize_fallback_confirmation(
      '44444444-4444-4444-8444-000000000016', '22222222-2222-4222-8222-222222222221', true
    );
  EXCEPTION WHEN OTHERS THEN failed := position('not eligible' IN SQLERRM) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'same manager performed both fallback reviews'; END IF;
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_finalize_fallback_confirmation(
      '44444444-4444-4444-8444-000000000016', '22222222-2222-4222-8222-222222222223', true
    );
  EXCEPTION WHEN OTHERS THEN failed := position('enabled manager' IN SQLERRM) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'unauthorized user finalized fallback transaction'; END IF;
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_confirm_submission(
      '44444444-4444-4444-8444-000000000017', '22222222-2222-4222-8222-222222222221',
      NULL, 'statement-row-77', current_date - 1, current_date,
      now() - interval '2 hours', 120000, 'TEST-17', 'Counterparty 17', NULL, true, true
    );
  EXCEPTION WHEN unique_violation THEN failed := true;
  WHEN OTHERS THEN failed := position('already associated' IN SQLERRM) > 0; END;
  IF NOT failed THEN RAISE EXCEPTION 'duplicate scoped fallback locator was accepted'; END IF;
  -- If reviewers cannot identify a specific bank row, preserve its declined
  -- association while authorizing replacement proof. Reuse the exact locator
  -- only after that explicit rejection.
  SELECT * INTO result FROM public.member_fee_reject_submission(
    '44444444-4444-4444-8444-000000000016', 'Could not independently identify this statement row',
    '22222222-2222-4222-8222-222222222221'
  );
  IF (SELECT verification_state FROM public.member_fee_bank_transactions
      WHERE submission_id = '44444444-4444-4444-8444-000000000016') <> 'rejected'
    OR (SELECT status FROM public.member_fee_submissions
      WHERE id = '44444444-4444-4444-8444-000000000016') <> 'rejected'
    OR NOT EXISTS (SELECT 1 FROM public.member_fee_admin_audit_events
      WHERE submission_id = '44444444-4444-4444-8444-000000000016'
        AND action = 'bank_transaction_rejected') THEN
    RAISE EXCEPTION 'fallback rejection did not preserve and audit its transaction association';
  END IF;
  SELECT * INTO result FROM public.member_fee_create_submission_v2(
    '55555555-5555-4555-8555-000000000016', 'test-token-hash', 'P1 Test Member 16',
    '[{"storage_key":"11111111-1111-4111-8111-111111111112/33333333-3333-4333-8333-000000000016/replacement.jpg","content_type":"image/jpeg","byte_size":12}]'::jsonb,
    '44444444-4444-4444-8444-000000000016'
  );
  replacement_one := result.submission_id;
  IF NOT EXISTS (SELECT 1 FROM public.member_fee_submissions
      WHERE id = replacement_one AND resubmission_of_submission_id = '44444444-4444-4444-8444-000000000016')
    OR (SELECT count(*) FROM public.member_fee_bank_transactions
      WHERE submission_id = '44444444-4444-4444-8444-000000000016') <> 1 THEN
    RAISE EXCEPTION 'fallback replacement did not retain old transaction history';
  END IF;
  SELECT * INTO result FROM public.member_fee_confirm_submission(
    replacement_one, '22222222-2222-4222-8222-222222222221',
    NULL, 'statement-row-77', current_date - 1, current_date,
    now() - interval '2 hours', 120000, 'TEST-16', 'Counterparty 16', NULL, true, true
  );
  IF result.status <> 'awaiting_secondary_review' THEN
    RAISE EXCEPTION 'same fallback locator could not be reviewed against replacement proof';
  END IF;
  SELECT * INTO result FROM public.member_fee_finalize_fallback_confirmation(
    replacement_one, '22222222-2222-4222-8222-222222222222', true
  );
  IF result.status <> 'confirmed' THEN RAISE EXCEPTION 'second manager failed to finalize fallback'; END IF;

  -- Invalid details and injected later-step failure roll back transaction,
  -- submission/member state, and audit writes.
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_confirm_submission(
      '44444444-4444-4444-8444-000000000018', '22222222-2222-4222-8222-222222222221',
      'BANK-TX-INVALID', NULL, NULL, NULL, now(), 0, 'TEST', NULL, NULL, true, false
    );
  EXCEPTION WHEN OTHERS THEN failed := position('Invalid bank verification' IN SQLERRM) > 0; END;
  IF NOT failed OR EXISTS (SELECT 1 FROM public.member_fee_bank_transactions
    WHERE submission_id = '44444444-4444-4444-8444-000000000018') THEN
    RAISE EXCEPTION 'invalid transaction was persisted';
  END IF;
  PERFORM set_config('member_fee.test_fail_member_update', 'on', true);
  failed := false;
  BEGIN
    PERFORM * FROM public.member_fee_confirm_submission(
      '44444444-4444-4444-8444-000000000019', '22222222-2222-4222-8222-222222222221',
      'BANK-TX-ROLLBACK', NULL, NULL, NULL, now(), 120000, 'TEST-19', NULL, NULL, true, false
    );
  EXCEPTION WHEN OTHERS THEN failed := position('synthetic rollback test' IN SQLERRM) > 0; END;
  PERFORM set_config('member_fee.test_fail_member_update', 'off', true);
  SELECT count(*) INTO transaction_count FROM public.member_fee_bank_transactions
  WHERE submission_id = '44444444-4444-4444-8444-000000000019';
  IF NOT failed OR transaction_count <> 0
    OR (SELECT status FROM public.member_fee_submissions WHERE id = '44444444-4444-4444-8444-000000000019') <> 'pending'
    OR EXISTS (SELECT 1 FROM public.member_fee_admin_audit_events
      WHERE submission_id = '44444444-4444-4444-8444-000000000019') THEN
    RAISE EXCEPTION 'confirmation failure did not roll back all writes';
  END IF;

  -- Reminder current-state check, cooldown, failure, unknown-delivery quarantine,
  -- and audited manual recovery. Confirmed members never receive a claim.
  IF EXISTS (SELECT 1 FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000014',
    'unpaid', '22222222-2222-4222-8222-222222222221')) THEN
    RAISE EXCEPTION 'confirmed member received a reminder claim';
  END IF;
  SELECT c.attempt_id INTO reminder_id FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000022',
    'unpaid', '22222222-2222-4222-8222-222222222221') c;
  IF reminder_id IS NULL THEN RAISE EXCEPTION 'eligible member reminder was not claimed'; END IF;
  PERFORM public.member_fee_finish_reminder(reminder_id,
    '22222222-2222-4222-8222-222222222221', 'failed', 'synthetic provider rejection');
  IF (SELECT status FROM public.member_fee_reminder_attempts WHERE id = reminder_id) <> 'failed'
    OR NOT EXISTS (SELECT 1 FROM public.member_fee_admin_audit_events
      WHERE entity_id = reminder_id AND action = 'reminder_failed') THEN
    RAISE EXCEPTION 'failed reminder outcome/audit missing';
  END IF;
  SELECT c.attempt_id INTO reminder_id FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000022',
    'unpaid', '22222222-2222-4222-8222-222222222221') c;
  PERFORM public.member_fee_finish_reminder(reminder_id,
    '22222222-2222-4222-8222-222222222221', 'unknown', 'synthetic ambiguous delivery');
  IF EXISTS (SELECT 1 FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000022',
    'unpaid', '22222222-2222-4222-8222-222222222222')) THEN
    RAISE EXCEPTION 'unknown reminder delivery was automatically retried';
  END IF;
  PERFORM public.member_fee_resolve_reminder_attempt(reminder_id,
    '22222222-2222-4222-8222-222222222222', 'failed', 'Checked test-provider logs; no delivery');
  SELECT c.attempt_id INTO reminder_id FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000022',
    'unpaid', '22222222-2222-4222-8222-222222222222') c;
  PERFORM public.member_fee_finish_reminder(reminder_id,
    '22222222-2222-4222-8222-222222222222', 'sent', NULL);
  IF EXISTS (SELECT 1 FROM public.member_fee_claim_reminder(
    '11111111-1111-4111-8111-111111111112', '33333333-3333-4333-8333-000000000022',
    'unpaid', '22222222-2222-4222-8222-222222222221')) THEN
    RAISE EXCEPTION 'successful reminder bypassed cooldown';
  END IF;
END $$;

DROP TRIGGER test_member_fee_fail_member_update ON public.member_fee_members;
DROP FUNCTION public.test_member_fee_fail_member_update();
COMMIT;
SELECT 'sequential remediation integration assertions passed' AS result;
