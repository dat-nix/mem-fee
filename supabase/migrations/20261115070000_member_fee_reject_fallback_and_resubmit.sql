-- Preserve a declined fallback association while allowing the member to submit
-- replacement proof and the same real bank row to be reviewed again.
ALTER TABLE public.member_fee_bank_transactions
  DROP CONSTRAINT IF EXISTS member_fee_bank_transactions_verification_state_check,
  ADD CONSTRAINT member_fee_bank_transactions_verification_state_check
    CHECK (verification_state IN ('awaiting_secondary_review', 'verified', 'rejected'));

ALTER TABLE public.member_fee_bank_transactions
  DROP CONSTRAINT IF EXISTS member_fee_bank_transactions_dedupe_key_key;

DROP INDEX IF EXISTS public.member_fee_stable_bank_transaction_unique;
CREATE UNIQUE INDEX member_fee_stable_bank_transaction_unique
  ON public.member_fee_bank_transactions (
    lower(receiving_bank_name), lower(receiving_account_identity), lower(bank_transaction_reference)
  ) WHERE bank_transaction_reference IS NOT NULL
    AND receiving_bank_name IS NOT NULL AND receiving_account_identity IS NOT NULL
    AND verification_state <> 'rejected';

DROP INDEX IF EXISTS public.member_fee_statement_locator_unique;
CREATE UNIQUE INDEX member_fee_statement_locator_unique
  ON public.member_fee_bank_transactions (
    lower(receiving_bank_name), lower(receiving_account_identity),
    statement_period_start, statement_period_end, lower(statement_locator)
  ) WHERE bank_transaction_reference IS NULL
    AND statement_locator IS NOT NULL AND statement_period_start IS NOT NULL
    AND statement_period_end IS NOT NULL AND verification_state <> 'rejected';

CREATE OR REPLACE FUNCTION public.member_fee_reject_submission(
  p_submission_id uuid, p_reason text, p_admin_id uuid
)
RETURNS TABLE (submission_id uuid, member_id uuid, status text, rejection_reason text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE transaction_row public.member_fee_bank_transactions;
DECLARE reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF reason_value IS NULL OR length(reason_value) > 2000 THEN
    RAISE EXCEPTION 'Invalid rejection request';
  END IF;
  SELECT s.* INTO submission_row FROM public.member_fee_submissions s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;

  SELECT t.* INTO transaction_row FROM public.member_fee_bank_transactions t
  WHERE t.submission_id = submission_row.id
    AND t.verification_state = 'awaiting_secondary_review' FOR UPDATE;
  IF FOUND THEN
    UPDATE public.member_fee_bank_transactions t SET verification_state = 'rejected'
    WHERE t.id = transaction_row.id;
    PERFORM public.member_fee_write_audit_event(
      submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
      'bank_transaction_rejected', 'bank_transaction', transaction_row.id,
      jsonb_build_object('verification_state', 'awaiting_secondary_review'),
      jsonb_build_object('verification_state', 'rejected'), reason_value
    );
  END IF;

  UPDATE public.member_fee_submissions s SET status = 'rejected', rejected_at = now(),
    rejected_by = p_admin_id, rejection_reason = reason_value,
    resubmission_requested_at = now(), resubmission_requested_by = p_admin_id,
    notification_state = 'failed', notification_error = NULL
  WHERE s.id = submission_row.id;
  UPDATE public.member_fee_members m SET effective_status = 'rejected'
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during rejection'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_rejected', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'rejected', 'reason', reason_value), reason_value
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'resubmission_authorized', 'submission', submission_row.id,
    '{}'::jsonb, jsonb_build_object('member_id', submission_row.member_id,
      'resubmission_requested_at', now()), reason_value
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, 'rejected'::text, reason_value;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) TO service_role;
