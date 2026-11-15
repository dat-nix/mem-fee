-- Make verified member lookup and the database resubmission boundary choose
-- the same deterministic latest rejected submission. Harden fallback finalize.
CREATE OR REPLACE FUNCTION public.member_fee_verify_challenge(
  p_challenge_id uuid,
  p_code_hash text,
  p_verification_token_hash text
)
RETURNS TABLE (
  member_id uuid, semester_id uuid, full_name text, reference_code text,
  effective_status text, fee_amount_vnd integer, collection_status text,
  deadline_at timestamptz, rejection_reason text,
  latest_rejected_submission_id uuid, resubmission_requested_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE challenge public.member_fee_verification_challenges;
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE latest_rejection text;
DECLARE rejected_submission_id uuid;
DECLARE request_at timestamptz;
BEGIN
  SELECT c.* INTO challenge FROM public.member_fee_verification_challenges c
  WHERE c.id = p_challenge_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  IF challenge.member_id IS NULL OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL OR challenge.invalidated_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges SET attempts = attempts + 1
      WHERE id = p_challenge_id;
    END IF;
    RETURN;
  END IF;
  SELECT s.* INTO collection_row FROM public.member_fee_semesters s
  WHERE s.id = challenge.semester_id AND s.is_active = true
    AND s.status IN ('open', 'closed');
  IF NOT FOUND THEN RETURN; END IF;
  SELECT m.* INTO member_row FROM public.member_fee_members m
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
    AND (m.oldbies_email_normalized = challenge.email_normalized
      OR m.newbies_email_normalized = challenge.email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE public.member_fee_verification_challenges
  SET verification_token_hash = p_verification_token_hash, verified_at = now()
  WHERE id = p_challenge_id;
  UPDATE public.member_fee_members SET
    last_verified_email_normalized = challenge.email_normalized, last_verified_at = now()
  WHERE id = member_row.id;
  SELECT s.id, s.rejection_reason, s.resubmission_requested_at
  INTO rejected_submission_id, latest_rejection, request_at
  FROM public.member_fee_submissions s
  WHERE s.member_id = member_row.id AND s.semester_id = member_row.semester_id
    AND s.status = 'rejected'
  ORDER BY s.submitted_at DESC, s.id DESC LIMIT 1;
  RETURN QUERY SELECT member_row.id, member_row.semester_id, member_row.full_name,
    member_row.reference_code, member_row.effective_status, collection_row.fee_amount_vnd,
    collection_row.status, collection_row.deadline_at, latest_rejection,
    rejected_submission_id, request_at;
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
  SELECT s.* INTO submission_row FROM public.member_fee_submissions s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  SELECT t.* INTO transaction_row FROM public.member_fee_bank_transactions t
  WHERE t.submission_id = submission_row.id FOR UPDATE;
  IF NOT FOUND OR transaction_row.bank_transaction_reference IS NOT NULL
    OR transaction_row.verification_state <> 'awaiting_secondary_review'
    OR transaction_row.verified_by = p_admin_id OR transaction_row.second_reviewed_by IS NOT NULL
    OR transaction_row.comparison_confirmed IS DISTINCT FROM true
    OR transaction_row.fallback_attested IS DISTINCT FROM true
    OR transaction_row.receiving_bank_name IS NULL
    OR transaction_row.receiving_account_identity IS NULL
    OR transaction_row.statement_locator IS NULL
    OR transaction_row.statement_period_start IS NULL
    OR transaction_row.statement_period_end IS NULL THEN
    RAISE EXCEPTION 'Fallback transaction is not eligible for a second review';
  END IF;
  UPDATE public.member_fee_bank_transactions t SET
    verification_state = 'verified', second_reviewed_by = p_admin_id, second_reviewed_at = now()
  WHERE t.id = transaction_row.id;
  UPDATE public.member_fee_submissions s SET status = 'confirmed', confirmed_at = now(),
    confirmed_by = p_admin_id, received_amount_vnd = transaction_row.received_amount_vnd
  WHERE s.id = submission_row.id AND s.status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission changed during confirmation'; END IF;
  UPDATE public.member_fee_members m SET effective_status = 'confirmed'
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

REVOKE ALL ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_finalize_fallback_confirmation(uuid, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_finalize_fallback_confirmation(uuid, uuid, boolean) TO service_role;
