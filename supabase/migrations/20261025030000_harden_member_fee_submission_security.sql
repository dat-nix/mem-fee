-- Member Fee security hardening:
-- 1. Email-possession challenges are opaque and service-role only.
-- 2. Submission creation and challenge consumption are atomic.
-- 3. Review and notification claims are compare-and-set transitions.
-- 4. Member Fee proof uploads are server-side and use the service role.

CREATE TABLE IF NOT EXISTS public.member_fee_verification_challenges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE CASCADE,
  member_id uuid REFERENCES public.member_fee_members(id) ON DELETE CASCADE,
  email_normalized text NOT NULL,
  code_hash text NOT NULL,
  verification_token_hash text,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0 AND attempts <= 10),
  delivery_state text NOT NULL DEFAULT 'not_sent'
    CHECK (delivery_state IN ('not_sent', 'sent', 'failed')),
  delivery_error text,
  expires_at timestamptz NOT NULL,
  verified_at timestamptz,
  consumed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.member_fee_verification_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.member_fee_verification_challenges FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.member_fee_verification_challenges TO service_role;

ALTER TABLE public.member_fee_submissions
  DROP CONSTRAINT IF EXISTS member_fee_submissions_notification_state_check;
ALTER TABLE public.member_fee_submissions
  ADD CONSTRAINT member_fee_submissions_notification_state_check
  CHECK (notification_state IN ('not_sent', 'sending', 'sent', 'failed'));
ALTER TABLE public.member_fee_submissions
  ADD COLUMN IF NOT EXISTS notification_started_at timestamptz;

REVOKE ALL ON TABLE public.member_fee_semesters FROM anon, authenticated;
REVOKE ALL ON TABLE public.member_fee_members FROM anon, authenticated;
REVOKE ALL ON TABLE public.member_fee_submissions FROM anon, authenticated;
REVOKE ALL ON FUNCTION public.is_member_fee_manager() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_member_fee_manager() TO authenticated;

CREATE INDEX IF NOT EXISTS member_fee_verification_challenges_expiry
  ON public.member_fee_verification_challenges (expires_at);

CREATE TABLE IF NOT EXISTS public.member_fee_member_emails (
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE CASCADE,
  email_normalized text NOT NULL,
  member_id uuid NOT NULL REFERENCES public.member_fee_members(id) ON DELETE CASCADE,
  PRIMARY KEY (semester_id, email_normalized),
  UNIQUE (member_id, email_normalized)
);

ALTER TABLE public.member_fee_member_emails ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.member_fee_member_emails FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.member_fee_member_emails TO service_role;

DO $$
BEGIN
  IF EXISTS (
    SELECT semester_id, email_normalized
    FROM (
      SELECT semester_id, oldbies_email_normalized AS email_normalized
      FROM public.member_fee_members
      WHERE oldbies_email_normalized IS NOT NULL
      UNION ALL
      SELECT semester_id, newbies_email_normalized AS email_normalized
      FROM public.member_fee_members
      WHERE newbies_email_normalized IS NOT NULL
    ) AS identities
    GROUP BY semester_id, email_normalized
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Existing Member Fee email identity conflicts must be resolved before hardening';
  END IF;
END;
$$;

INSERT INTO public.member_fee_member_emails (semester_id, email_normalized, member_id)
SELECT semester_id, oldbies_email_normalized, id
FROM public.member_fee_members
WHERE oldbies_email_normalized IS NOT NULL
UNION ALL
SELECT semester_id, newbies_email_normalized, id
FROM public.member_fee_members
WHERE newbies_email_normalized IS NOT NULL
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.member_fee_sync_email_identities()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  DELETE FROM public.member_fee_member_emails WHERE member_id = NEW.id;
  IF NEW.oldbies_email_normalized IS NOT NULL THEN
    INSERT INTO public.member_fee_member_emails (semester_id, email_normalized, member_id)
    VALUES (NEW.semester_id, NEW.oldbies_email_normalized, NEW.id);
  END IF;
  IF NEW.newbies_email_normalized IS NOT NULL THEN
    INSERT INTO public.member_fee_member_emails (semester_id, email_normalized, member_id)
    VALUES (NEW.semester_id, NEW.newbies_email_normalized, NEW.id);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS member_fee_sync_email_identities ON public.member_fee_members;
CREATE CONSTRAINT TRIGGER member_fee_sync_email_identities
AFTER INSERT OR UPDATE OF semester_id, oldbies_email, newbies_email
ON public.member_fee_members
DEFERRABLE INITIALLY IMMEDIATE
FOR EACH ROW EXECUTE FUNCTION public.member_fee_sync_email_identities();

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
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  challenge public.member_fee_verification_challenges;
  member_row public.member_fee_members;
  semester_row public.member_fee_semesters;
BEGIN
  SELECT * INTO challenge
  FROM public.member_fee_verification_challenges
  WHERE id = p_challenge_id
  FOR UPDATE;

  IF NOT FOUND OR challenge.member_id IS NULL
    OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL
    OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF FOUND AND challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges
      SET attempts = attempts + 1
      WHERE id = p_challenge_id;
    END IF;
    RAISE EXCEPTION 'Invalid or expired verification code';
  END IF;

  SELECT * INTO semester_row
  FROM public.member_fee_semesters
  WHERE id = challenge.semester_id AND is_active = true;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fee semester is no longer active';
  END IF;

  SELECT * INTO member_row
  FROM public.member_fee_members
  WHERE id = challenge.member_id
    AND semester_id = challenge.semester_id
    AND (
      oldbies_email_normalized = challenge.email_normalized
      OR newbies_email_normalized = challenge.email_normalized
    )
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member verification failed';
  END IF;

  UPDATE public.member_fee_verification_challenges
  SET verification_token_hash = p_verification_token_hash,
      verified_at = now()
  WHERE id = p_challenge_id;

  RETURN QUERY SELECT
    member_row.id,
    member_row.semester_id,
    member_row.full_name,
    member_row.reference_code,
    member_row.effective_status,
    semester_row.fee_amount_vnd;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_create_submission(
  p_challenge_id uuid,
  p_verification_token_hash text,
  p_full_name text,
  p_proof_storage_key text
)
RETURNS TABLE (reference_code text, member_id uuid, semester_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  challenge public.member_fee_verification_challenges;
  member_row public.member_fee_members;
  semester_row public.member_fee_semesters;
BEGIN
  SELECT * INTO challenge
  FROM public.member_fee_verification_challenges
  WHERE id = p_challenge_id
  FOR UPDATE;

  IF NOT FOUND OR challenge.member_id IS NULL
    OR challenge.verified_at IS NULL
    OR challenge.verification_token_hash IS DISTINCT FROM p_verification_token_hash
    OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Verification is invalid or expired';
  END IF;

  SELECT * INTO semester_row
  FROM public.member_fee_semesters
  WHERE id = challenge.semester_id AND is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fee semester is no longer active';
  END IF;

  SELECT * INTO member_row
  FROM public.member_fee_members
  WHERE id = challenge.member_id AND semester_id = challenge.semester_id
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
    member_row.id, member_row.semester_id, member_row.reference_code, p_proof_storage_key
  );

  UPDATE public.member_fee_members
  SET effective_status = 'pending'
  WHERE id = member_row.id AND effective_status IN ('unpaid', 'rejected');

  UPDATE public.member_fee_verification_challenges
  SET consumed_at = now()
  WHERE id = challenge.id;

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
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  submission public.member_fee_submissions;
BEGIN
  IF p_action NOT IN ('confirm', 'reject')
    OR (p_action = 'reject' AND length(trim(coalesce(p_reason, ''))) = 0)
    OR p_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid review request';
  END IF;

  SELECT * INTO submission
  FROM public.member_fee_submissions
  WHERE id = p_submission_id AND status = 'pending'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Submission is no longer pending';
  END IF;

  IF p_action = 'confirm' THEN
    UPDATE public.member_fee_submissions
    SET status = 'confirmed', confirmed_at = now(), confirmed_by = p_admin_id,
        rejection_reason = null
    WHERE id = submission.id;
    UPDATE public.member_fee_members
    SET effective_status = 'confirmed'
    WHERE id = submission.member_id AND effective_status = 'pending';
  ELSE
    UPDATE public.member_fee_submissions
    SET status = 'rejected', rejected_at = now(), rejection_reason = trim(p_reason),
        notification_state = 'failed', notification_error = null
    WHERE id = submission.id;
    UPDATE public.member_fee_members
    SET effective_status = 'rejected'
    WHERE id = submission.member_id AND effective_status = 'pending';
  END IF;

  RETURN QUERY SELECT submission.id, submission.member_id,
    CASE WHEN p_action = 'confirm' THEN 'confirmed' ELSE 'rejected' END,
    CASE WHEN p_action = 'confirm' THEN null ELSE trim(p_reason) END,
    submission.notification_attempts;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_claim_notification(p_submission_id uuid)
RETURNS TABLE (member_id uuid, rejection_reason text, attempt integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  UPDATE public.member_fee_submissions
  SET notification_state = 'sending',
      notification_attempts = notification_attempts + 1,
      notification_error = null,
      notification_started_at = now()
  WHERE id = p_submission_id
    AND status = 'rejected'
    AND rejection_reason IS NOT NULL
    AND (
      notification_state = 'failed'
      OR (
        notification_state = 'sending'
        AND notification_started_at < now() - interval '10 minutes'
      )
    )
  RETURNING member_fee_submissions.member_id,
    member_fee_submissions.rejection_reason,
    member_fee_submissions.notification_attempts;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_finish_notification(
  p_submission_id uuid,
  p_success boolean,
  p_error text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE changed integer;
BEGIN
  UPDATE public.member_fee_submissions
  SET notification_state = CASE WHEN p_success THEN 'sent' ELSE 'failed' END,
      notification_error = CASE WHEN p_success THEN null ELSE left(p_error, 500) END,
      notification_started_at = CASE WHEN p_success THEN null ELSE notification_started_at END
  WHERE id = p_submission_id AND notification_state = 'sending';
  GET DIAGNOSTICS changed = ROW_COUNT;
  RETURN changed = 1;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_review_submission(uuid, text, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_claim_notification(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_finish_notification(uuid, boolean, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_review_submission(uuid, text, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_claim_notification(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_finish_notification(uuid, boolean, text) TO service_role;
