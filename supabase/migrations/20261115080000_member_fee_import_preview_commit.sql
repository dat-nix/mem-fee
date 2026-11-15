-- Bind the administrator's reviewed CSV preview to the exact server payload,
-- payment references, collection configuration and roster state.

ALTER TABLE public.member_fee_semesters
  ADD COLUMN IF NOT EXISTS config_revision bigint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS roster_revision bigint NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.member_fee_bump_collection_config_revision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF ROW(
    NEW.name, NEW.fee_amount_vnd, NEW.bank_name, NEW.bank_account_number,
    NEW.account_holder, NEW.qr_image_path, NEW.start_date, NEW.deadline_at,
    NEW.reference_prefix
  ) IS DISTINCT FROM ROW(
    OLD.name, OLD.fee_amount_vnd, OLD.bank_name, OLD.bank_account_number,
    OLD.account_holder, OLD.qr_image_path, OLD.start_date, OLD.deadline_at,
    OLD.reference_prefix
  ) THEN
    NEW.config_revision := OLD.config_revision + 1;
  ELSE
    NEW.config_revision := OLD.config_revision;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS member_fee_collection_config_revision ON public.member_fee_semesters;
CREATE TRIGGER member_fee_collection_config_revision
BEFORE UPDATE ON public.member_fee_semesters
FOR EACH ROW EXECUTE FUNCTION public.member_fee_bump_collection_config_revision();

CREATE OR REPLACE FUNCTION public.member_fee_bump_roster_revision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE target_collection_id uuid;
DECLARE changed boolean := true;
BEGIN
  IF TG_OP = 'UPDATE' AND ROW(
    NEW.semester_id, NEW.full_name, NEW.oldbies_email, NEW.newbies_email,
    NEW.reference_code, NEW.dob, NEW.role, NEW.department, NEW.school,
    NEW.major, NEW.phone_number, NEW.facebook_link, NEW.internal_note
  ) IS NOT DISTINCT FROM ROW(
    OLD.semester_id, OLD.full_name, OLD.oldbies_email, OLD.newbies_email,
    OLD.reference_code, OLD.dob, OLD.role, OLD.department, OLD.school,
    OLD.major, OLD.phone_number, OLD.facebook_link, OLD.internal_note
  ) THEN
    changed := false;
  END IF;
  IF NOT changed THEN RETURN NEW; END IF;

  IF TG_OP = 'INSERT' THEN
    UPDATE public.member_fee_semesters
      SET roster_revision = roster_revision + 1 WHERE id = NEW.semester_id;
    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    UPDATE public.member_fee_semesters
      SET roster_revision = roster_revision + 1 WHERE id = OLD.semester_id;
    RETURN OLD;
  END IF;

  FOR target_collection_id IN
    SELECT DISTINCT target_id
    FROM unnest(ARRAY[OLD.semester_id, NEW.semester_id]) AS target(target_id)
    ORDER BY target_id
  LOOP
    UPDATE public.member_fee_semesters
      SET roster_revision = roster_revision + 1 WHERE id = target_collection_id;
  END LOOP;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS member_fee_roster_revision ON public.member_fee_members;
CREATE TRIGGER member_fee_roster_revision
AFTER INSERT OR UPDATE OR DELETE ON public.member_fee_members
FOR EACH ROW EXECUTE FUNCTION public.member_fee_bump_roster_revision();

CREATE TABLE IF NOT EXISTS public.member_fee_import_previews (
  token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE CASCADE,
  actor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  config_revision bigint NOT NULL,
  roster_revision bigint NOT NULL,
  source_sha256 text NOT NULL CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
  row_count integer NOT NULL CHECK (row_count BETWEEN 1 AND 5000),
  preview_rows jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  committed_at timestamptz,
  committed_count integer,
  invalidated_at timestamptz,
  CHECK (expires_at > created_at),
  CHECK ((committed_at IS NULL) = (committed_count IS NULL)),
  CHECK (committed_count IS NULL OR committed_count = row_count),
  CHECK (committed_at IS NULL OR invalidated_at IS NULL),
  CHECK (
    (committed_at IS NULL AND invalidated_at IS NULL AND preview_rows IS NOT NULL)
    OR ((committed_at IS NOT NULL OR invalidated_at IS NOT NULL) AND preview_rows IS NULL)
  ),
  CHECK (preview_rows IS NULL OR jsonb_typeof(preview_rows) = 'array')
);

CREATE INDEX IF NOT EXISTS member_fee_import_previews_expiry
  ON public.member_fee_import_previews (expires_at);
CREATE INDEX IF NOT EXISTS member_fee_import_previews_collection_actor
  ON public.member_fee_import_previews (semester_id, actor_id, created_at DESC);

ALTER TABLE public.member_fee_import_previews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.member_fee_import_previews FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.member_fee_create_import_preview_v1(
  p_token_hash text,
  p_semester_id uuid,
  p_actor_id uuid,
  p_config_revision bigint,
  p_roster_revision bigint,
  p_source_sha256 text,
  p_rows jsonb
)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE collection_row public.member_fee_semesters;
DECLARE new_expiry timestamptz := now() + interval '15 minutes';
DECLARE row_total integer;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_actor_id);
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$'
    OR p_source_sha256 IS NULL OR p_source_sha256 !~ '^[0-9a-f]{64}$'
    OR p_config_revision IS NULL OR p_roster_revision IS NULL
    OR p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN
    RAISE EXCEPTION 'Invalid import preview' USING ERRCODE = '22023';
  END IF;
  row_total := jsonb_array_length(p_rows);
  IF row_total < 1 OR row_total > 5000 THEN
    RAISE EXCEPTION 'Invalid import preview row count' USING ERRCODE = '22023';
  END IF;

  SELECT s.* INTO collection_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = p_semester_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found' USING ERRCODE = 'P0002'; END IF;
  IF collection_row.status <> 'draft' THEN
    RAISE EXCEPTION 'Roster imports are allowed only while a collection is draft' USING ERRCODE = '55000';
  END IF;
  IF collection_row.config_revision <> p_config_revision
    OR collection_row.roster_revision <> p_roster_revision THEN
    RAISE EXCEPTION 'Collection or roster changed during preview' USING ERRCODE = '40001';
  END IF;

  -- Expired preview payloads are erased on subsequent import activity; recently
  -- completed/invalidated token markers remain briefly for safe replay responses.
  UPDATE public.member_fee_import_previews
    SET invalidated_at = now(), preview_rows = NULL
    WHERE expires_at <= now() AND preview_rows IS NOT NULL;
  DELETE FROM public.member_fee_import_previews
    WHERE (committed_at IS NOT NULL OR invalidated_at IS NOT NULL OR expires_at <= now())
      AND created_at < now() - interval '1 day';
  UPDATE public.member_fee_import_previews
    SET invalidated_at = now(), preview_rows = NULL
    WHERE semester_id = p_semester_id AND committed_at IS NULL
      AND invalidated_at IS NULL AND expires_at > now();

  INSERT INTO public.member_fee_import_previews (
    token_hash, semester_id, actor_id, config_revision, roster_revision,
    source_sha256, row_count, preview_rows, expires_at
  ) VALUES (
    p_token_hash, p_semester_id, p_actor_id, p_config_revision,
    p_roster_revision, p_source_sha256, row_total, p_rows, new_expiry
  );
  RETURN new_expiry;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_commit_import_preview_v1(
  p_token_hash text,
  p_actor_id uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE preview_row public.member_fee_import_previews;
DECLARE collection_row public.member_fee_semesters;
DECLARE collection_id uuid;
DECLARE imported integer;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_actor_id);
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invalid import preview token' USING ERRCODE = '55000';
  END IF;

  SELECT p.semester_id INTO collection_id
  FROM public.member_fee_import_previews AS p
  WHERE p.token_hash = p_token_hash;
  IF NOT FOUND THEN RAISE EXCEPTION 'Import preview not found' USING ERRCODE = '55000'; END IF;

  SELECT s.* INTO collection_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = collection_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found' USING ERRCODE = '55000'; END IF;

  SELECT p.* INTO preview_row
  FROM public.member_fee_import_previews AS p
  WHERE p.token_hash = p_token_hash
  FOR UPDATE;
  IF NOT FOUND OR preview_row.actor_id <> p_actor_id THEN
    RAISE EXCEPTION 'Import preview is not available to this manager' USING ERRCODE = '42501';
  END IF;
  IF preview_row.committed_at IS NOT NULL THEN
    RETURN preview_row.committed_count;
  END IF;
  IF preview_row.invalidated_at IS NOT NULL OR preview_row.expires_at <= now()
    OR preview_row.preview_rows IS NULL THEN
    RAISE EXCEPTION 'Import preview expired or replaced' USING ERRCODE = '55000';
  END IF;
  IF collection_row.status <> 'draft'
    OR collection_row.config_revision <> preview_row.config_revision
    OR collection_row.roster_revision <> preview_row.roster_revision THEN
    RAISE EXCEPTION 'Collection or roster changed after preview' USING ERRCODE = '40001';
  END IF;
  IF jsonb_typeof(preview_row.preview_rows) <> 'array'
    OR jsonb_array_length(preview_row.preview_rows) <> preview_row.row_count
    OR EXISTS (
      SELECT 1 FROM jsonb_array_elements(preview_row.preview_rows) AS r(value)
      WHERE r.value ->> 'semester_id' <> collection_id::text
        OR nullif(trim(r.value ->> 'full_name'), '') IS NULL
        OR nullif(trim(r.value ->> 'reference_code'), '') IS NULL
    ) THEN
    RAISE EXCEPTION 'Stored import preview failed validation' USING ERRCODE = '22023';
  END IF;

  -- The collection lock serializes imports and roster/config edits. This RPC,
  -- the legacy insert-only import, revision triggers and audit event all share
  -- one transaction. Any constraint or audit failure rolls back the whole set.
  imported := public.member_fee_import_members_v2(preview_row.preview_rows, p_actor_id);
  UPDATE public.member_fee_import_previews
    SET committed_at = now(), committed_count = imported, preview_rows = NULL
    WHERE token_hash = p_token_hash;
  RETURN imported;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_create_import_preview_v1(text, uuid, uuid, bigint, bigint, text, jsonb)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_commit_import_preview_v1(text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_create_import_preview_v1(text, uuid, uuid, bigint, bigint, text, jsonb)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_commit_import_preview_v1(text, uuid)
  TO service_role;

-- Imports must enter through the manager-bound, one-use preview transaction.
REVOKE ALL ON FUNCTION public.member_fee_import_members_v2(jsonb, uuid)
  FROM service_role;
