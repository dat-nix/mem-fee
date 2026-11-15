\set ON_ERROR_STOP on
BEGIN;
-- Dedicated local-only synthetic fixtures. The runner pins the local Supabase container.

UPDATE public.member_fee_semesters SET is_active = false WHERE id =
  '11111111-1111-4111-8111-111111111111';
ALTER TABLE public.member_fee_admin_audit_events DISABLE TRIGGER member_fee_prevent_audit_mutation;
DELETE FROM public.member_fee_admin_audit_events WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_admin_audit_events WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_admin_audit_events WHERE semester_id =
  '11111111-1111-4111-8111-111111111114';
ALTER TABLE public.member_fee_admin_audit_events ENABLE TRIGGER member_fee_prevent_audit_mutation;
DELETE FROM public.member_fee_reminder_attempts WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_reminder_attempts WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_bank_transactions WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_bank_transactions WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_verification_challenges WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_verification_challenges WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_submission_proofs WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_submission_proofs WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_submissions WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_submissions WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_members WHERE semester_id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_members WHERE semester_id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_semesters WHERE id =
  '11111111-1111-4111-8111-111111111112';
DELETE FROM public.member_fee_semesters WHERE id =
  '11111111-1111-4111-8111-111111111113';
DELETE FROM public.member_fee_semesters WHERE id =
  '11111111-1111-4111-8111-111111111114';
DELETE FROM public.member_fee_managers WHERE user_id IN (
  '22222222-2222-4222-8222-222222222221',
  '22222222-2222-4222-8222-222222222222',
  '22222222-2222-4222-8222-222222222223'
);
DELETE FROM auth.users WHERE id IN (
  '22222222-2222-4222-8222-222222222221',
  '22222222-2222-4222-8222-222222222222',
  '22222222-2222-4222-8222-222222222223'
);

INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data)
SELECT fixture.id, (SELECT id FROM auth.instances LIMIT 1), 'authenticated', 'authenticated',
  fixture.email, '', now(), now(), now(), '{"provider":"email","providers":["email"]}', '{}'
FROM (VALUES
  ('22222222-2222-4222-8222-222222222221'::uuid, 'p1-manager-a@invalid.test'),
  ('22222222-2222-4222-8222-222222222222'::uuid, 'p1-manager-b@invalid.test'),
  ('22222222-2222-4222-8222-222222222223'::uuid, 'p1-outsider@invalid.test')
) AS fixture(id, email);
INSERT INTO public.member_fee_managers(user_id, enabled) VALUES
  ('22222222-2222-4222-8222-222222222221', true),
  ('22222222-2222-4222-8222-222222222222', true);

INSERT INTO public.member_fee_semesters (
  id, name, fee_amount_vnd, bank_name, bank_account_number, account_holder,
  start_date, is_active, reference_prefix, status, deadline_at
) VALUES (
  '11111111-1111-4111-8111-111111111112', 'P1 synthetic closed collection',
  120000, 'Test Bank', '0001234567', 'TEST ONLY', current_date - 30,
  true, 'TEST', 'closed', now() - interval '1 day'
);
INSERT INTO public.member_fee_semesters (
  id, name, fee_amount_vnd, bank_name, bank_account_number, account_holder,
  start_date, is_active, reference_prefix, status, deadline_at
) VALUES (
  '11111111-1111-4111-8111-111111111114', 'P1 synthetic draft import collection',
  120000, 'Test Bank', '0000000000', 'TEST ONLY', current_date,
  false, 'STG', 'draft', current_date + interval '30 days'
);
INSERT INTO public.member_fee_semesters (
  id, name, fee_amount_vnd, bank_name, bank_account_number, account_holder,
  start_date, is_active, reference_prefix, status, deadline_at
) VALUES (
  '11111111-1111-4111-8111-111111111113', 'P1 synthetic second account',
  120000, 'Test Bank', '9999876543', 'TEST ONLY', current_date - 30,
  false, 'TEST2', 'closed', now() - interval '1 day'
);

INSERT INTO public.member_fee_members (id, semester_id, full_name, oldbies_email, reference_code, effective_status)
SELECT ('33333333-3333-4333-8333-' || lpad(n::text, 12, '0'))::uuid,
  '11111111-1111-4111-8111-111111111112', 'P1 Test Member ' || n,
  'p1-member-' || n || '@invalid.test', 'TEST-' || n,
  CASE WHEN n = 11 THEN 'rejected' WHEN n = 12 THEN 'rejected'
    WHEN n = 13 OR n = 22 THEN 'unpaid' WHEN n <= 21 OR n = 23 THEN 'pending' ELSE 'unpaid' END
FROM generate_series(11, 23) AS n;
INSERT INTO public.member_fee_members (
  id, semester_id, full_name, oldbies_email, reference_code, effective_status
) VALUES (
  '33333333-3333-4333-8333-000000000024',
  '11111111-1111-4111-8111-111111111113',
  'P1 Test Member 24', 'p1-member-24@invalid.test', 'TEST-24', 'pending'
);

INSERT INTO public.member_fee_submissions (
  id, member_id, semester_id, reference_code, proof_storage_key, status,
  submitted_at, fee_amount_vnd_snapshot, rejection_reason, rejected_at, rejected_by,
  resubmission_requested_at, resubmission_requested_by
)
SELECT ('44444444-4444-4444-8444-' || lpad(n::text, 12, '0'))::uuid,
  ('33333333-3333-4333-8333-' || lpad(n::text, 12, '0'))::uuid,
  '11111111-1111-4111-8111-111111111112'::uuid, 'TEST-' || n,
  '11111111-1111-4111-8111-111111111112/' || n || '/original.jpg',
  CASE WHEN n IN (11, 12) THEN 'rejected' ELSE 'pending' END,
  now() - interval '1 hour', 120000,
  CASE WHEN n IN (11, 12) THEN 'Please upload a clearer receipt.' END,
  CASE WHEN n IN (11, 12) THEN now() - interval '1 hour' END,
  CASE WHEN n IN (11, 12) THEN '22222222-2222-4222-8222-222222222221'::uuid END,
  CASE WHEN n = 11 THEN now() - interval '1 hour' END,
  CASE WHEN n = 11 THEN '22222222-2222-4222-8222-222222222221'::uuid END
FROM generate_series(11, 21) AS n
UNION ALL
SELECT '44444444-4444-4444-8444-000000000023'::uuid,
  '33333333-3333-4333-8333-000000000023'::uuid,
  '11111111-1111-4111-8111-111111111112'::uuid, 'TEST-23',
  '11111111-1111-4111-8111-111111111112/23/original.jpg', 'pending',
  now() - interval '1 hour', 120000, NULL, NULL, NULL, NULL, NULL;
INSERT INTO public.member_fee_submissions (
  id, member_id, semester_id, reference_code, proof_storage_key, status, fee_amount_vnd_snapshot
) VALUES (
  '44444444-4444-4444-8444-000000000024',
  '33333333-3333-4333-8333-000000000024',
  '11111111-1111-4111-8111-111111111113', 'TEST-24',
  '11111111-1111-4111-8111-111111111113/33333333-3333-4333-8333-000000000024/proof.jpg',
  'pending', 120000
);

INSERT INTO public.member_fee_submission_proofs (
  submission_id, semester_id, storage_key, content_type, byte_size, position
)
SELECT id, semester_id, proof_storage_key, 'image/jpeg', 12, 1
FROM public.member_fee_submissions
WHERE semester_id = '11111111-1111-4111-8111-111111111112';
INSERT INTO public.member_fee_submission_proofs (
  submission_id, semester_id, storage_key, content_type, byte_size, position
) VALUES (
  '44444444-4444-4444-8444-000000000024',
  '11111111-1111-4111-8111-111111111113',
  '11111111-1111-4111-8111-111111111113/33333333-3333-4333-8333-000000000024/proof.jpg',
  'image/jpeg', 12, 1
);

INSERT INTO public.member_fee_verification_challenges (
  id, semester_id, member_id, email_normalized, code_hash,
  verification_token_hash, expires_at, verified_at
)
SELECT ('55555555-5555-4555-8555-' || lpad(n::text, 12, '0'))::uuid,
  '11111111-1111-4111-8111-111111111112',
  ('33333333-3333-4333-8333-' || lpad(n::text, 12, '0'))::uuid,
  'p1-member-' || n || '@invalid.test', 'test-code-hash', 'test-token-hash',
  now() + interval '15 minutes', now()
FROM (VALUES (11), (12), (13), (16)) AS fixtures(n);
COMMIT;
