ALTER TABLE public.member_fee_submissions
  ADD COLUMN IF NOT EXISTS notification_attempts integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS notification_error text;

CREATE UNIQUE INDEX IF NOT EXISTS one_pending_member_fee_submission
  ON public.member_fee_submissions (member_id) WHERE status = 'pending';

CREATE OR REPLACE FUNCTION public.member_fee_set_active_semester(target_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.member_fee_semesters SET is_active = false WHERE is_active = true;
  UPDATE public.member_fee_semesters SET is_active = true, updated_at = now() WHERE id = target_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Semester not found'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.member_fee_set_active_semester(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_set_active_semester(uuid) TO service_role;
