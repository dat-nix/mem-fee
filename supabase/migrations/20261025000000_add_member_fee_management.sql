-- Member fee management owns its manager authorization table. It does not
-- depend on NCT Hub's platform roles or other application tables.
CREATE TABLE IF NOT EXISTS public.member_fee_managers (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  enabled boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.member_fee_managers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.member_fee_managers FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.member_fee_managers TO service_role;

CREATE TABLE IF NOT EXISTS public.member_fee_semesters (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  fee_amount_vnd integer NOT NULL DEFAULT 120000 CHECK (fee_amount_vnd > 0),
  bank_name text NOT NULL,
  bank_account_number text NOT NULL,
  account_holder text NOT NULL,
  qr_image_path text,
  start_date date NOT NULL,
  is_active boolean NOT NULL DEFAULT false,
  reference_prefix text NOT NULL DEFAULT 'NCT' CHECK (reference_prefix ~ '^[A-Z0-9-]{2,12}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS one_active_member_fee_semester
  ON public.member_fee_semesters (is_active) WHERE is_active = true;

CREATE TABLE IF NOT EXISTS public.member_fee_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE CASCADE,
  full_name text NOT NULL,
  oldbies_email text,
  newbies_email text,
  oldbies_email_normalized text,
  newbies_email_normalized text,
  dob date,
  role text,
  department text,
  school text,
  major text,
  phone_number text,
  facebook_link text,
  internal_note text,
  reference_code text NOT NULL,
  effective_status text NOT NULL DEFAULT 'unpaid' CHECK (effective_status IN ('unpaid', 'pending', 'confirmed', 'rejected')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (semester_id, reference_code),
  UNIQUE (semester_id, oldbies_email_normalized),
  UNIQUE (semester_id, newbies_email_normalized)
);

CREATE INDEX IF NOT EXISTS member_fee_members_lookup_oldbies
  ON public.member_fee_members (semester_id, oldbies_email_normalized);
CREATE INDEX IF NOT EXISTS member_fee_members_lookup_newbies
  ON public.member_fee_members (semester_id, newbies_email_normalized);

CREATE TABLE IF NOT EXISTS public.member_fee_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id uuid NOT NULL REFERENCES public.member_fee_members(id) ON DELETE CASCADE,
  semester_id uuid NOT NULL REFERENCES public.member_fee_semesters(id) ON DELETE CASCADE,
  reference_code text NOT NULL,
  proof_storage_key text NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'rejected')),
  submitted_at timestamptz NOT NULL DEFAULT now(),
  confirmed_at timestamptz,
  confirmed_by uuid REFERENCES auth.users(id),
  rejection_reason text,
  rejected_at timestamptz,
  notification_state text NOT NULL DEFAULT 'not_sent' CHECK (notification_state IN ('not_sent', 'sent', 'failed')),
  UNIQUE (member_id, proof_storage_key)
);

CREATE INDEX IF NOT EXISTS member_fee_submissions_status
  ON public.member_fee_submissions (semester_id, status, submitted_at DESC);

CREATE OR REPLACE FUNCTION public.member_fee_normalize_email(value text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT lower(trim(value)); $$;

CREATE OR REPLACE FUNCTION public.member_fee_set_normalized_emails()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.oldbies_email_normalized := NULLIF(public.member_fee_normalize_email(NEW.oldbies_email), '');
  NEW.newbies_email_normalized := NULLIF(public.member_fee_normalize_email(NEW.newbies_email), '');
  IF NEW.oldbies_email_normalized IS NOT NULL AND NEW.oldbies_email_normalized !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Invalid Oldbies email';
  END IF;
  IF NEW.newbies_email_normalized IS NOT NULL AND NEW.newbies_email_normalized !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Invalid Newbies email';
  END IF;
  IF NEW.oldbies_email_normalized IS NULL AND NEW.newbies_email_normalized IS NULL THEN
    RAISE EXCEPTION 'At least one email is required';
  END IF;
  IF NEW.oldbies_email_normalized IS NOT NULL AND NEW.oldbies_email_normalized = NEW.newbies_email_normalized THEN
    NEW.newbies_email_normalized := NULL;
    NEW.newbies_email := NULL;
  END IF;
  RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS member_fee_normalize_emails ON public.member_fee_members;
CREATE TRIGGER member_fee_normalize_emails BEFORE INSERT OR UPDATE ON public.member_fee_members
FOR EACH ROW EXECUTE FUNCTION public.member_fee_set_normalized_emails();

CREATE OR REPLACE FUNCTION public.member_fee_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;
DROP TRIGGER IF EXISTS member_fee_semesters_updated_at ON public.member_fee_semesters;
CREATE TRIGGER member_fee_semesters_updated_at BEFORE UPDATE ON public.member_fee_semesters
FOR EACH ROW EXECUTE FUNCTION public.member_fee_updated_at();
DROP TRIGGER IF EXISTS member_fee_members_updated_at ON public.member_fee_members;
CREATE TRIGGER member_fee_members_updated_at BEFORE UPDATE ON public.member_fee_members
FOR EACH ROW EXECUTE FUNCTION public.member_fee_updated_at();

ALTER TABLE public.member_fee_semesters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_fee_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_fee_submissions ENABLE ROW LEVEL SECURITY;
-- No client-facing policies: public operations and admin operations use validated server routes.

INSERT INTO storage.buckets (id, name, public)
VALUES ('member-fee-proofs', 'member-fee-proofs', false)
ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.is_member_fee_manager()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.member_fee_managers
    WHERE user_id = auth.uid() AND enabled = true
  );
$$;

CREATE POLICY "Member fee managers can view proofs" ON storage.objects
  FOR SELECT TO authenticated USING (bucket_id = 'member-fee-proofs' AND public.is_member_fee_manager());

-- JSONB makes roster imports one database transaction: any constraint failure
-- rolls the entire import back instead of leaving a partially imported roster.
CREATE OR REPLACE FUNCTION public.member_fee_import_members(rows jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE row_data jsonb; imported integer := 0;
BEGIN
  FOR row_data IN SELECT value FROM jsonb_array_elements(rows)
  LOOP
    INSERT INTO public.member_fee_members (
      semester_id, full_name, oldbies_email, newbies_email, dob, role,
      department, school, major, phone_number, facebook_link, internal_note,
      reference_code
    ) VALUES (
      (row_data->>'semester_id')::uuid, row_data->>'full_name', NULLIF(row_data->>'oldbies_email', ''),
      NULLIF(row_data->>'newbies_email', ''), NULLIF(row_data->>'dob', '')::date,
      NULLIF(row_data->>'role', ''), NULLIF(row_data->>'department', ''), NULLIF(row_data->>'school', ''),
      NULLIF(row_data->>'major', ''), NULLIF(row_data->>'phone_number', ''), NULLIF(row_data->>'facebook_link', ''),
      NULLIF(row_data->>'internal_note', ''), row_data->>'reference_code'
    );
    imported := imported + 1;
  END LOOP;
  RETURN imported;
END; $$;
REVOKE ALL ON FUNCTION public.member_fee_import_members(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.member_fee_import_members(jsonb) TO service_role;
