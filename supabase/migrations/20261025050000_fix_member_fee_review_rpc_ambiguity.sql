-- Qualify review/notification columns that overlap RETURNS TABLE variables.

CREATE OR REPLACE FUNCTION public.member_fee_create_submission(
  p_challenge_id uuid,
  p_verification_token_hash text,
  p_full_name text,
  p_proof_storage_key text
)
RETURNS TABLE (reference_code text, member_id uuid, semester_id uuid)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  challenge public.member_fee_verification_challenges;
  member_row public.member_fee_members;
BEGIN
  SELECT c.* INTO challenge
  FROM public.member_fee_verification_challenges AS c
  WHERE c.id = p_challenge_id
  FOR UPDATE;
  IF NOT FOUND OR challenge.member_id IS NULL OR challenge.verified_at IS NULL
    OR challenge.verification_token_hash IS DISTINCT FROM p_verification_token_hash
    OR challenge.expires_at <= now() OR challenge.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Verification is invalid or expired';
  END IF;

  PERFORM 1
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Fee semester is no longer active'; END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
  FOR UPDATE;
  IF NOT FOUND OR lower(trim(member_row.full_name)) <> lower(trim(p_full_name)) THEN
    RAISE EXCEPTION 'Member confirmation does not match';
  END IF;
  IF member_row.effective_status = 'confirmed' THEN RAISE EXCEPTION 'Fee has already been confirmed'; END IF;
  IF member_row.effective_status = 'pending' THEN RAISE EXCEPTION 'A submission is already pending'; END IF;
  IF p_proof_storage_key NOT LIKE challenge.semester_id::text || '/' || challenge.member_id::text || '/%' THEN
    RAISE EXCEPTION 'Invalid proof storage key';
  END IF;

  INSERT INTO public.member_fee_submissions (member_id, semester_id, reference_code, proof_storage_key)
  VALUES (member_row.id, member_row.semester_id, member_row.reference_code, p_proof_storage_key);
  UPDATE public.member_fee_members AS m SET effective_status = 'pending'
  WHERE m.id = member_row.id AND m.effective_status IN ('unpaid', 'rejected');
  UPDATE public.member_fee_verification_challenges AS c SET consumed_at = now()
  WHERE c.id = challenge.id;
  RETURN QUERY SELECT member_row.reference_code, member_row.id, member_row.semester_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_review_submission(
  p_submission_id uuid,
  p_action text,
  p_reason text,
  p_admin_id uuid
)
RETURNS TABLE (
  submission_id uuid,
  member_id uuid,
  status text,
  rejection_reason text,
  notification_attempts integer
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  submission public.member_fee_submissions;
BEGIN
  IF p_action NOT IN ('confirm', 'reject')
    OR (p_action = 'reject' AND length(trim(coalesce(p_reason, ''))) = 0)
    OR p_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid review request';
  END IF;

  SELECT s.* INTO submission
  FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;

  IF p_action = 'confirm' THEN
    UPDATE public.member_fee_submissions AS s
    SET status = 'confirmed', confirmed_at = now(), confirmed_by = p_admin_id,
        rejection_reason = null
    WHERE s.id = submission.id;
    UPDATE public.member_fee_members AS m SET effective_status = 'confirmed'
    WHERE m.id = submission.member_id AND m.effective_status = 'pending';
  ELSE
    UPDATE public.member_fee_submissions AS s
    SET status = 'rejected', rejected_at = now(), rejection_reason = trim(p_reason),
        notification_state = 'failed', notification_error = null
    WHERE s.id = submission.id;
    UPDATE public.member_fee_members AS m SET effective_status = 'rejected'
    WHERE m.id = submission.member_id AND m.effective_status = 'pending';
  END IF;

  RETURN QUERY SELECT submission.id, submission.member_id,
    CASE WHEN p_action = 'confirm' THEN 'confirmed'::text ELSE 'rejected'::text END,
    CASE WHEN p_action = 'confirm' THEN null::text ELSE trim(p_reason) END,
    submission.notification_attempts;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_claim_notification(p_submission_id uuid)
RETURNS TABLE (member_id uuid, rejection_reason text, attempt integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  UPDATE public.member_fee_submissions AS s
  SET notification_state = 'sending',
      notification_attempts = s.notification_attempts + 1,
      notification_error = null,
      notification_started_at = now()
  WHERE s.id = p_submission_id
    AND s.status = 'rejected'
    AND s.rejection_reason IS NOT NULL
    AND (
      s.notification_state = 'failed'
      OR (
        s.notification_state = 'sending'
        AND s.notification_started_at < now() - interval '10 minutes'
      )
    )
  RETURNING s.member_id, s.rejection_reason, s.notification_attempts;
END;
$$;
