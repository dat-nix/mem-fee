-- A resend also invalidates verified-but-unconsumed challenges. Otherwise an
-- older submission token could remain usable after a replacement code is sent.

CREATE OR REPLACE FUNCTION public.member_fee_issue_challenge(
  p_challenge_id uuid,
  p_email_normalized text,
  p_code_hash text,
  p_expires_at timestamptz
)
RETURNS TABLE (challenge_id uuid, recipient_email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  active_semester public.member_fee_semesters;
  member_row public.member_fee_members;
BEGIN
  SELECT s.* INTO active_semester
  FROM public.member_fee_semesters AS s
  WHERE s.is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.semester_id = active_semester.id
    AND (m.oldbies_email_normalized = p_email_normalized
      OR m.newbies_email_normalized = p_email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  UPDATE public.member_fee_verification_challenges AS c
  SET invalidated_at = now()
  WHERE c.semester_id = active_semester.id
    AND c.member_id = member_row.id
    AND c.email_normalized = p_email_normalized
    AND c.consumed_at IS NULL
    AND c.invalidated_at IS NULL;

  INSERT INTO public.member_fee_verification_challenges (
    id, semester_id, member_id, email_normalized, code_hash, expires_at
  ) VALUES (
    p_challenge_id, active_semester.id, member_row.id,
    p_email_normalized, p_code_hash, p_expires_at
  );

  RETURN QUERY SELECT p_challenge_id,
    CASE WHEN member_row.oldbies_email_normalized = p_email_normalized
      THEN member_row.oldbies_email ELSE member_row.newbies_email END;
END;
$$;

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
  IF NOT FOUND OR challenge.member_id IS NULL
    OR challenge.verified_at IS NULL
    OR challenge.invalidated_at IS NOT NULL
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
  IF member_row.effective_status = 'confirmed' THEN
    RAISE EXCEPTION 'Fee has already been confirmed';
  END IF;
  IF member_row.effective_status = 'pending' THEN
    RAISE EXCEPTION 'A submission is already pending';
  END IF;
  IF p_proof_storage_key NOT LIKE challenge.semester_id::text || '/' || challenge.member_id::text || '/%' THEN
    RAISE EXCEPTION 'Invalid proof storage key';
  END IF;

  INSERT INTO public.member_fee_submissions (
    member_id, semester_id, reference_code, proof_storage_key
  ) VALUES (
    member_row.id, member_row.semester_id, member_row.reference_code,
    p_proof_storage_key
  );

  UPDATE public.member_fee_members AS m
  SET effective_status = 'pending'
  WHERE m.id = member_row.id AND m.effective_status IN ('unpaid', 'rejected');

  UPDATE public.member_fee_verification_challenges AS c
  SET consumed_at = now()
  WHERE c.id = challenge.id;

  RETURN QUERY SELECT member_row.reference_code, member_row.id,
    member_row.semester_id;
END;
$$;

