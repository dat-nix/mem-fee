-- Preserve the active-semester invariant when an invalid target is supplied.
-- The previous function cleared the current semester before checking whether
-- the requested target existed.

CREATE OR REPLACE FUNCTION public.member_fee_set_active_semester(target_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.member_fee_semesters
    WHERE id = target_id
  ) THEN
    RAISE EXCEPTION 'Semester not found';
  END IF;

  UPDATE public.member_fee_semesters
  SET is_active = false, updated_at = now()
  WHERE is_active = true;

  UPDATE public.member_fee_semesters
  SET is_active = true, updated_at = now()
  WHERE id = target_id;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_set_active_semester(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_set_active_semester(uuid)
  TO service_role;
