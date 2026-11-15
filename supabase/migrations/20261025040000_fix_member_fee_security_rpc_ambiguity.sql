-- Qualify columns whose names overlap with RETURNS TABLE output variables.
-- This forward-only correction keeps the hardening migration applied safely.

CREATE OR REPLACE FUNCTION public.member_fee_verify_challenge(
  p_challenge_id uuid,
  p_code_hash text,
  p_verification_token_hash text
)
RETURNS TABLE (
  member_id uuid,
  semester_id uuid,
  full_name text,
  reference_code text,
  effective_status text,
  fee_amount_vnd integer
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  challenge public.member_fee_verification_challenges;
  member_row public.member_fee_members;
  semester_row public.member_fee_semesters;
BEGIN
  SELECT c.* INTO challenge
  FROM public.member_fee_verification_challenges AS c
  WHERE c.id = p_challenge_id
  FOR UPDATE;

  IF NOT FOUND OR challenge.member_id IS NULL
    OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL
    OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF FOUND AND challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges AS c
      SET attempts = c.attempts + 1
      WHERE c.id = p_challenge_id;
    END IF;
    RAISE EXCEPTION 'Invalid or expired verification code';
  END IF;

  SELECT s.* INTO semester_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'Fee semester is no longer active'; END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id
    AND m.semester_id = challenge.semester_id
    AND (m.oldbies_email_normalized = challenge.email_normalized
      OR m.newbies_email_normalized = challenge.email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member verification failed'; END IF;

  UPDATE public.member_fee_verification_challenges AS c
  SET verification_token_hash = p_verification_token_hash, verified_at = now()
  WHERE c.id = p_challenge_id;

  RETURN QUERY SELECT member_row.id, member_row.semester_id, member_row.full_name,
    member_row.reference_code, member_row.effective_status, semester_row.fee_amount_vnd;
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
  semester_row public.member_fee_semesters;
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

  SELECT s.* INTO semester_row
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
