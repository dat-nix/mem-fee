-- Production-readiness workflows for Member Fee.
--
-- This migration is deliberately forward-only. Existing active collections are
-- treated as open so the already-running public flow is not silently disabled.
-- New collections use the explicit draft -> open -> closed lifecycle below.

ALTER TABLE public.member_fee_semesters
  ADD COLUMN IF NOT EXISTS status text,
  ADD COLUMN IF NOT EXISTS deadline_at timestamptz,
  ADD COLUMN IF NOT EXISTS opened_at timestamptz,
  ADD COLUMN IF NOT EXISTS opened_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS closed_at timestamptz,
  ADD COLUMN IF NOT EXISTS closed_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS reopened_at timestamptz,
  ADD COLUMN IF NOT EXISTS reopened_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS reopen_reason text;

UPDATE public.member_fee_semesters
SET status = CASE WHEN is_active THEN 'open' ELSE 'draft' END
WHERE status IS NULL;

ALTER TABLE public.member_fee_semesters
  ALTER COLUMN status SET DEFAULT 'draft',
  ALTER COLUMN status SET NOT NULL;

ALTER TABLE public.member_fee_semesters
  DROP CONSTRAINT IF EXISTS member_fee_semesters_status_check,
  ADD CONSTRAINT member_fee_semesters_status_check
    CHECK (status IN ('draft', 'open', 'closed')),
  DROP CONSTRAINT IF EXISTS member_fee_semesters_active_status_check,
  ADD CONSTRAINT member_fee_semesters_active_status_check
    CHECK (NOT (status = 'draft' AND is_active)),
  DROP CONSTRAINT IF EXISTS member_fee_semesters_deadline_after_start_check,
  ADD CONSTRAINT member_fee_semesters_deadline_after_start_check
    CHECK (
      deadline_at IS NULL
      OR deadline_at >= (start_date::timestamp AT TIME ZONE 'Asia/Ho_Chi_Minh')
    ),
  DROP CONSTRAINT IF EXISTS member_fee_semesters_reopen_reason_check,
  ADD CONSTRAINT member_fee_semesters_reopen_reason_check
    CHECK (
      reopened_at IS NULL
      OR (reopen_reason IS NOT NULL AND length(trim(reopen_reason)) > 0)
    );

CREATE INDEX IF NOT EXISTS member_fee_semesters_status_start_date
  ON public.member_fee_semesters (status, start_date DESC);

ALTER TABLE public.member_fee_members
  ADD COLUMN IF NOT EXISTS last_verified_email_normalized text,
  ADD COLUMN IF NOT EXISTS last_verified_at timestamptz;

ALTER TABLE public.member_fee_submissions
  ADD COLUMN IF NOT EXISTS fee_amount_vnd_snapshot integer,
  ADD COLUMN IF NOT EXISTS received_amount_vnd integer,
  ADD COLUMN IF NOT EXISTS rejected_by uuid REFERENCES auth.users(id);

UPDATE public.member_fee_submissions AS submission
SET fee_amount_vnd_snapshot = semester.fee_amount_vnd
FROM public.member_fee_semesters AS semester
WHERE semester.id = submission.semester_id
  AND submission.fee_amount_vnd_snapshot IS NULL;

UPDATE public.member_fee_submissions
SET received_amount_vnd = fee_amount_vnd_snapshot
WHERE status = 'confirmed' AND received_amount_vnd IS NULL;

ALTER TABLE public.member_fee_submissions
  ALTER COLUMN fee_amount_vnd_snapshot SET NOT NULL,
  DROP CONSTRAINT IF EXISTS member_fee_submissions_fee_snapshot_check,
  ADD CONSTRAINT member_fee_submissions_fee_snapshot_check
    CHECK (fee_amount_vnd_snapshot > 0),
  DROP CONSTRAINT IF EXISTS member_fee_submissions_received_amount_check,
  ADD CONSTRAINT member_fee_submissions_received_amount_check
    CHECK (received_amount_vnd IS NULL OR received_amount_vnd > 0);

CREATE TABLE IF NOT EXISTS public.member_fee_submission_proofs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  submission_id uuid NOT NULL REFERENCES public.member_fee_submissions(id) ON DELETE CASCADE,
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE RESTRICT,
  storage_key text NOT NULL,
  content_type text NOT NULL CHECK (content_type IN ('image/jpeg', 'image/png', 'image/webp')),
  byte_size integer NOT NULL CHECK (byte_size > 0 AND byte_size <= 5242880),
  position smallint NOT NULL CHECK (position BETWEEN 1 AND 3),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (submission_id, position),
  UNIQUE (storage_key)
);

INSERT INTO public.member_fee_submission_proofs (
  submission_id, semester_id, storage_key, content_type, byte_size, position
)
SELECT
  submission.id,
  submission.semester_id,
  submission.proof_storage_key,
  CASE
    WHEN lower(submission.proof_storage_key) LIKE '%.png' THEN 'image/png'
    WHEN lower(submission.proof_storage_key) LIKE '%.webp' THEN 'image/webp'
    ELSE 'image/jpeg'
  END,
  1,
  1
FROM public.member_fee_submissions AS submission
WHERE NOT EXISTS (
  SELECT 1
  FROM public.member_fee_submission_proofs AS proof
  WHERE proof.submission_id = submission.id
);

CREATE INDEX IF NOT EXISTS member_fee_submission_proofs_submission
  ON public.member_fee_submission_proofs (submission_id, position);

CREATE TABLE IF NOT EXISTS public.member_fee_bank_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE RESTRICT,
  member_id uuid NOT NULL REFERENCES public.member_fee_members(id) ON DELETE RESTRICT,
  submission_id uuid NOT NULL UNIQUE REFERENCES public.member_fee_submissions(id) ON DELETE RESTRICT,
  bank_transaction_reference text,
  statement_locator text,
  dedupe_key text NOT NULL UNIQUE,
  transaction_occurred_at timestamptz NOT NULL,
  received_amount_vnd integer NOT NULL CHECK (received_amount_vnd > 0),
  transfer_description text NOT NULL CHECK (length(trim(transfer_description)) > 0),
  admin_note text,
  comparison_confirmed boolean NOT NULL DEFAULT false CHECK (comparison_confirmed),
  fallback_attested boolean NOT NULL DEFAULT false,
  verified_by uuid NOT NULL REFERENCES auth.users(id),
  verified_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (bank_transaction_reference IS NOT NULL AND length(trim(bank_transaction_reference)) > 0)
    OR (
      bank_transaction_reference IS NULL
      AND statement_locator IS NOT NULL
      AND length(trim(statement_locator)) > 0
      AND fallback_attested
    )
  )
);

CREATE INDEX IF NOT EXISTS member_fee_bank_transactions_semester
  ON public.member_fee_bank_transactions (semester_id, transaction_occurred_at DESC);

CREATE TABLE IF NOT EXISTS public.member_fee_reminder_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE RESTRICT,
  member_id uuid NOT NULL REFERENCES public.member_fee_members(id) ON DELETE RESTRICT,
  category text NOT NULL CHECK (category IN ('unpaid', 'pending', 'rejected')),
  recipient_email text NOT NULL,
  status text NOT NULL DEFAULT 'sending'
    CHECK (status IN ('sending', 'sent', 'failed')),
  requested_by uuid NOT NULL REFERENCES auth.users(id),
  requested_at timestamptz NOT NULL DEFAULT now(),
  sent_at timestamptz,
  error text,
  CHECK (
    (status = 'sent' AND sent_at IS NOT NULL)
    OR (status <> 'sent')
  )
);

CREATE INDEX IF NOT EXISTS member_fee_reminder_attempts_history
  ON public.member_fee_reminder_attempts (semester_id, member_id, category, requested_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS one_sending_member_fee_reminder
  ON public.member_fee_reminder_attempts (semester_id, member_id, category)
  WHERE status = 'sending';

CREATE TABLE IF NOT EXISTS public.member_fee_admin_audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  semester_id uuid REFERENCES public.member_fee_semesters(id) ON DELETE RESTRICT,
  member_id uuid REFERENCES public.member_fee_members(id) ON DELETE RESTRICT,
  submission_id uuid REFERENCES public.member_fee_submissions(id) ON DELETE RESTRICT,
  actor_id uuid NOT NULL REFERENCES auth.users(id),
  action text NOT NULL CHECK (length(trim(action)) > 0 AND length(action) <= 80),
  entity_type text NOT NULL CHECK (length(trim(entity_type)) > 0 AND length(entity_type) <= 80),
  entity_id uuid,
  before_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  after_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  reason text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS member_fee_admin_audit_events_semester_created
  ON public.member_fee_admin_audit_events (semester_id, created_at DESC);
CREATE INDEX IF NOT EXISTS member_fee_admin_audit_events_submission_created
  ON public.member_fee_admin_audit_events (submission_id, created_at DESC);

ALTER TABLE public.member_fee_submission_proofs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_fee_bank_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_fee_reminder_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_fee_admin_audit_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  public.member_fee_submission_proofs,
  public.member_fee_bank_transactions,
  public.member_fee_reminder_attempts,
  public.member_fee_admin_audit_events
FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE
  public.member_fee_submission_proofs,
  public.member_fee_bank_transactions,
  public.member_fee_reminder_attempts
TO service_role;
GRANT SELECT, INSERT ON TABLE public.member_fee_admin_audit_events TO service_role;

CREATE OR REPLACE FUNCTION public.member_fee_prevent_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Member Fee audit events are append-only';
END;
$$;

DROP TRIGGER IF EXISTS member_fee_prevent_audit_mutation ON public.member_fee_admin_audit_events;
CREATE TRIGGER member_fee_prevent_audit_mutation
BEFORE UPDATE OR DELETE ON public.member_fee_admin_audit_events
FOR EACH ROW EXECUTE FUNCTION public.member_fee_prevent_audit_mutation();

CREATE OR REPLACE FUNCTION public.member_fee_write_audit_event(
  p_semester_id uuid,
  p_member_id uuid,
  p_submission_id uuid,
  p_actor_id uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid,
  p_before_data jsonb DEFAULT '{}'::jsonb,
  p_after_data jsonb DEFAULT '{}'::jsonb,
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE event_id uuid;
BEGIN
  IF p_actor_id IS NULL
    OR length(trim(coalesce(p_action, ''))) = 0
    OR length(trim(coalesce(p_entity_type, ''))) = 0 THEN
    RAISE EXCEPTION 'Invalid audit event';
  END IF;

  INSERT INTO public.member_fee_admin_audit_events (
    semester_id, member_id, submission_id, actor_id, action, entity_type,
    entity_id, before_data, after_data, reason
  ) VALUES (
    p_semester_id, p_member_id, p_submission_id, p_actor_id,
    left(trim(p_action), 80), left(trim(p_entity_type), 80), p_entity_id,
    coalesce(p_before_data, '{}'::jsonb), coalesce(p_after_data, '{}'::jsonb),
    nullif(left(trim(coalesce(p_reason, '')), 2000), '')
  ) RETURNING id INTO event_id;
  RETURN event_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_protect_open_collection_configuration()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF OLD.status <> 'draft' AND (
    NEW.name IS DISTINCT FROM OLD.name
    OR NEW.fee_amount_vnd IS DISTINCT FROM OLD.fee_amount_vnd
    OR NEW.bank_name IS DISTINCT FROM OLD.bank_name
    OR NEW.bank_account_number IS DISTINCT FROM OLD.bank_account_number
    OR NEW.account_holder IS DISTINCT FROM OLD.account_holder
    OR NEW.qr_image_path IS DISTINCT FROM OLD.qr_image_path
    OR NEW.start_date IS DISTINCT FROM OLD.start_date
    OR NEW.deadline_at IS DISTINCT FROM OLD.deadline_at
    OR NEW.reference_prefix IS DISTINCT FROM OLD.reference_prefix
  ) THEN
    RAISE EXCEPTION 'Collection financial settings are locked after opening';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS member_fee_protect_open_collection_configuration ON public.member_fee_semesters;
CREATE TRIGGER member_fee_protect_open_collection_configuration
BEFORE UPDATE ON public.member_fee_semesters
FOR EACH ROW EXECUTE FUNCTION public.member_fee_protect_open_collection_configuration();

CREATE OR REPLACE FUNCTION public.member_fee_enforce_confirmed_transaction()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.status = 'confirmed'
    AND NOT EXISTS (
      SELECT 1 FROM public.member_fee_bank_transactions AS transaction
      WHERE transaction.submission_id = NEW.id
    )
    AND NEW.confirmed_at >= now() - interval '1 minute' THEN
    RAISE EXCEPTION 'A confirmed submission requires a recorded bank transaction';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS member_fee_enforce_confirmed_transaction ON public.member_fee_submissions;
CREATE CONSTRAINT TRIGGER member_fee_enforce_confirmed_transaction
AFTER INSERT OR UPDATE OF status, confirmed_at ON public.member_fee_submissions
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION public.member_fee_enforce_confirmed_transaction();

CREATE OR REPLACE FUNCTION public.member_fee_create_collection(
  p_name text,
  p_fee_amount_vnd integer,
  p_bank_name text,
  p_bank_account_number text,
  p_account_holder text,
  p_start_date date,
  p_deadline_at timestamptz,
  p_reference_prefix text,
  p_actor_id uuid
)
RETURNS TABLE (semester_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE created public.member_fee_semesters;
BEGIN
  IF p_actor_id IS NULL OR p_deadline_at IS NULL THEN
    RAISE EXCEPTION 'A manager and deadline are required';
  END IF;

  INSERT INTO public.member_fee_semesters (
    name, fee_amount_vnd, bank_name, bank_account_number, account_holder,
    start_date, deadline_at, reference_prefix, status, is_active
  ) VALUES (
    trim(p_name), p_fee_amount_vnd, trim(p_bank_name), trim(p_bank_account_number),
    trim(p_account_holder), p_start_date, p_deadline_at,
    upper(trim(p_reference_prefix)), 'draft', false
  ) RETURNING * INTO created;

  PERFORM public.member_fee_write_audit_event(
    created.id, NULL, NULL, p_actor_id, 'collection_created', 'collection',
    created.id, '{}'::jsonb,
    jsonb_build_object(
      'name', created.name,
      'fee_amount_vnd', created.fee_amount_vnd,
      'deadline_at', created.deadline_at,
      'status', created.status
    )
  );
  RETURN QUERY SELECT created.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_update_draft_collection(
  p_semester_id uuid,
  p_name text,
  p_fee_amount_vnd integer,
  p_bank_name text,
  p_bank_account_number text,
  p_account_holder text,
  p_start_date date,
  p_deadline_at timestamptz,
  p_reference_prefix text,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE before_row public.member_fee_semesters;
DECLARE after_row public.member_fee_semesters;
BEGIN
  IF p_actor_id IS NULL OR p_deadline_at IS NULL THEN
    RAISE EXCEPTION 'A manager and deadline are required';
  END IF;
  SELECT * INTO before_row
  FROM public.member_fee_semesters
  WHERE id = p_semester_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  IF before_row.status <> 'draft' THEN
    RAISE EXCEPTION 'Only draft collections can be edited';
  END IF;

  UPDATE public.member_fee_semesters
  SET name = trim(p_name),
      fee_amount_vnd = p_fee_amount_vnd,
      bank_name = trim(p_bank_name),
      bank_account_number = trim(p_bank_account_number),
      account_holder = trim(p_account_holder),
      start_date = p_start_date,
      deadline_at = p_deadline_at,
      reference_prefix = upper(trim(p_reference_prefix))
  WHERE id = p_semester_id
  RETURNING * INTO after_row;

  PERFORM public.member_fee_write_audit_event(
    after_row.id, NULL, NULL, p_actor_id, 'collection_updated', 'collection',
    after_row.id,
    jsonb_build_object(
      'name', before_row.name,
      'fee_amount_vnd', before_row.fee_amount_vnd,
      'bank_name', before_row.bank_name,
      'bank_account_number', before_row.bank_account_number,
      'account_holder', before_row.account_holder,
      'deadline_at', before_row.deadline_at,
      'reference_prefix', before_row.reference_prefix
    ),
    jsonb_build_object(
      'name', after_row.name,
      'fee_amount_vnd', after_row.fee_amount_vnd,
      'bank_name', after_row.bank_name,
      'bank_account_number', after_row.bank_account_number,
      'account_holder', after_row.account_holder,
      'deadline_at', after_row.deadline_at,
      'reference_prefix', after_row.reference_prefix
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_set_collection_qr(
  p_semester_id uuid,
  p_qr_image_path text,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE collection_row public.member_fee_semesters;
DECLARE old_path text;
BEGIN
  IF p_actor_id IS NULL OR length(trim(coalesce(p_qr_image_path, ''))) = 0 THEN
    RAISE EXCEPTION 'Invalid QR update';
  END IF;
  SELECT * INTO collection_row
  FROM public.member_fee_semesters
  WHERE id = p_semester_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  IF collection_row.status <> 'draft' THEN
    RAISE EXCEPTION 'Only draft collection settings can be changed';
  END IF;
  old_path := collection_row.qr_image_path;
  UPDATE public.member_fee_semesters
  SET qr_image_path = p_qr_image_path
  WHERE id = p_semester_id;
  PERFORM public.member_fee_write_audit_event(
    p_semester_id, NULL, NULL, p_actor_id, 'collection_qr_updated', 'collection',
    p_semester_id, jsonb_build_object('qr_image_path', old_path),
    jsonb_build_object('qr_image_path', p_qr_image_path)
  );
END;
$$;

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
    FROM public.member_fee_members
    WHERE semester_id = collection_row.id;
    IF roster_count = 0 THEN
      RAISE EXCEPTION 'Import at least one member before opening';
    END IF;
    SELECT id INTO existing_open_id
    FROM public.member_fee_semesters
    WHERE status = 'open' AND id <> collection_row.id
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
    SELECT id INTO existing_open_id
    FROM public.member_fee_semesters
    WHERE status = 'open' AND id <> collection_row.id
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

CREATE OR REPLACE FUNCTION public.member_fee_import_members_v2(
  p_rows jsonb,
  p_actor_id uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE row_data jsonb;
DECLARE collection_row public.member_fee_semesters;
DECLARE collection_id uuid;
DECLARE imported integer := 0;
BEGIN
  IF p_actor_id IS NULL OR jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN
    RAISE EXCEPTION 'Invalid roster import';
  END IF;
  collection_id := (p_rows -> 0 ->> 'semester_id')::uuid;
  SELECT * INTO collection_row
  FROM public.member_fee_semesters
  WHERE id = collection_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  IF collection_row.status <> 'draft' THEN
    RAISE EXCEPTION 'Roster imports are allowed only while a collection is draft';
  END IF;

  FOR row_data IN SELECT value FROM jsonb_array_elements(p_rows)
  LOOP
    IF (row_data ->> 'semester_id')::uuid <> collection_id THEN
      RAISE EXCEPTION 'Roster rows must belong to one collection';
    END IF;
    INSERT INTO public.member_fee_members (
      semester_id, full_name, oldbies_email, newbies_email, dob, role,
      department, school, major, phone_number, facebook_link, internal_note,
      reference_code
    ) VALUES (
      collection_id, row_data ->> 'full_name', NULLIF(row_data ->> 'oldbies_email', ''),
      NULLIF(row_data ->> 'newbies_email', ''), NULLIF(row_data ->> 'dob', '')::date,
      NULLIF(row_data ->> 'role', ''), NULLIF(row_data ->> 'department', ''),
      NULLIF(row_data ->> 'school', ''), NULLIF(row_data ->> 'major', ''),
      NULLIF(row_data ->> 'phone_number', ''), NULLIF(row_data ->> 'facebook_link', ''),
      NULLIF(row_data ->> 'internal_note', ''), row_data ->> 'reference_code'
    );
    imported := imported + 1;
  END LOOP;

  PERFORM public.member_fee_write_audit_event(
    collection_id, NULL, NULL, p_actor_id, 'roster_imported', 'collection',
    collection_id, '{}'::jsonb, jsonb_build_object('imported_count', imported)
  );
  RETURN imported;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_issue_challenge(
  p_challenge_id uuid,
  p_email_normalized text,
  p_code_hash text,
  p_expires_at timestamptz
)
RETURNS TABLE (challenge_id uuid, recipient_email text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE active_collection public.member_fee_semesters;
DECLARE member_row public.member_fee_members;
BEGIN
  SELECT s.* INTO active_collection
  FROM public.member_fee_semesters AS s
  WHERE s.is_active = true AND s.status IN ('open', 'closed')
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.semester_id = active_collection.id
    AND (m.oldbies_email_normalized = p_email_normalized
      OR m.newbies_email_normalized = p_email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  UPDATE public.member_fee_verification_challenges AS c
  SET invalidated_at = now()
  WHERE c.semester_id = active_collection.id
    AND c.member_id = member_row.id
    AND c.email_normalized = p_email_normalized
    AND c.consumed_at IS NULL
    AND c.invalidated_at IS NULL;

  INSERT INTO public.member_fee_verification_challenges (
    id, semester_id, member_id, email_normalized, code_hash, expires_at
  ) VALUES (
    p_challenge_id, active_collection.id, member_row.id,
    p_email_normalized, p_code_hash, p_expires_at
  );

  RETURN QUERY SELECT p_challenge_id,
    CASE WHEN member_row.oldbies_email_normalized = p_email_normalized
      THEN member_row.oldbies_email ELSE member_row.newbies_email END;
END;
$$;

DROP FUNCTION IF EXISTS public.member_fee_verify_challenge(uuid, text, text);
CREATE FUNCTION public.member_fee_verify_challenge(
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
  fee_amount_vnd integer,
  collection_status text,
  deadline_at timestamptz,
  rejection_reason text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE challenge public.member_fee_verification_challenges;
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE latest_rejection text;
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

  SELECT s.* INTO collection_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true
    AND s.status IN ('open', 'closed');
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
  UPDATE public.member_fee_members AS m
  SET last_verified_email_normalized = challenge.email_normalized,
      last_verified_at = now()
  WHERE m.id = member_row.id;

  SELECT submission.rejection_reason INTO latest_rejection
  FROM public.member_fee_submissions AS submission
  WHERE submission.member_id = member_row.id
    AND submission.status = 'rejected'
  ORDER BY submission.rejected_at DESC NULLS LAST, submission.submitted_at DESC
  LIMIT 1;

  RETURN QUERY SELECT member_row.id, member_row.semester_id,
    member_row.full_name, member_row.reference_code, member_row.effective_status,
    collection_row.fee_amount_vnd, collection_row.status, collection_row.deadline_at,
    latest_rejection;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_create_submission_v2(
  p_challenge_id uuid,
  p_verification_token_hash text,
  p_full_name text,
  p_proofs jsonb
)
RETURNS TABLE (reference_code text, member_id uuid, semester_id uuid, submission_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE challenge public.member_fee_verification_challenges;
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE proof_data jsonb;
DECLARE proof_key text;
DECLARE proof_content_type text;
DECLARE proof_size integer;
DECLARE position_value smallint := 0;
DECLARE primary_proof_key text;
DECLARE created_submission_id uuid;
BEGIN
  IF jsonb_typeof(p_proofs) <> 'array'
    OR jsonb_array_length(p_proofs) < 1
    OR jsonb_array_length(p_proofs) > 3 THEN
    RAISE EXCEPTION 'Submit between one and three proof images';
  END IF;

  SELECT c.* INTO challenge
  FROM public.member_fee_verification_challenges AS c
  WHERE c.id = p_challenge_id
  FOR UPDATE;
  IF NOT FOUND OR challenge.member_id IS NULL OR challenge.verified_at IS NULL
    OR challenge.invalidated_at IS NOT NULL
    OR challenge.verification_token_hash IS DISTINCT FROM p_verification_token_hash
    OR challenge.expires_at <= now() OR challenge.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Verification is invalid or expired';
  END IF;

  SELECT s.* INTO collection_row
  FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Fee collection is no longer active'; END IF;
  IF collection_row.status <> 'open' THEN
    RAISE EXCEPTION 'This collection is closed and cannot accept new submissions';
  END IF;

  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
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

  FOR proof_data IN SELECT value FROM jsonb_array_elements(p_proofs)
  LOOP
    position_value := position_value + 1;
    proof_key := proof_data ->> 'storage_key';
    proof_content_type := proof_data ->> 'content_type';
    proof_size := (proof_data ->> 'byte_size')::integer;
    IF proof_key IS NULL
      OR proof_key NOT LIKE challenge.semester_id::text || '/' || challenge.member_id::text || '/%'
      OR proof_content_type NOT IN ('image/jpeg', 'image/png', 'image/webp')
      OR proof_size IS NULL OR proof_size <= 0 OR proof_size > 5242880 THEN
      RAISE EXCEPTION 'Invalid proof image';
    END IF;
    IF primary_proof_key IS NULL THEN primary_proof_key := proof_key; END IF;
  END LOOP;

  IF (SELECT count(DISTINCT value ->> 'storage_key') FROM jsonb_array_elements(p_proofs))
    <> jsonb_array_length(p_proofs) THEN
    RAISE EXCEPTION 'Proof images must be distinct';
  END IF;

  INSERT INTO public.member_fee_submissions (
    member_id, semester_id, reference_code, proof_storage_key, fee_amount_vnd_snapshot
  ) VALUES (
    member_row.id, member_row.semester_id, member_row.reference_code,
    primary_proof_key, collection_row.fee_amount_vnd
  ) RETURNING id INTO created_submission_id;

  position_value := 0;
  FOR proof_data IN SELECT value FROM jsonb_array_elements(p_proofs)
  LOOP
    position_value := position_value + 1;
    INSERT INTO public.member_fee_submission_proofs (
      submission_id, semester_id, storage_key, content_type, byte_size, position
    ) VALUES (
      created_submission_id, member_row.semester_id, proof_data ->> 'storage_key',
      proof_data ->> 'content_type', (proof_data ->> 'byte_size')::integer, position_value
    );
  END LOOP;

  UPDATE public.member_fee_members AS m
  SET effective_status = 'pending'
  WHERE m.id = member_row.id AND m.effective_status IN ('unpaid', 'rejected');
  UPDATE public.member_fee_verification_challenges AS c
  SET consumed_at = now()
  WHERE c.id = challenge.id;

  RETURN QUERY SELECT member_row.reference_code, member_row.id,
    member_row.semester_id, created_submission_id;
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
DECLARE created_row record;
BEGIN
  SELECT * INTO created_row
  FROM public.member_fee_create_submission_v2(
    p_challenge_id,
    p_verification_token_hash,
    p_full_name,
    jsonb_build_array(
      jsonb_build_object(
        'storage_key', p_proof_storage_key,
        'content_type', CASE
          WHEN lower(p_proof_storage_key) LIKE '%.png' THEN 'image/png'
          WHEN lower(p_proof_storage_key) LIKE '%.webp' THEN 'image/webp'
          ELSE 'image/jpeg'
        END,
        'byte_size', 1
      )
    )
  );
  RETURN QUERY SELECT created_row.reference_code, created_row.member_id, created_row.semester_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_confirm_submission(
  p_submission_id uuid,
  p_admin_id uuid,
  p_bank_transaction_reference text,
  p_statement_locator text,
  p_transaction_occurred_at timestamptz,
  p_received_amount_vnd integer,
  p_transfer_description text,
  p_admin_note text,
  p_comparison_confirmed boolean,
  p_fallback_attested boolean
)
RETURNS TABLE (submission_id uuid, member_id uuid, transaction_id uuid, status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE reference_value text := nullif(trim(coalesce(p_bank_transaction_reference, '')), '');
DECLARE locator_value text := nullif(trim(coalesce(p_statement_locator, '')), '');
DECLARE dedupe_value text;
DECLARE transaction_id_value uuid;
BEGIN
  IF p_admin_id IS NULL OR p_comparison_confirmed IS DISTINCT FROM true
    OR p_transaction_occurred_at IS NULL
    OR p_transaction_occurred_at > now() + interval '1 day'
    OR p_received_amount_vnd IS NULL OR p_received_amount_vnd <= 0
    OR p_received_amount_vnd > 1000000000
    OR length(trim(coalesce(p_transfer_description, ''))) = 0
    OR length(trim(coalesce(p_transfer_description, ''))) > 2000
    OR length(trim(coalesce(p_admin_note, ''))) > 2000
    OR length(coalesce(reference_value, '')) > 200
    OR length(coalesce(locator_value, '')) > 300 THEN
    RAISE EXCEPTION 'Invalid bank verification details';
  END IF;
  IF reference_value IS NULL AND (locator_value IS NULL OR p_fallback_attested IS DISTINCT FROM true) THEN
    RAISE EXCEPTION 'A bank transaction ID or an attested statement-row locator is required';
  END IF;

  SELECT s.* INTO submission_row
  FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  IF reference_value IS NOT NULL
    AND lower(reference_value) = lower(submission_row.reference_code) THEN
    RAISE EXCEPTION 'The member payment reference is not a bank transaction ID';
  END IF;

  dedupe_value := CASE
    WHEN reference_value IS NOT NULL THEN 'bank-reference:' || lower(reference_value)
    ELSE 'statement-locator:' || lower(locator_value)
  END;
  IF EXISTS (
    SELECT 1 FROM public.member_fee_bank_transactions AS transaction
    WHERE transaction.dedupe_key = dedupe_value
  ) THEN
    RAISE EXCEPTION 'This bank transaction is already associated with a payment';
  END IF;

  BEGIN
    INSERT INTO public.member_fee_bank_transactions (
      semester_id, member_id, submission_id, bank_transaction_reference,
      statement_locator, dedupe_key, transaction_occurred_at, received_amount_vnd,
      transfer_description, admin_note, comparison_confirmed, fallback_attested,
      verified_by, verified_at
    ) VALUES (
      submission_row.semester_id, submission_row.member_id, submission_row.id,
      reference_value, locator_value, dedupe_value, p_transaction_occurred_at,
      p_received_amount_vnd, trim(p_transfer_description),
      nullif(trim(coalesce(p_admin_note, '')), ''), true,
      coalesce(p_fallback_attested, false), p_admin_id, now()
    ) RETURNING id INTO transaction_id_value;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'This bank transaction is already associated with a payment';
  END;

  UPDATE public.member_fee_submissions AS s
  SET status = 'confirmed', confirmed_at = now(), confirmed_by = p_admin_id,
      received_amount_vnd = p_received_amount_vnd, rejection_reason = NULL,
      rejected_at = NULL, rejected_by = NULL
  WHERE s.id = submission_row.id;
  UPDATE public.member_fee_members AS m
  SET effective_status = 'confirmed'
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending';

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    p_admin_id, 'payment_confirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object(
      'status', 'confirmed',
      'bank_transaction_id', transaction_id_value,
      'received_amount_vnd', p_received_amount_vnd,
      'transaction_occurred_at', p_transaction_occurred_at,
      'bank_reference_present', reference_value IS NOT NULL,
      'fallback_attested', coalesce(p_fallback_attested, false)
    )
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_id_value, 'confirmed'::text;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_reject_submission(
  p_submission_id uuid,
  p_reason text,
  p_admin_id uuid
)
RETURNS TABLE (submission_id uuid, member_id uuid, status text, rejection_reason text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  IF p_admin_id IS NULL OR reason_value IS NULL OR length(reason_value) > 2000 THEN
    RAISE EXCEPTION 'Invalid rejection request';
  END IF;
  SELECT s.* INTO submission_row
  FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;

  UPDATE public.member_fee_submissions AS s
  SET status = 'rejected', rejected_at = now(), rejected_by = p_admin_id,
      rejection_reason = reason_value, notification_state = 'failed',
      notification_error = NULL
  WHERE s.id = submission_row.id;
  UPDATE public.member_fee_members AS m
  SET effective_status = 'rejected'
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending';
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    p_admin_id, 'payment_rejected', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'rejected', 'reason', reason_value), reason_value
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, 'rejected'::text, reason_value;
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
DECLARE rejected_row record;
DECLARE attempts integer;
BEGIN
  IF p_action = 'confirm' THEN
    RAISE EXCEPTION 'Manual bank transaction details are required for confirmation';
  END IF;
  IF p_action <> 'reject' THEN RAISE EXCEPTION 'Invalid review request'; END IF;
  SELECT * INTO rejected_row
  FROM public.member_fee_reject_submission(p_submission_id, p_reason, p_admin_id);
  SELECT notification_attempts INTO attempts
  FROM public.member_fee_submissions
  WHERE id = rejected_row.submission_id;
  RETURN QUERY SELECT rejected_row.submission_id, rejected_row.member_id,
    rejected_row.status, rejected_row.rejection_reason, coalesce(attempts, 0);
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_claim_reminder(
  p_semester_id uuid,
  p_member_id uuid,
  p_category text,
  p_actor_id uuid
)
RETURNS TABLE (
  attempt_id uuid,
  member_id uuid,
  recipient_email text,
  full_name text,
  reference_code text,
  collection_name text,
  deadline_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE recipient text;
DECLARE created_attempt uuid;
BEGIN
  IF p_actor_id IS NULL OR p_category NOT IN ('unpaid', 'pending', 'rejected') THEN
    RAISE EXCEPTION 'Invalid reminder request';
  END IF;
  SELECT m.* INTO member_row
  FROM public.member_fee_members AS m
  WHERE m.id = p_member_id AND m.semester_id = p_semester_id
  FOR UPDATE;
  IF NOT FOUND OR member_row.effective_status = 'confirmed'
    OR member_row.effective_status <> p_category THEN
    RETURN;
  END IF;
  SELECT * INTO collection_row
  FROM public.member_fee_semesters
  WHERE id = p_semester_id;
  IF NOT FOUND THEN RETURN; END IF;

  recipient := coalesce(
    member_row.last_verified_email_normalized,
    member_row.oldbies_email_normalized,
    member_row.newbies_email_normalized
  );
  IF recipient IS NULL THEN RETURN; END IF;
  IF EXISTS (
    SELECT 1 FROM public.member_fee_reminder_attempts AS attempt
    WHERE attempt.semester_id = p_semester_id
      AND attempt.member_id = p_member_id
      AND attempt.category = p_category
      AND (
        (attempt.status = 'sent' AND attempt.sent_at > now() - interval '72 hours')
        OR (attempt.status = 'sending' AND attempt.requested_at > now() - interval '10 minutes')
      )
  ) THEN
    RETURN;
  END IF;

  INSERT INTO public.member_fee_reminder_attempts (
    semester_id, member_id, category, recipient_email, requested_by, status
  ) VALUES (
    p_semester_id, p_member_id, p_category, recipient, p_actor_id, 'sending'
  ) RETURNING id INTO created_attempt;

  RETURN QUERY SELECT created_attempt, member_row.id, recipient, member_row.full_name,
    member_row.reference_code, collection_row.name, collection_row.deadline_at;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_finish_reminder(
  p_attempt_id uuid,
  p_success boolean,
  p_error text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE attempt_row public.member_fee_reminder_attempts;
BEGIN
  SELECT * INTO attempt_row
  FROM public.member_fee_reminder_attempts
  WHERE id = p_attempt_id AND status = 'sending'
  FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE public.member_fee_reminder_attempts
  SET status = CASE WHEN p_success THEN 'sent' ELSE 'failed' END,
      sent_at = CASE WHEN p_success THEN now() ELSE NULL END,
      error = CASE WHEN p_success THEN NULL ELSE left(coalesce(p_error, 'Delivery failed'), 500) END
  WHERE id = attempt_row.id;
  PERFORM public.member_fee_write_audit_event(
    attempt_row.semester_id, attempt_row.member_id, NULL, attempt_row.requested_by,
    CASE WHEN p_success THEN 'reminder_sent' ELSE 'reminder_failed' END,
    'reminder_attempt', attempt_row.id, '{}'::jsonb,
    jsonb_build_object('category', attempt_row.category, 'recipient_email', attempt_row.recipient_email),
    CASE WHEN p_success THEN NULL ELSE left(coalesce(p_error, 'Delivery failed'), 500) END
  );
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_write_audit_event(uuid, uuid, uuid, uuid, text, text, uuid, jsonb, jsonb, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_collection(text, integer, text, text, text, date, timestamptz, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_update_draft_collection(uuid, text, integer, text, text, text, date, timestamptz, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_set_collection_qr(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_transition_collection(uuid, text, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_import_members_v2(jsonb, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_issue_challenge(uuid, text, text, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_submission_v2(uuid, text, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_confirm_submission(uuid, uuid, text, text, timestamptz, integer, text, text, boolean, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_review_submission(uuid, text, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_claim_reminder(uuid, uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_finish_reminder(uuid, boolean, text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.member_fee_write_audit_event(uuid, uuid, uuid, uuid, text, text, uuid, jsonb, jsonb, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_collection(text, integer, text, text, text, date, timestamptz, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_update_draft_collection(uuid, text, integer, text, text, text, date, timestamptz, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_set_collection_qr(uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_transition_collection(uuid, text, uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_import_members_v2(jsonb, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_issue_challenge(uuid, text, text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_submission_v2(uuid, text, text, jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_confirm_submission(uuid, uuid, text, text, timestamptz, integer, text, text, boolean, boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_review_submission(uuid, text, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_claim_reminder(uuid, uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_finish_reminder(uuid, boolean, text) TO service_role;
