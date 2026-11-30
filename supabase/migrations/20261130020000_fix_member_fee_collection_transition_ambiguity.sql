CREATE OR REPLACE FUNCTION public.member_fee_transition_collection(
  p_semester_id uuid,
  p_action text,
  p_actor_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS TABLE (semester_id uuid, status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE collection_row public.member_fee_semesters;
DECLARE existing_open_id uuid;
DECLARE roster_count integer;
DECLARE before_data jsonb;
DECLARE after_data jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_action NOT IN ('open', 'close', 'reopen') THEN
    RAISE EXCEPTION 'Invalid collection transition';
  END IF;

  SELECT * INTO collection_row
  FROM public.member_fee_semesters
  WHERE id = p_semester_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  before_data := jsonb_build_object(
    'status', collection_row.status,
    'is_active', collection_row.is_active,
    'deadline_at', collection_row.deadline_at
  );

  IF p_action = 'open' THEN
    IF collection_row.status <> 'draft' THEN
      RAISE EXCEPTION 'Only draft collections can be opened';
    END IF;
    IF collection_row.deadline_at IS NULL THEN
      RAISE EXCEPTION 'A payment deadline is required before opening';
    END IF;
    SELECT count(*) INTO roster_count
    FROM public.member_fee_members AS members
    WHERE members.semester_id = collection_row.id;
    IF roster_count = 0 THEN
      RAISE EXCEPTION 'Import at least one member before opening';
    END IF;
    SELECT semesters.id INTO existing_open_id
    FROM public.member_fee_semesters AS semesters
    WHERE semesters.status = 'open' AND semesters.id <> collection_row.id
    LIMIT 1
    FOR UPDATE;
    IF existing_open_id IS NOT NULL THEN
      RAISE EXCEPTION 'Close the currently open collection before opening another';
    END IF;
    UPDATE public.member_fee_semesters
    SET is_active = false
    WHERE is_active = true AND id <> collection_row.id;
    UPDATE public.member_fee_semesters
    SET status = 'open', is_active = true, opened_at = now(), opened_by = p_actor_id,
        closed_at = NULL, closed_by = NULL
    WHERE id = collection_row.id
    RETURNING * INTO collection_row;
  ELSIF p_action = 'close' THEN
    IF collection_row.status <> 'open' THEN
      RAISE EXCEPTION 'Only open collections can be closed';
    END IF;
    UPDATE public.member_fee_semesters
    SET status = 'closed', is_active = true, closed_at = now(), closed_by = p_actor_id
    WHERE id = collection_row.id
    RETURNING * INTO collection_row;
  ELSE
    IF collection_row.status <> 'closed' THEN
      RAISE EXCEPTION 'Only closed collections can be reopened';
    END IF;
    IF length(trim(coalesce(p_reason, ''))) = 0 THEN
      RAISE EXCEPTION 'A reopen reason is required';
    END IF;
    SELECT semesters.id INTO existing_open_id
    FROM public.member_fee_semesters AS semesters
    WHERE semesters.status = 'open' AND semesters.id <> collection_row.id
    LIMIT 1
    FOR UPDATE;
    IF existing_open_id IS NOT NULL THEN
      RAISE EXCEPTION 'Close the currently open collection before reopening another';
    END IF;
    UPDATE public.member_fee_semesters
    SET is_active = false
    WHERE is_active = true AND id <> collection_row.id;
    UPDATE public.member_fee_semesters
    SET status = 'open', is_active = true, reopened_at = now(), reopened_by = p_actor_id,
        reopen_reason = left(trim(p_reason), 2000), closed_at = NULL, closed_by = NULL
    WHERE id = collection_row.id
    RETURNING * INTO collection_row;
  END IF;

  after_data := jsonb_build_object(
    'status', collection_row.status,
    'is_active', collection_row.is_active,
    'deadline_at', collection_row.deadline_at
  );
  PERFORM public.member_fee_write_audit_event(
    collection_row.id, NULL, NULL, p_actor_id, 'collection_' || p_action,
    'collection', collection_row.id, before_data, after_data,
    CASE WHEN p_action = 'reopen' THEN left(trim(p_reason), 2000) ELSE NULL END
  );
  RETURN QUERY SELECT collection_row.id, collection_row.status;
END;
$$;
