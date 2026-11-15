-- P1 remediation: explicit closed-period replacement proofs, bank-account-scoped
-- transaction identity, second-person fallback review, and reminder recovery.
-- Forward-only: existing transactions/submissions/audit rows are preserved.

ALTER TABLE public.member_fee_submissions
  ADD COLUMN IF NOT EXISTS resubmission_of_submission_id uuid
    REFERENCES public.member_fee_submissions(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS resubmission_requested_at timestamptz,
  ADD COLUMN IF NOT EXISTS resubmission_requested_by uuid REFERENCES auth.users(id);

CREATE UNIQUE INDEX IF NOT EXISTS member_fee_one_replacement_per_submission
  ON public.member_fee_submissions (resubmission_of_submission_id)
  WHERE resubmission_of_submission_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS member_fee_submission_resubmission_chain
  ON public.member_fee_submissions (member_id, submitted_at DESC);

ALTER TABLE public.member_fee_admin_audit_events
  ALTER COLUMN actor_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS actor_kind text NOT NULL DEFAULT 'manager';
ALTER TABLE public.member_fee_admin_audit_events
  DROP CONSTRAINT IF EXISTS member_fee_admin_audit_events_actor_kind_check,
  ADD CONSTRAINT member_fee_admin_audit_events_actor_kind_check
    CHECK (actor_kind IN ('manager', 'member', 'system')),
  DROP CONSTRAINT IF EXISTS member_fee_admin_audit_events_actor_check,
  ADD CONSTRAINT member_fee_admin_audit_events_actor_check
    CHECK (actor_id IS NOT NULL OR actor_kind = 'member');

ALTER TABLE public.member_fee_bank_transactions
  ADD COLUMN IF NOT EXISTS receiving_bank_name text,
  ADD COLUMN IF NOT EXISTS receiving_account_identity text,
  ADD COLUMN IF NOT EXISTS statement_period_start date,
  ADD COLUMN IF NOT EXISTS statement_period_end date,
  ADD COLUMN IF NOT EXISTS counterparty_information text,
  ADD COLUMN IF NOT EXISTS verification_state text NOT NULL DEFAULT 'verified',
  ADD COLUMN IF NOT EXISTS second_reviewed_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS second_reviewed_at timestamptz;

UPDATE public.member_fee_bank_transactions AS transaction
SET receiving_bank_name = semester.bank_name,
    receiving_account_identity = regexp_replace(trim(semester.bank_account_number), '[[:space:]]', '', 'g')
FROM public.member_fee_semesters AS semester
WHERE semester.id = transaction.semester_id
  AND (transaction.receiving_bank_name IS NULL OR transaction.receiving_account_identity IS NULL);

ALTER TABLE public.member_fee_bank_transactions
  DROP CONSTRAINT IF EXISTS member_fee_bank_transactions_verification_state_check,
  ADD CONSTRAINT member_fee_bank_transactions_verification_state_check
    CHECK (verification_state IN ('awaiting_secondary_review', 'verified')),
  DROP CONSTRAINT IF EXISTS member_fee_bank_transactions_secondary_review_check,
  ADD CONSTRAINT member_fee_bank_transactions_secondary_review_check
    CHECK (
      (second_reviewed_by IS NULL AND second_reviewed_at IS NULL)
      OR (second_reviewed_by IS NOT NULL AND second_reviewed_at IS NOT NULL
        AND second_reviewed_by <> verified_by)
    ),
  DROP CONSTRAINT IF EXISTS member_fee_bank_transactions_statement_period_check,
  ADD CONSTRAINT member_fee_bank_transactions_statement_period_check
    CHECK (
      (statement_period_start IS NULL AND statement_period_end IS NULL)
      OR (statement_period_start IS NOT NULL AND statement_period_end IS NOT NULL
        AND statement_period_end >= statement_period_start)
    );

-- Existing confirmed rows are retained and backfilled from their collection's
-- receiving account. New rows are always written with these values by the RPC.
CREATE UNIQUE INDEX IF NOT EXISTS member_fee_stable_bank_transaction_unique
  ON public.member_fee_bank_transactions (
    lower(receiving_bank_name), lower(receiving_account_identity), lower(bank_transaction_reference)
  ) WHERE bank_transaction_reference IS NOT NULL
    AND receiving_bank_name IS NOT NULL AND receiving_account_identity IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS member_fee_statement_locator_unique
  ON public.member_fee_bank_transactions (
    lower(receiving_bank_name), lower(receiving_account_identity),
    statement_period_start, statement_period_end, lower(statement_locator)
  ) WHERE bank_transaction_reference IS NULL
    AND statement_locator IS NOT NULL AND statement_period_start IS NOT NULL
    AND statement_period_end IS NOT NULL;

CREATE OR REPLACE FUNCTION public.member_fee_lock_enabled_manager(p_actor_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_actor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.member_fee_managers AS manager
    WHERE manager.user_id = p_actor_id AND manager.enabled = true
    FOR SHARE
  ) THEN
    RAISE EXCEPTION 'An enabled manager is required';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.member_fee_lock_enabled_manager(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_lock_enabled_manager(uuid) TO service_role;

-- An existing submission's requested replacement is the only exception to
-- closed-period intake. The replacement is linked to its immediate rejected
-- predecessor, making each resubmission in the chain independently auditable.
DROP FUNCTION IF EXISTS public.member_fee_verify_challenge(uuid, text, text);
CREATE FUNCTION public.member_fee_verify_challenge(
  p_challenge_id uuid,
  p_code_hash text,
  p_verification_token_hash text
)
RETURNS TABLE (
  member_id uuid, semester_id uuid, full_name text, reference_code text,
  effective_status text, fee_amount_vnd integer, collection_status text,
  deadline_at timestamptz, rejection_reason text,
  latest_rejected_submission_id uuid, resubmission_requested_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE challenge public.member_fee_verification_challenges;
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE latest_rejection text;
DECLARE rejected_submission_id uuid;
DECLARE request_at timestamptz;
BEGIN
  SELECT c.* INTO challenge
  FROM public.member_fee_verification_challenges AS c
  WHERE c.id = p_challenge_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  IF challenge.member_id IS NULL OR challenge.expires_at <= now()
    OR challenge.consumed_at IS NOT NULL OR challenge.invalidated_at IS NOT NULL
    OR challenge.verified_at IS NOT NULL OR challenge.attempts >= 5
    OR challenge.code_hash <> p_code_hash THEN
    IF challenge.attempts < 5 AND challenge.verified_at IS NULL THEN
      UPDATE public.member_fee_verification_challenges
      SET attempts = attempts + 1 WHERE id = p_challenge_id;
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
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
    AND (m.oldbies_email_normalized = challenge.email_normalized
      OR m.newbies_email_normalized = challenge.email_normalized)
  FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  UPDATE public.member_fee_verification_challenges
  SET verification_token_hash = p_verification_token_hash, verified_at = now()
  WHERE id = p_challenge_id;
  UPDATE public.member_fee_members
  SET last_verified_email_normalized = challenge.email_normalized, last_verified_at = now()
  WHERE id = member_row.id;

  SELECT s.id, s.rejection_reason, s.resubmission_requested_at
  INTO rejected_submission_id, latest_rejection, request_at
  FROM public.member_fee_submissions AS s
  WHERE s.member_id = member_row.id AND s.semester_id = member_row.semester_id
    AND s.status = 'rejected'
  ORDER BY s.submitted_at DESC, s.id DESC LIMIT 1;

  RETURN QUERY SELECT member_row.id, member_row.semester_id, member_row.full_name,
    member_row.reference_code, member_row.effective_status,
    collection_row.fee_amount_vnd, collection_row.status, collection_row.deadline_at,
    latest_rejection, rejected_submission_id, request_at;
END;
$$;

DROP FUNCTION IF EXISTS public.member_fee_create_submission_v2(uuid, text, text, jsonb);
CREATE FUNCTION public.member_fee_create_submission_v2(
  p_challenge_id uuid,
  p_verification_token_hash text,
  p_full_name text,
  p_proofs jsonb,
  p_resubmission_of_submission_id uuid DEFAULT NULL
)
RETURNS TABLE (reference_code text, member_id uuid, semester_id uuid, submission_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE challenge public.member_fee_verification_challenges;
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE previous_submission public.member_fee_submissions;
DECLARE proof_data jsonb;
DECLARE proof_key text;
DECLARE proof_content_type text;
DECLARE proof_size integer;
DECLARE position_value smallint := 0;
DECLARE primary_proof_key text;
DECLARE created_submission_id uuid;
BEGIN
  IF jsonb_typeof(p_proofs) <> 'array' OR jsonb_array_length(p_proofs) < 1
    OR jsonb_array_length(p_proofs) > 3 THEN
    RAISE EXCEPTION 'Submit between one and three proof images';
  END IF;

  SELECT c.* INTO challenge FROM public.member_fee_verification_challenges AS c
  WHERE c.id = p_challenge_id FOR UPDATE;
  IF NOT FOUND OR challenge.member_id IS NULL OR challenge.verified_at IS NULL
    OR challenge.invalidated_at IS NOT NULL
    OR challenge.verification_token_hash IS DISTINCT FROM p_verification_token_hash
    OR challenge.expires_at <= now() OR challenge.consumed_at IS NOT NULL THEN
    RAISE EXCEPTION 'Verification is invalid or expired';
  END IF;

  SELECT s.* INTO collection_row FROM public.member_fee_semesters AS s
  WHERE s.id = challenge.semester_id AND s.is_active = true FOR UPDATE;
  IF NOT FOUND OR collection_row.status NOT IN ('open', 'closed') THEN
    RAISE EXCEPTION 'Fee collection is not accepting submissions';
  END IF;

  SELECT m.* INTO member_row FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
    AND lower(trim(m.full_name)) = lower(trim(p_full_name));
  IF NOT FOUND THEN RAISE EXCEPTION 'Member confirmation does not match'; END IF;

  IF p_resubmission_of_submission_id IS NOT NULL THEN
    SELECT s.* INTO previous_submission
    FROM public.member_fee_submissions AS s
    WHERE s.id = p_resubmission_of_submission_id
      AND s.member_id = member_row.id AND s.semester_id = member_row.semester_id
      AND s.status = 'rejected'
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Requested replacement does not match this member'; END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.member_fee_submissions AS latest
      WHERE latest.member_id = member_row.id AND latest.semester_id = member_row.semester_id
        AND latest.status = 'rejected'
        AND (latest.submitted_at, latest.id) > (previous_submission.submitted_at, previous_submission.id)
    ) THEN
      IF collection_row.status = 'closed'
        AND previous_submission.resubmission_requested_at IS NULL THEN
        RAISE EXCEPTION 'An admin has not requested a replacement proof';
      END IF;
    ELSE
      RAISE EXCEPTION 'Replacement must reference the latest rejected submission';
    END IF;
    IF member_row.effective_status <> 'rejected' THEN
      RAISE EXCEPTION 'Member does not have a rejected submission to replace';
    END IF;
    IF EXISTS (SELECT 1 FROM public.member_fee_submissions child
      WHERE child.resubmission_of_submission_id = previous_submission.id) THEN
      RAISE EXCEPTION 'A replacement was already submitted for this request';
    END IF;
  ELSE
    IF collection_row.status <> 'open' THEN
      RAISE EXCEPTION 'Closed collections do not accept new submissions';
    END IF;
    IF member_row.effective_status = 'confirmed' THEN
      RAISE EXCEPTION 'Fee has already been confirmed';
    ELSIF member_row.effective_status = 'pending' THEN
      RAISE EXCEPTION 'A submission is already pending';
    ELSIF member_row.effective_status = 'rejected' THEN
      RAISE EXCEPTION 'A rejected submission must be replaced through its existing request';
    END IF;
  END IF;

  -- Lock after the predecessor submission (same order as admin review).
  SELECT m.* INTO member_row FROM public.member_fee_members AS m
  WHERE m.id = challenge.member_id AND m.semester_id = challenge.semester_id
  FOR UPDATE;
  IF member_row.effective_status NOT IN ('unpaid', 'rejected') THEN
    RAISE EXCEPTION 'Member submission state changed; reload and retry';
  END IF;

  FOR proof_data IN SELECT value FROM jsonb_array_elements(p_proofs) LOOP
    position_value := position_value + 1;
    proof_key := proof_data ->> 'storage_key';
    proof_content_type := proof_data ->> 'content_type';
    proof_size := (proof_data ->> 'byte_size')::integer;
    IF proof_key IS NULL OR proof_key NOT LIKE challenge.semester_id::text || '/' || challenge.member_id::text || '/%'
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
    member_id, semester_id, reference_code, proof_storage_key,
    fee_amount_vnd_snapshot, resubmission_of_submission_id
  ) VALUES (
    member_row.id, member_row.semester_id, member_row.reference_code,
    primary_proof_key, collection_row.fee_amount_vnd, p_resubmission_of_submission_id
  ) RETURNING id INTO created_submission_id;

  position_value := 0;
  FOR proof_data IN SELECT value FROM jsonb_array_elements(p_proofs) LOOP
    position_value := position_value + 1;
    INSERT INTO public.member_fee_submission_proofs (
      submission_id, semester_id, storage_key, content_type, byte_size, position
    ) VALUES (
      created_submission_id, member_row.semester_id, proof_data ->> 'storage_key',
      proof_data ->> 'content_type', (proof_data ->> 'byte_size')::integer, position_value
    );
  END LOOP;

  UPDATE public.member_fee_members SET effective_status = 'pending'
  WHERE id = member_row.id AND effective_status IN ('unpaid', 'rejected');
  IF NOT FOUND THEN RAISE EXCEPTION 'Member submission state changed'; END IF;
  UPDATE public.member_fee_verification_challenges SET consumed_at = now()
  WHERE id = challenge.id;

  IF p_resubmission_of_submission_id IS NOT NULL THEN
    INSERT INTO public.member_fee_admin_audit_events (
      semester_id, member_id, submission_id, actor_id, actor_kind, action,
      entity_type, entity_id, before_data, after_data, reason
    ) VALUES (
      member_row.semester_id, member_row.id, created_submission_id, NULL, 'member',
      'member_proof_replaced', 'submission', created_submission_id,
      jsonb_build_object('replaces_submission_id', p_resubmission_of_submission_id),
      jsonb_build_object('proof_count', jsonb_array_length(p_proofs), 'submitted_by', 'verified_email_member'),
      previous_submission.rejection_reason
    );
  END IF;

  RETURN QUERY SELECT member_row.reference_code, member_row.id,
    member_row.semester_id, created_submission_id;
END;
$$;

DROP FUNCTION IF EXISTS public.member_fee_create_submission(uuid, text, text, text);
CREATE FUNCTION public.member_fee_create_submission(
  p_challenge_id uuid, p_verification_token_hash text,
  p_full_name text, p_proof_storage_key text
)
RETURNS TABLE (reference_code text, member_id uuid, semester_id uuid)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE created_row record;
BEGIN
  SELECT * INTO created_row FROM public.member_fee_create_submission_v2(
    p_challenge_id, p_verification_token_hash, p_full_name,
    jsonb_build_array(jsonb_build_object(
      'storage_key', p_proof_storage_key,
      'content_type', CASE WHEN lower(p_proof_storage_key) LIKE '%.png' THEN 'image/png'
        WHEN lower(p_proof_storage_key) LIKE '%.webp' THEN 'image/webp' ELSE 'image/jpeg' END,
      'byte_size', 1
    )), NULL
  );
  RETURN QUERY SELECT created_row.reference_code, created_row.member_id, created_row.semester_id;
END;
$$;

-- A fallback statement locator is never accepted as a final confirmation by
-- one reviewer. A distinct enabled manager must perform the second review.
DROP FUNCTION IF EXISTS public.member_fee_confirm_submission(uuid, uuid, text, text, timestamptz, integer, text, text, boolean, boolean);
CREATE FUNCTION public.member_fee_confirm_submission(
  p_submission_id uuid,
  p_admin_id uuid,
  p_bank_transaction_reference text,
  p_statement_locator text,
  p_statement_period_start date,
  p_statement_period_end date,
  p_transaction_occurred_at timestamptz,
  p_received_amount_vnd integer,
  p_transfer_description text,
  p_counterparty_information text,
  p_admin_note text,
  p_comparison_confirmed boolean,
  p_fallback_attested boolean
)
RETURNS TABLE (submission_id uuid, member_id uuid, transaction_id uuid, status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE collection_row public.member_fee_semesters;
DECLARE member_row public.member_fee_members;
DECLARE reference_value text := nullif(trim(coalesce(p_bank_transaction_reference, '')), '');
DECLARE locator_value text := nullif(trim(coalesce(p_statement_locator, '')), '');
DECLARE account_value text;
DECLARE transaction_id_value uuid;
DECLARE result_status text;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF p_comparison_confirmed IS DISTINCT FROM true
    OR p_transaction_occurred_at IS NULL OR p_transaction_occurred_at > now() + interval '1 day'
    OR p_received_amount_vnd IS NULL OR p_received_amount_vnd <= 0 OR p_received_amount_vnd > 1000000000
    OR length(trim(coalesce(p_transfer_description, ''))) = 0 OR length(trim(p_transfer_description)) > 2000
    OR length(trim(coalesce(p_counterparty_information, ''))) > 500
    OR length(trim(coalesce(p_admin_note, ''))) > 2000
    OR length(coalesce(reference_value, '')) > 200 OR length(coalesce(locator_value, '')) > 300 THEN
    RAISE EXCEPTION 'Invalid bank verification details';
  END IF;
  IF reference_value IS NULL AND (
    locator_value IS NULL OR p_fallback_attested IS DISTINCT FROM true
    OR p_statement_period_start IS NULL OR p_statement_period_end IS NULL
    OR p_statement_period_end < p_statement_period_start
  ) THEN
    RAISE EXCEPTION 'Fallback requires an attested statement locator and valid statement period';
  END IF;

  SELECT s.* INTO submission_row FROM public.member_fee_submissions AS s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  IF EXISTS (SELECT 1 FROM public.member_fee_bank_transactions t WHERE t.submission_id = p_submission_id) THEN
    RAISE EXCEPTION 'A transaction is already awaiting review for this submission';
  END IF;
  IF reference_value IS NOT NULL AND lower(reference_value) = lower(submission_row.reference_code) THEN
    RAISE EXCEPTION 'The member payment reference is not a bank transaction ID';
  END IF;

  SELECT s.* INTO collection_row FROM public.member_fee_semesters s
  WHERE s.id = submission_row.semester_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Collection not found'; END IF;
  account_value := regexp_replace(trim(collection_row.bank_account_number), '[[:space:]]', '', 'g');
  IF length(account_value) = 0 OR length(trim(collection_row.bank_name)) = 0 THEN
    RAISE EXCEPTION 'Receiving bank account identity is incomplete';
  END IF;
  PERFORM 1 FROM public.member_fee_members m
  WHERE m.id = submission_row.member_id AND m.effective_status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member is no longer awaiting payment review'; END IF;

  INSERT INTO public.member_fee_bank_transactions (
    semester_id, member_id, submission_id, bank_transaction_reference,
    statement_locator, dedupe_key, transaction_occurred_at, received_amount_vnd,
    transfer_description, admin_note, comparison_confirmed, fallback_attested,
    verified_by, verified_at, receiving_bank_name, receiving_account_identity,
    statement_period_start, statement_period_end, counterparty_information,
    verification_state
  ) VALUES (
    submission_row.semester_id, submission_row.member_id, submission_row.id,
    reference_value, locator_value,
    CASE WHEN reference_value IS NOT NULL THEN
      'bank-id:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' || lower(reference_value)
    ELSE 'statement-row:' || lower(trim(collection_row.bank_name)) || ':' || lower(account_value) || ':' ||
      p_statement_period_start::text || ':' || p_statement_period_end::text || ':' || lower(locator_value) END,
    p_transaction_occurred_at, p_received_amount_vnd, trim(p_transfer_description),
    nullif(trim(coalesce(p_admin_note, '')), ''), true, coalesce(p_fallback_attested, false),
    p_admin_id, now(), trim(collection_row.bank_name), account_value,
    CASE WHEN reference_value IS NULL THEN p_statement_period_start END,
    CASE WHEN reference_value IS NULL THEN p_statement_period_end END,
    nullif(trim(coalesce(p_counterparty_information, '')), ''),
    CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END
  ) RETURNING id INTO transaction_id_value;

  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_associated', 'bank_transaction', transaction_id_value, '{}'::jsonb,
    jsonb_build_object('stable_bank_id', reference_value IS NOT NULL,
      'statement_locator_present', locator_value IS NOT NULL,
      'received_amount_vnd', p_received_amount_vnd,
      'transaction_occurred_at', p_transaction_occurred_at),
    CASE WHEN reference_value IS NULL THEN 'Fallback transaction requires separate-manager review' END
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_verified', 'bank_transaction', transaction_id_value, '{}'::jsonb,
    jsonb_build_object('comparison_confirmed', true,
      'verification_state', CASE WHEN reference_value IS NULL THEN 'awaiting_secondary_review' ELSE 'verified' END)
  );

  IF reference_value IS NULL THEN
    RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_id_value,
      'awaiting_secondary_review'::text;
    RETURN;
  END IF;

  UPDATE public.member_fee_submissions SET status = 'confirmed', confirmed_at = now(),
    confirmed_by = p_admin_id, received_amount_vnd = p_received_amount_vnd,
    rejection_reason = NULL, rejected_at = NULL, rejected_by = NULL
  WHERE id = submission_row.id AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission changed during confirmation'; END IF;
  UPDATE public.member_fee_members SET effective_status = 'confirmed'
  WHERE id = submission_row.member_id AND effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during confirmation'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_confirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_id_value,
      'received_amount_vnd', p_received_amount_vnd)
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, transaction_id_value, 'confirmed'::text;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_finalize_fallback_confirmation(
  p_submission_id uuid, p_admin_id uuid, p_comparison_confirmed boolean
)
RETURNS TABLE (submission_id uuid, transaction_id uuid, status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE transaction_row public.member_fee_bank_transactions;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF p_comparison_confirmed IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'A second manager must attest to the banking-app comparison';
  END IF;
  SELECT s.* INTO submission_row FROM public.member_fee_submissions s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  SELECT t.* INTO transaction_row FROM public.member_fee_bank_transactions t
  WHERE t.submission_id = submission_row.id FOR UPDATE;
  IF NOT FOUND OR transaction_row.bank_transaction_reference IS NOT NULL
    OR transaction_row.verification_state <> 'awaiting_secondary_review'
    OR transaction_row.verified_by = p_admin_id OR transaction_row.second_reviewed_by IS NOT NULL THEN
    RAISE EXCEPTION 'Fallback transaction is not eligible for a second review';
  END IF;
  UPDATE public.member_fee_bank_transactions SET
    verification_state = 'verified', second_reviewed_by = p_admin_id, second_reviewed_at = now()
  WHERE id = transaction_row.id;
  UPDATE public.member_fee_submissions SET status = 'confirmed', confirmed_at = now(),
    confirmed_by = p_admin_id, received_amount_vnd = transaction_row.received_amount_vnd
  WHERE id = submission_row.id AND status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission changed during confirmation'; END IF;
  UPDATE public.member_fee_members SET effective_status = 'confirmed'
  WHERE id = submission_row.member_id AND effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during confirmation'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'bank_transaction_verified', 'bank_transaction', transaction_row.id,
    jsonb_build_object('verification_state', 'awaiting_secondary_review'),
    jsonb_build_object('verification_state', 'verified', 'second_reviewed_by', p_admin_id),
    'Distinct manager independently reviewed the fallback locator, proof, and bank transaction'
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_confirmed', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'confirmed', 'bank_transaction_id', transaction_row.id,
      'received_amount_vnd', transaction_row.received_amount_vnd)
  );
  RETURN QUERY SELECT submission_row.id, transaction_row.id, 'confirmed'::text;
END;
$$;

-- Every transition into confirmed requires a verified, associated transaction;
-- no wall-clock grace period and no privileged direct-update bypass.
CREATE OR REPLACE FUNCTION public.member_fee_enforce_confirmed_transaction()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.status = 'confirmed' AND NOT EXISTS (
    SELECT 1 FROM public.member_fee_bank_transactions t
    WHERE t.submission_id = NEW.id AND t.verification_state = 'verified'
      AND t.comparison_confirmed = true
      AND (t.bank_transaction_reference IS NOT NULL OR
        (t.statement_locator IS NOT NULL AND t.statement_period_start IS NOT NULL
          AND t.statement_period_end IS NOT NULL AND t.fallback_attested = true
          AND t.second_reviewed_by IS NOT NULL AND t.second_reviewed_at IS NOT NULL))
  ) THEN
    RAISE EXCEPTION 'A confirmed submission requires a verified bank transaction';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS member_fee_enforce_confirmed_transaction ON public.member_fee_submissions;
CREATE CONSTRAINT TRIGGER member_fee_enforce_confirmed_transaction
AFTER INSERT OR UPDATE OF status, confirmed_at ON public.member_fee_submissions
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION public.member_fee_enforce_confirmed_transaction();

-- Rejection explicitly requests a replacement. Requests are tied to this
-- rejected submission and require an enabled manager at the database boundary.
CREATE OR REPLACE FUNCTION public.member_fee_reject_submission(
  p_submission_id uuid, p_reason text, p_admin_id uuid
)
RETURNS TABLE (submission_id uuid, member_id uuid, status text, rejection_reason text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE submission_row public.member_fee_submissions;
DECLARE reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_admin_id);
  IF reason_value IS NULL OR length(reason_value) > 2000 THEN RAISE EXCEPTION 'Invalid rejection request'; END IF;
  SELECT s.* INTO submission_row FROM public.member_fee_submissions s
  WHERE s.id = p_submission_id AND s.status = 'pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Submission is no longer pending'; END IF;
  IF EXISTS (SELECT 1 FROM public.member_fee_bank_transactions t
    WHERE t.submission_id = submission_row.id AND t.verification_state = 'awaiting_secondary_review') THEN
    RAISE EXCEPTION 'Resolve the pending second-manager transaction review first';
  END IF;
  UPDATE public.member_fee_submissions SET status = 'rejected', rejected_at = now(),
    rejected_by = p_admin_id, rejection_reason = reason_value,
    resubmission_requested_at = now(), resubmission_requested_by = p_admin_id,
    notification_state = 'failed', notification_error = NULL
  WHERE id = submission_row.id;
  UPDATE public.member_fee_members SET effective_status = 'rejected'
  WHERE id = submission_row.member_id AND effective_status = 'pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'Member state changed during rejection'; END IF;
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'payment_rejected', 'submission', submission_row.id,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', 'rejected', 'reason', reason_value), reason_value
  );
  PERFORM public.member_fee_write_audit_event(
    submission_row.semester_id, submission_row.member_id, submission_row.id, p_admin_id,
    'resubmission_authorized', 'submission', submission_row.id,
    '{}'::jsonb, jsonb_build_object('member_id', submission_row.member_id,
      'resubmission_requested_at', now()), reason_value
  );
  RETURN QUERY SELECT submission_row.id, submission_row.member_id, 'rejected'::text, reason_value;
END;
$$;

-- Reminder claim never expires automatically: ambiguous delivery is quarantined
-- until an authorized manager checks provider evidence and resolves the attempt.
ALTER TABLE public.member_fee_reminder_attempts
  DROP CONSTRAINT IF EXISTS member_fee_reminder_attempts_status_check,
  ADD CONSTRAINT member_fee_reminder_attempts_status_check
    CHECK (status IN ('sending', 'sent', 'failed', 'unknown'));

CREATE OR REPLACE FUNCTION public.member_fee_claim_reminder(
  p_semester_id uuid, p_member_id uuid, p_category text, p_actor_id uuid
)
RETURNS TABLE (
  attempt_id uuid, member_id uuid, recipient_email text, full_name text,
  reference_code text, collection_name text, deadline_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE member_row public.member_fee_members;
DECLARE collection_row public.member_fee_semesters;
DECLARE recipient text;
DECLARE created_attempt uuid;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_actor_id);
  IF p_category NOT IN ('unpaid', 'pending', 'rejected') THEN RAISE EXCEPTION 'Invalid reminder request'; END IF;
  SELECT m.* INTO member_row FROM public.member_fee_members m
  WHERE m.id = p_member_id AND m.semester_id = p_semester_id FOR UPDATE;
  IF NOT FOUND OR member_row.effective_status = 'confirmed'
    OR member_row.effective_status <> p_category THEN RETURN; END IF;
  SELECT * INTO collection_row FROM public.member_fee_semesters WHERE id = p_semester_id;
  IF NOT FOUND THEN RETURN; END IF;
  recipient := coalesce(member_row.last_verified_email_normalized,
    member_row.oldbies_email_normalized, member_row.newbies_email_normalized);
  IF recipient IS NULL THEN RETURN; END IF;
  IF EXISTS (
    SELECT 1 FROM public.member_fee_reminder_attempts a
    WHERE a.semester_id = p_semester_id AND a.member_id = p_member_id AND a.category = p_category
      AND (a.status IN ('sending', 'unknown')
        OR (a.status = 'sent' AND a.sent_at > now() - interval '72 hours'))
  ) THEN RETURN; END IF;
  INSERT INTO public.member_fee_reminder_attempts (
    semester_id, member_id, category, recipient_email, requested_by, status
  ) VALUES (p_semester_id, p_member_id, p_category, recipient, p_actor_id, 'sending')
  RETURNING id INTO created_attempt;
  PERFORM public.member_fee_write_audit_event(
    p_semester_id, p_member_id, NULL, p_actor_id, 'reminder_attempt_started',
    'reminder_attempt', created_attempt, '{}'::jsonb,
    jsonb_build_object('category', p_category, 'recipient_email', recipient)
  );
  RETURN QUERY SELECT created_attempt, member_row.id, recipient, member_row.full_name,
    member_row.reference_code, collection_row.name, collection_row.deadline_at;
END;
$$;

DROP FUNCTION IF EXISTS public.member_fee_finish_reminder(uuid, boolean, text);
CREATE FUNCTION public.member_fee_finish_reminder(
  p_attempt_id uuid, p_actor_id uuid, p_outcome text, p_error text
)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE attempt_row public.member_fee_reminder_attempts;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_actor_id);
  IF p_outcome NOT IN ('sent', 'failed', 'unknown') THEN RAISE EXCEPTION 'Invalid reminder outcome'; END IF;
  SELECT * INTO attempt_row FROM public.member_fee_reminder_attempts
  WHERE id = p_attempt_id AND status = 'sending' FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE public.member_fee_reminder_attempts SET
    status = p_outcome,
    sent_at = CASE WHEN p_outcome = 'sent' THEN now() ELSE NULL END,
    error = CASE WHEN p_outcome = 'sent' THEN NULL
      ELSE left(coalesce(p_error, 'Delivery outcome requires reconciliation'), 500) END
  WHERE id = attempt_row.id;
  PERFORM public.member_fee_write_audit_event(
    attempt_row.semester_id, attempt_row.member_id, NULL, p_actor_id,
    CASE p_outcome WHEN 'sent' THEN 'reminder_sent'
      WHEN 'failed' THEN 'reminder_failed' ELSE 'reminder_delivery_unknown' END,
    'reminder_attempt', attempt_row.id,
    jsonb_build_object('status', 'sending'),
    jsonb_build_object('status', p_outcome, 'recipient_email', attempt_row.recipient_email),
    CASE WHEN p_outcome = 'sent' THEN NULL ELSE left(coalesce(p_error, ''), 500) END
  );
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.member_fee_resolve_reminder_attempt(
  p_attempt_id uuid, p_actor_id uuid, p_outcome text, p_reason text
)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE attempt_row public.member_fee_reminder_attempts;
BEGIN
  PERFORM public.member_fee_lock_enabled_manager(p_actor_id);
  IF p_outcome NOT IN ('sent', 'failed') OR length(trim(coalesce(p_reason, ''))) = 0
    OR length(trim(p_reason)) > 1000 THEN RAISE EXCEPTION 'A reconciliation outcome and reason are required'; END IF;
  SELECT * INTO attempt_row FROM public.member_fee_reminder_attempts
  WHERE id = p_attempt_id AND status IN ('sending', 'unknown') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reminder attempt is no longer unresolved'; END IF;
  UPDATE public.member_fee_reminder_attempts SET status = p_outcome,
    sent_at = CASE WHEN p_outcome = 'sent' THEN now() ELSE NULL END,
    error = CASE WHEN p_outcome = 'sent' THEN NULL ELSE left(trim(p_reason), 500) END
  WHERE id = attempt_row.id;
  PERFORM public.member_fee_write_audit_event(
    attempt_row.semester_id, attempt_row.member_id, NULL, p_actor_id,
    'reminder_attempt_reconciled', 'reminder_attempt', attempt_row.id,
    jsonb_build_object('status', attempt_row.status),
    jsonb_build_object('status', p_outcome), trim(p_reason)
  );
  RETURN true;
END;
$$;

-- The app uses the manager-gated API for these service-role functions. Keep
-- direct browser execution revoked and remove obsolete RPC overloads.
REVOKE ALL ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_submission_v2(uuid, text, text, jsonb, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_confirm_submission(uuid, uuid, text, text, date, date, timestamptz, integer, text, text, text, boolean, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_finalize_fallback_confirmation(uuid, uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_claim_reminder(uuid, uuid, text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_finish_reminder(uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.member_fee_resolve_reminder_attempt(uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.member_fee_verify_challenge(uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_submission_v2(uuid, text, text, jsonb, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_create_submission(uuid, text, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_confirm_submission(uuid, uuid, text, text, date, date, timestamptz, integer, text, text, text, boolean, boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_finalize_fallback_confirmation(uuid, uuid, boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_reject_submission(uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_claim_reminder(uuid, uuid, text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_finish_reminder(uuid, uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.member_fee_resolve_reminder_attempt(uuid, uuid, text, text) TO service_role;
