-- Keep Oldbies and Newbies addresses unique across both email columns within a semester.
-- The column-level unique constraints do not prevent a cross-column collision.
CREATE OR REPLACE FUNCTION public.member_fee_set_normalized_emails()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.oldbies_email_normalized := NULLIF(public.member_fee_normalize_email(NEW.oldbies_email), '');
  NEW.newbies_email_normalized := NULLIF(public.member_fee_normalize_email(NEW.newbies_email), '');

  IF NEW.oldbies_email_normalized IS NOT NULL
    AND NEW.oldbies_email_normalized !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Invalid Oldbies email';
  END IF;
  IF NEW.newbies_email_normalized IS NOT NULL
    AND NEW.newbies_email_normalized !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Invalid Newbies email';
  END IF;
  IF NEW.oldbies_email_normalized IS NULL AND NEW.newbies_email_normalized IS NULL THEN
    RAISE EXCEPTION 'At least one email is required';
  END IF;
  IF NEW.oldbies_email_normalized IS NOT NULL
    AND NEW.oldbies_email_normalized = NEW.newbies_email_normalized THEN
    NEW.newbies_email_normalized := NULL;
    NEW.newbies_email := NULL;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.member_fee_members AS existing
    WHERE existing.semester_id = NEW.semester_id
      AND existing.id IS DISTINCT FROM NEW.id
      AND (
        existing.oldbies_email_normalized IN (
          NEW.oldbies_email_normalized,
          NEW.newbies_email_normalized
        )
        OR existing.newbies_email_normalized IN (
          NEW.oldbies_email_normalized,
          NEW.newbies_email_normalized
        )
      )
  ) THEN
    RAISE EXCEPTION 'Email already belongs to another member in this semester';
  END IF;

  RETURN NEW;
END;
$$;
