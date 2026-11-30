ALTER TABLE public.member_fee_submissions
  ADD COLUMN IF NOT EXISTS reopened_at timestamptz,
  ADD COLUMN IF NOT EXISTS reopened_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS reopen_reason text;

CREATE OR REPLACE FUNCTION public.member_fee_reopen_submission(
  p_submission_id uuid,
  p_reason text,
  p_admin_id uuid
)
RETURNS TABLE (submission_id uuid, member_id uuid, status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE transaction_row public.member_fee_bank_transactions;
DECLARE reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF reason_value IS NULL OR length(reason_value) > 2000 THEN
    RAISE EXCEPTION 'A reopen reason is required';
  END IF;

  SELECT s.* INTO submission_row
  FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'confirmed'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer confirmed'; END IF;

  SELECT t.* INTO transaction_row
  FROM public.member_fee_bank_transactions AS t
  WHERE t.submission_id = submission_row.id
  FOR UPDATE;
  IF NOT FOUND OR transaction_row.verification_state <> 'verified' THEN
    RAISE EXCEPTION 'A verified transaction is required before reopening';
  END IF;

  UPDATE public.member_fee_submissions
  SET status = 'pending',
      confirmed_at = NULL,
      confirmed_by = NULL,
      reopened_at = now(),
      reopened_by = p_admin_id,
      reopen_reason = reason_value
  WHERE id = submission_row.id;

  UPDATE public.member_fee_members
  SET effective_status = 'pending'
  WHERE id = submission_row.member_id AND effective_status = 'confirmed';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during reopen'; END IF;

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    p_admin_id, 'payment_reopened', 'submission', submission_row.id,
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_row.id),
    jsonb_build_object('status', 'pending', 'bank_transaction_id', transaction_row.id),
    reason_value
  );

  RETURN QUERY SELECT submission_row.id, submission_row.member_id, 'pending'::text;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_reconfirm_submission(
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
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE transaction_row public.member_fee_bank_transactions;
DECLARE collection_row public.member_fee_semesters;
DECLARE reference_value text := nullif(trim(coalesce(p_bank_transaction_reference, '')), '');
DECLARE locator_value text := nullif(trim(coalesce(p_statement_locator, '')), '');
DECLARE account_value text;
DECLARE dedupe_value text;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF p_comparison_confirmed IS DISTINCT FROM true
    OR p_transaction_occurred_at IS NULL
    OR p_transaction_occurred_at > now() + interval '1 day'
    OR p_received_amount_vnd IS NULL OR p_received_amount_vnd <= 0
    OR p_received_amount_vnd > 1000000000
    OR length(trim(coalesce(p_transfer_description, ''))) = 0
    OR length(trim(p_transfer_description)) > 2000
    OR length(trim(coalesce(p_counterparty_information, ''))) > 500
    OR length(trim(coalesce(p_admin_note, ''))) > 2000
    OR length(coalesce(reference_value, '')) > 200
    OR length(coalesce(locator_value, '')) > 300 THEN
    RAISE EXCEPTION 'Invalid bank verification details';
  END IF;
  IF reference_value IS NULL AND (
    locator_value IS NULL OR p_fallback_attested IS DISTINCT FROM true
    OR p_statement_period_start IS NULL OR p_statement_period_end IS NULL
    OR p_statement_period_end < p_statement_period_start
  ) THEN
    RAISE EXCEPTION 'Fallback requires an attested statement locator and valid statement period';
  END IF;

  SELECT s.* INTO submission_row
  FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending' AND s.reopened_at IS NOT NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is not awaiting a reopened review'; END IF;

  SELECT t.* INTO transaction_row
  FROM public.member_fee_bank_transactions AS t
  WHERE t.submission_id = submission_row.id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The original transaction could not be found'; END IF;

  SELECT s.* INTO collection_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = submission_row.semester_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  account_value := regexp_replace(trim(collection_row.bank_account_number), '[[:space:]]', '', 'g');
  IF length(account_value) = 0 OR length(trim(collection_row.bank_name)) = 0 THEN
    RAISE EXCEPTION 'Receiving bank account identity is incomplete';
  END IF;
  IF reference_value IS NOT NULL AND lower(reference_value) = lower(submission_row.reference_code) THEN
    RAISE EXCEPTION 'The member payment reference is not a bank transaction ID';
  END IF;

  dedupe_value := CASE
    WHEN reference_value IS NOT NULL THEN
      'bank-id:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' || lower(reference_value)
    ELSE
      'statement-row:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' ||
      p_statement_period_start::text || ':' || p_statement_period_end::text || ':' || lower(locator_value)
  END;
  IF EXISTS (
    SELECT 1 FROM public.member_fee_bank_transactions AS other_transaction
    WHERE other_transaction.dedupe_key = dedupe_value
      AND other_transaction.id <> transaction_row.id
  ) THEN
    RAISE EXCEPTION 'This bank transaction is already associated with another payment';
  END IF;

  UPDATE public.member_fee_bank_transactions
  SET bank_transaction_reference = reference_value,
      statement_locator = locator_value,
      dedupe_key = dedupe_value,
      transaction_occurred_at = p_transaction_occurred_at,
      received_amount_vnd = p_received_amount_vnd,
      transfer_description = trim(p_transfer_description),
      admin_note = nullif(trim(coalesce(p_admin_note, '')), ''),
      comparison_confirmed = true,
      fallback_attested = coalesce(p_fallback_attested, false),
      verified_by = p_admin_id,
      verified_at = now(),
      receiving_bank_name = trim(collection_row.bank_name),
      receiving_account_identity = account_value,
      statement_period_start = CASE WHEN reference_value IS NULL THEN p_statement_period_start END,
      statement_period_end = CASE WHEN reference_value IS NULL THEN p_statement_period_end END,
      counterparty_information = nullif(trim(coalesce(p_counterparty_information, '')), ''),
      verification_state = CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END,
      second_reviewed_by = NULL,
      second_reviewed_at = NULL
  WHERE id = transaction_row.id;

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    p_admin_id, 'bank_transaction_reverified', 'bank_transaction', transaction_row.id,
    jsonb_build_object(
      'verification_state', transaction_row.verification_state,
      'bank_transaction_reference', transaction_row.bank_transaction_reference,
      'received_amount_vnd', transaction_row.received_amount_vnd
    ),
    jsonb_build_object(
      'verification_state', CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END,
      'bank_transaction_reference', reference_value,
      'received_amount_vnd', p_received_amount_vnd
    )
  );

  IF reference_value IS NULL THEN
    RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_row.id,
      'awaiting_secondary_review'::text;
    RETURN;
  END IF;

  UPDATE public.member_fee_submissions
  SET status = 'confirmed', confirmed_at = now(), confirmed_by = p_admin_id,
      received_amount_vnd = p_received_amount_vnd,
      rejection_reason = NULL, rejected_at = NULL, rejected_by = NULL
  WHERE id = submission_row.id;
  UPDATE public.member_fee_members
  SET effective_status = 'confirmed'
  WHERE id = submission_row.member_id AND effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during reconfirmation'; END IF;

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    p_admin_id, 'payment_reconfirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_row.id,
      'received_amount_vnd', p_received_amount_vnd)
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_row.id, 'confirmed'::text;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_reopen_submission(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_reconfirm_submission(uuid, uuid, text, text, date, date, timestamptz, integer, text, text, text, boolean, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_reopen_submission(uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_reconfirm_submission(uuid, uuid, text, text, date, date, timestamptz, integer, text, text, text, boolean, boolean) TO service_role;
