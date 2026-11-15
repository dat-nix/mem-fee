-- Explicit, audited correction path for roster rows before a collection opens.
-- Imports stay insert-only; this RPC is the only application path that can
-- change an existing draft roster member.

CREATE OR REPLACE FUNCTION public.member_fee_update_draft_member(
  p_member_id uuid,
  p_full_name text,
  p_oldbies_email text,
  p_newbies_email text,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE member_row public.member_fee_members;
DECLARE collection_status text;
DECLARE before_data jsonb;
DECLARE after_row public.member_fee_members;
BEGIN
  IF p_actor_id IS NULL
    OR length(trim(coalesce(p_full_name, ''))) = 0
    OR length(trim(coalesce(p_full_name, ''))) > 200 THEN
    RAISE EXCEPTION 'Invalid roster correction';
  END IF;

  SELECT * INTO member_row
  FROM public.member_fee_members
  WHERE id = p_member_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member not found'; END IF;
  SELECT status INTO collection_status
  FROM public.member_fee_semesters
  WHERE id = member_row.semester_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  IF collection_status <> 'draft' THEN
    RAISE EXCEPTION 'Only draft roster members can be edited';
  END IF;

  before_data := jsonb_build_object(
    'full_name', member_row.full_name,
    'oldbies_email', member_row.oldbies_email,
    'newbies_email', member_row.newbies_email
  );
  UPDATE public.member_fee_members
  SET full_name = trim(p_full_name),
      oldbies_email = nullif(trim(coalesce(p_oldbies_email, '')), ''),
      newbies_email = nullif(trim(coalesce(p_newbies_email, '')), '')
  WHERE id = p_member_id
  RETURNING * INTO after_row;

  PERFORM public.member_fee_write_audit_event(
    after_row.semester_id, after_row.id, NULL, p_actor_id,
    'roster_member_corrected', 'member', after_row.id, before_data,
    jsonb_build_object(
      'full_name', after_row.full_name,
      'oldbies_email', after_row.oldbies_email,
      'newbies_email', after_row.newbies_email
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_update_draft_member(uuid, text, text, text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_update_draft_member(uuid, text, text, text, uuid)
  TO service_role;
