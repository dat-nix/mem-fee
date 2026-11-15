-- Persist failed verification attempts instead of raising after the update.
-- PostgreSQL rolls back all writes made by a function when it raises, which
-- would otherwise make the per-challenge attempt limit ineffective.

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

  IF NOT FOUND THEN
    RETURN;
  END IF;

  IF challenge.member_id IS NULL
    OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL
    OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges AS c
      SET attempts = c.attempts + 1
      WHERE c.id = p_challenge_id;
    END IF;
    RETURN;
  END IF;

  SELECT s.* INTO semester_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true;
  IF NOT FOUND THEN
    RETURN;
  END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id
    AND m.semester_id = challenge.semester_id
    AND (m.oldbies_email_normalized = challenge.email_normalized
      OR m.newbies_email_normalized = challenge.email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN;
  END IF;

  UPDATE public.member_fee_verification_challenges AS c
  SET verification_token_hash = p_verification_token_hash, verified_at = now()
  WHERE c.id = p_challenge_id;

  RETURN QUERY SELECT member_row.id, member_row.semester_id, member_row.full_name,
    member_row.reference_code, member_row.effective_status, semester_row.fee_amount_vnd;
END;
$$;

