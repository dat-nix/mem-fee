-- Serialize challenge replacement and invalidate older challenges for the same
-- member, normalized email, and active semester.

ALTER TABLE public.member_fee_verification_challenges
  ADD COLUMN IF NOT EXISTS invalidated_at timestamptz;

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
    AND c.verified_at IS NULL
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
  IF NOT FOUND THEN RETURN; END IF;

  IF challenge.member_id IS NULL
    OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL
    OR challenge.invalidated_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL
    OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges AS c
      SET attempts = c.attempts + 1 WHERE c.id = p_challenge_id;
    END IF;
    RETURN;
  END IF;

  SELECT s.* INTO semester_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true;
  IF NOT FOUND THEN RETURN; END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id
    AND m.semester_id = challenge.semester_id
    AND (m.oldbies_email_normalized = challenge.email_normalized
      OR m.newbies_email_normalized = challenge.email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  UPDATE public.member_fee_verification_challenges AS c
  SET verification_token_hash = p_verification_token_hash, verified_at = now()
  WHERE c.id = p_challenge_id;

  RETURN QUERY SELECT member_row.id, member_row.semester_id,
    member_row.full_name, member_row.reference_code,
    member_row.effective_status, semester_row.fee_amount_vnd;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_issue_challenge(uuid, text, text, timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_issue_challenge(uuid, text, text, timestamptz)
  TO service_role;

