-- Forward fix for PL/pgSQL output-column ambiguity in confirmation UPDATEs.
-- The prior migration is preserved; aliases make the predicates unambiguous.

CREATE OR REPLACE FUNCTION public.member_fee_confirm_submission(
  p_submission_id uuid,
  p_admin_id uuid,
  p_bank_transaction_reference text,
  p_statement_locator text,
  p_statement_period_start date,
  p_statement_period_end date,
  p_transaction_occurred_at timestamptz,
  p_received_amount_vnd integer,
  p_transfer_description text,
  p_counterparty_information text,
  p_admin_note text,
  p_comparison_confirmed boolean,
  p_fallback_attested boolean
)
RETURNS TABLE (submission_id uuid, member_id uuid, transaction_id uuid, status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE collection_row public.member_fee_semesters;
DECLARE reference_value text := nullif(trim(coalesce(p_bank_transaction_reference, '')), '');
DECLARE locator_value text := nullif(trim(coalesce(p_statement_locator, '')), '');
DECLARE account_value text;
DECLARE transaction_id_value uuid;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF p_comparison_confirmed IS DISTINCT FROM true
    OR p_transaction_occurred_at IS NULL OR p_transaction_occurred_at > now() + interval '1 day'
    OR p_received_amount_vnd IS NULL OR p_received_amount_vnd <= 0 OR p_received_amount_vnd > 1000000000
    OR length(trim(coalesce(p_transfer_description, ''))) = 0 OR length(trim(p_transfer_description)) > 2000
    OR length(trim(coalesce(p_counterparty_information, ''))) > 500
    OR length(trim(coalesce(p_admin_note, ''))) > 2000
    OR length(coalesce(reference_value, '')) > 200 OR length(coalesce(locator_value, '')) > 300 THEN
    RAISE EXCEPTION 'Invalid bank verification details';
  END IF;
  IF reference_value IS NULL AND (
    locator_value IS NULL OR p_fallback_attested IS DISTINCT FROM true
    OR p_statement_period_start IS NULL OR p_statement_period_end IS NULL
    OR p_statement_period_end < p_statement_period_start
  ) THEN
    RAISE EXCEPTION 'Fallback requires an attested statement locator and valid statement period';
  END IF;
  SELECT s.* INTO submission_row FROM public.member_fee_submissions s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  IF EXISTS (SELECT 1 FROM public.member_fee_bank_transactions t WHERE t.submission_id = p_submission_id) THEN
    RAISE EXCEPTION 'A transaction is already awaiting review for this submission';
  END IF;
  IF reference_value IS NOT NULL AND lower(reference_value) = lower(submission_row.reference_code) THEN
    RAISE EXCEPTION 'The member payment reference is not a bank transaction ID';
  END IF;
  SELECT s.* INTO collection_row FROM public.member_fee_semesters s WHERE s.id = submission_row.semester_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  account_value := regexp_replace(trim(collection_row.bank_account_number), '[[:space:]]', '', 'g');
  IF length(account_value) = 0 OR length(trim(collection_row.bank_name)) = 0 THEN
    RAISE EXCEPTION 'Receiving bank account identity is incomplete';
  END IF;
  PERFORM 1 FROM public.member_fee_members m
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member is no longer awaiting payment review'; END IF;

  INSERT INTO public.member_fee_bank_transactions (
    semester_id, member_id, submission_id, bank_transaction_reference,
    statement_locator, dedupe_key, transaction_occurred_at, received_amount_vnd,
    transfer_description, admin_note, comparison_confirmed, fallback_attested,
    verified_by, verified_at, receiving_bank_name, receiving_account_identity,
    statement_period_start, statement_period_end, counterparty_information,
    verification_state
  ) VALUES (
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    reference_value, locator_value,
    CASE WHEN reference_value IS NOT NULL THEN
      'bank-id:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' || lower(reference_value)
    ELSE 'statement-row:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' ||
      p_statement_period_start::text || ':' || p_statement_period_end::text || ':' || lower(locator_value) END,
    p_transaction_occurred_at, p_received_amount_vnd, trim(p_transfer_description),
    nullif(trim(coalesce(p_admin_note, '')), ''), true, coalesce(p_fallback_attested, false),
    p_admin_id, now(), trim(collection_row.bank_name), account_value,
    CASE WHEN reference_value IS NULL THEN p_statement_period_start END,
    CASE WHEN reference_value IS NULL THEN p_statement_period_end END,
    nullif(trim(coalesce(p_counterparty_information, '')), ''),
    CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END
  ) RETURNING id INTO transaction_id_value;

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_associated', 'bank_transaction', transaction_id_value, '{}'::jsonb,
    jsonb_build_object('stable_bank_id', reference_value IS NOT NULL,
      'statement_locator_present', locator_value IS NOT NULL,
      'received_amount_vnd', p_received_amount_vnd,
      'transaction_occurred_at', p_transaction_occurred_at),
    CASE WHEN reference_value IS NULL THEN 'Fallback transaction requires separate-manager review' END
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_verified', 'bank_transaction', transaction_id_value, '{}'::jsonb,
    jsonb_build_object('comparison_confirmed', true,
      'verification_state', CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END)
  );
  IF reference_value IS NULL THEN
    RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_id_value,
      'awaiting_secondary_review'::text;
    RETURN;
  END IF;

  UPDATE public.member_fee_submissions AS s SET status = 'confirmed', confirmed_at = now(),
    confirmed_by = p_admin_id, received_amount_vnd = p_received_amount_vnd,
    rejection_reason = NULL, rejected_at = NULL, rejected_by = NULL
  WHERE s.id = submission_row.id AND s.status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission changed during confirmation'; END IF;
  UPDATE public.member_fee_members AS m SET effective_status = 'confirmed'
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during confirmation'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_confirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_id_value,
      'received_amount_vnd', p_received_amount_vnd)
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_id_value, 'confirmed'::text;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_finalize_fallback_confirmation(
  p_submission_id uuid, p_admin_id uuid, p_comparison_confirmed boolean
)
RETURNS TABLE (submission_id uuid, transaction_id uuid, status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE transaction_row public.member_fee_bank_transactions;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF p_comparison_confirmed IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'A second manager must attest to the banking-app comparison';
  END IF;
  SELECT s.* INTO submission_row FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  SELECT t.* INTO transaction_row FROM public.member_fee_bank_transactions AS t
  WHERE t.submission_id = submission_row.id FOR UPDATE;
  IF NOT FOUND OR transaction_row.bank_transaction_reference IS NOT NULL
    OR transaction_row.verification_state <> 'awaiting_secondary_review'
    OR transaction_row.verified_by = p_admin_id OR transaction_row.second_reviewed_by IS NOT NULL THEN
    RAISE EXCEPTION 'Fallback transaction is not eligible for a second review';
  END IF;
  UPDATE public.member_fee_bank_transactions AS t SET
    verification_state = 'verified', second_reviewed_by = p_admin_id, second_reviewed_at = now()
  WHERE t.id = transaction_row.id;
  UPDATE public.member_fee_submissions AS s SET status = 'confirmed', confirmed_at = now(),
    confirmed_by = p_admin_id, received_amount_vnd = transaction_row.received_amount_vnd
  WHERE s.id = submission_row.id AND s.status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission changed during confirmation'; END IF;
  UPDATE public.member_fee_members AS m SET effective_status = 'confirmed'
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during confirmation'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_verified', 'bank_transaction', transaction_row.id,
    jsonb_build_object('verification_state', 'awaiting_secondary_review'),
    jsonb_build_object('verification_state', 'verified', 'second_reviewed_by', p_admin_id),
    'Distinct manager independently reviewed the fallback locator, proof, and bank transaction'
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_confirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_row.id,
      'received_amount_vnd', transaction_row.received_amount_vnd)
  );
  RETURN QUERY SELECT submission_row.id, transaction_row.id, 'confirmed'::text;
END;
$$;
