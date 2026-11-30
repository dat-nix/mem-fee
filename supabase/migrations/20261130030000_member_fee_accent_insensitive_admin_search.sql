CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION public.member_fee_search_member_ids(
  p_semester_id uuid,
  p_query text
)
RETURNS TABLE (member_id uuid)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE needle text;
BEGIN
  needle := lower(trim(coalesce(p_query, '')));
  needle := replace(needle, chr(92), chr(92) || chr(92));
  needle := replace(needle, '%', chr(92) || '%');
  needle := replace(needle, '_', chr(92) || '_');

  RETURN QUERY
  SELECT members.id
  FROM public.member_fee_members AS members
  WHERE members.semester_id = p_semester_id
    AND (
      extensions.unaccent(lower(coalesce(members.full_name, ''))) ILIKE
        '%' || extensions.unaccent(needle) || '%' ESCAPE chr(92)
      OR lower(coalesce(members.oldbies_email, '')) ILIKE
        '%' || needle || '%' ESCAPE chr(92)
      OR lower(coalesce(members.newbies_email, '')) ILIKE
        '%' || needle || '%' ESCAPE chr(92)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_search_member_ids(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_search_member_ids(uuid, text)
  TO service_role;
