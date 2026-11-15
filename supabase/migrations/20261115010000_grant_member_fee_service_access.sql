-- The application talks to PostgREST with the server-only service role.
-- Keep every member-fee table private from browser roles while granting the
-- standalone server the privileges its routes and RPCs require.
REVOKE ALL ON TABLE
  public.member_fee_managers,
  public.member_fee_semesters,
  public.member_fee_members,
  public.member_fee_submissions,
  public.member_fee_verification_challenges,
  public.member_fee_member_emails
FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE
  public.member_fee_managers,
  public.member_fee_semesters,
  public.member_fee_members,
  public.member_fee_submissions,
  public.member_fee_verification_challenges,
  public.member_fee_member_emails
TO service_role;
