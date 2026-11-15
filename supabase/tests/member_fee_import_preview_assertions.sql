\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE config_revision_value bigint;
DECLARE roster_revision_value bigint;
DECLARE imported integer;
DECLARE failed boolean;
DECLARE expiry timestamptz;
DECLARE payload jsonb;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = 'member_fee_import_previews')
    OR has_table_privilege('anon', 'public.member_fee_import_previews', 'SELECT')
    OR has_table_privilege('authenticated', 'public.member_fee_import_previews', 'SELECT')
    OR has_table_privilege('service_role', 'public.member_fee_import_previews', 'SELECT') THEN
    RAISE EXCEPTION 'import preview records are not private';
  END IF;
  IF NOT has_function_privilege('service_role',
      'public.member_fee_create_import_preview_v1(text,uuid,uuid,bigint,bigint,text,jsonb)', 'EXECUTE')
    OR NOT has_function_privilege('service_role',
      'public.member_fee_commit_import_preview_v1(text,uuid)', 'EXECUTE')
    OR has_function_privilege('anon',
      'public.member_fee_create_import_preview_v1(text,uuid,uuid,bigint,bigint,text,jsonb)', 'EXECUTE')
    OR has_function_privilege('authenticated',
      'public.member_fee_commit_import_preview_v1(text,uuid)', 'EXECUTE')
    OR has_function_privilege('service_role',
      'public.member_fee_import_members_v2(jsonb,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'import RPC privileges do not require the bound preview token';
  END IF;

  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('a', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('0', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Preview One","oldbies_email":"preview-one@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-AAAAAAAAAA"}]'::jsonb
  );
  expiry := public.member_fee_create_import_preview_v1(
    repeat('b', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('1', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Preview One","oldbies_email":"preview-one@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-BBBBBBBBBB"}]'::jsonb
  );
  IF expiry <= now() OR NOT EXISTS (
    SELECT 1 FROM public.member_fee_import_previews
    WHERE token_hash = repeat('a', 64) AND invalidated_at IS NOT NULL AND preview_rows IS NULL
  ) THEN
    RAISE EXCEPTION 'new preview did not supersede and erase previous preview payload';
  END IF;
  SELECT preview_rows INTO payload FROM public.member_fee_import_previews WHERE token_hash = repeat('b', 64);
  IF payload -> 0 ->> 'reference_code' <> 'STG-BBBBBBBBBB' THEN
    RAISE EXCEPTION 'server preview payload did not preserve the exact displayed payment reference';
  END IF;
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('b', 64), '22222222-2222-4222-8222-222222222222'
    );
  EXCEPTION WHEN insufficient_privilege THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'a different manager used another actor-bound preview token'; END IF;
  imported := public.member_fee_commit_import_preview_v1(
    repeat('b', 64), '22222222-2222-4222-8222-222222222221'
  );
  IF imported <> 1 OR NOT EXISTS (
    SELECT 1 FROM public.member_fee_members
    WHERE semester_id = '11111111-1111-4111-8111-111111111114'
      AND full_name = 'Preview One'
      AND oldbies_email_normalized = 'preview-one@invalid.test'
      AND reference_code = payload -> 0 ->> 'reference_code'
  ) THEN
    RAISE EXCEPTION 'database commit did not exactly match the displayed preview';
  END IF;
  IF public.member_fee_commit_import_preview_v1(
    repeat('b', 64), '22222222-2222-4222-8222-222222222221'
  ) <> 1 OR (SELECT count(*) FROM public.member_fee_members
    WHERE semester_id = '11111111-1111-4111-8111-111111111114') <> 1 THEN
    RAISE EXCEPTION 'retrying committed preview duplicated records instead of returning idempotently';
  END IF;
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('a', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'superseded preview token remained usable'; END IF;

  -- A duplicate existing member is never overwritten and a failed import
  -- cannot consume the preview or leave any partial rows.
  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('2', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('2', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Duplicate","oldbies_email":"preview-one@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-DDDDDDDDDD"}]'::jsonb
  );
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('2', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN OTHERS THEN failed := true; END;
  IF NOT failed OR (SELECT count(*) FROM public.member_fee_members
    WHERE semester_id = '11111111-1111-4111-8111-111111111114') <> 1
    OR (SELECT committed_at FROM public.member_fee_import_previews WHERE token_hash = repeat('2', 64)) IS NOT NULL THEN
    RAISE EXCEPTION 'duplicate import was not rejected without partial commit';
  END IF;

  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('7', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('7', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Expired","oldbies_email":"expired@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-7777777777"}]'::jsonb
  );
  UPDATE public.member_fee_import_previews SET
    created_at = now() - interval '20 minutes', expires_at = now() - interval '5 minutes'
    WHERE token_hash = repeat('7', 64);
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('7', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'expired preview token remained usable'; END IF;

  -- Collection configuration changes invalidate preview tokens.
  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('3', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('3', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Config Stale","oldbies_email":"config-stale@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-EEEEEEEEEE"}]'::jsonb
  );
  UPDATE public.member_fee_semesters SET name = name || ' changed'
    WHERE id = '11111111-1111-4111-8111-111111111114';
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('3', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN SQLSTATE '40001' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'collection config change did not stale preview'; END IF;

  -- Any roster identity/profile correction also stales the next outstanding preview.
  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('4', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('4', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Roster Stale","oldbies_email":"roster-stale@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-FFFFFFFFFF"}]'::jsonb
  );
  INSERT INTO public.member_fee_members (semester_id, full_name, oldbies_email, reference_code)
  VALUES ('11111111-1111-4111-8111-111111111114', 'Roster change', 'roster-change@invalid.test', 'STG-ROSTER001');
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('4', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN SQLSTATE '40001' THEN failed := true; END;
  IF NOT failed THEN RAISE EXCEPTION 'roster revision change did not stale preview'; END IF;

  -- A late unique-reference violation after the first insert proves that the
  -- member batch, audit event and token consumption share one transaction.
  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('5', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('5', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Rollback First","oldbies_email":"rollback-first@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-ROLLBACK01"},{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Rollback Second","oldbies_email":"rollback-second@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-ROLLBACK01"}]'::jsonb
  );
  failed := false;
  BEGIN
    PERFORM public.member_fee_commit_import_preview_v1(
      repeat('5', 64), '22222222-2222-4222-8222-222222222221'
    );
  EXCEPTION WHEN unique_violation THEN failed := true; END;
  IF NOT failed OR EXISTS (SELECT 1 FROM public.member_fee_members
    WHERE semester_id = '11111111-1111-4111-8111-111111111114'
      AND oldbies_email_normalized IN ('rollback-first@invalid.test', 'rollback-second@invalid.test'))
    OR (SELECT committed_at FROM public.member_fee_import_previews WHERE token_hash = repeat('5', 64)) IS NOT NULL THEN
    RAISE EXCEPTION 'late database failure did not roll back imported rows and token state';
  END IF;

  -- The shell test overlaps two commits against this same manager-bound token.
  SELECT config_revision, roster_revision INTO config_revision_value, roster_revision_value
    FROM public.member_fee_semesters WHERE id = '11111111-1111-4111-8111-111111111114';
  PERFORM public.member_fee_create_import_preview_v1(
    repeat('6', 64), '11111111-1111-4111-8111-111111111114',
    '22222222-2222-4222-8222-222222222221', config_revision_value, roster_revision_value,
    repeat('6', 64), '[{"semester_id":"11111111-1111-4111-8111-111111111114","full_name":"Concurrent Import","oldbies_email":"concurrent-import@invalid.test","newbies_email":"","dob":"","role":"","department":"","school":"","major":"","phone_number":"","facebook_link":"","internal_note":"","reference_code":"STG-CONCURRENT1"}]'::jsonb
  );
END $$;
COMMIT;
SELECT 'CSV preview/commit database assertions passed' AS result;
