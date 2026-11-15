import { NextResponse } from 'next/server';
import { createAdminClient } from '@/lib/supabase';
import {
  checkMemberFeeRateLimit,
  createMemberFeeToken,
  feeDatabase,
  hashMemberFeeValue,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  recordMemberFeeVerificationFailure,
} from '@/lib/member-fee';

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const body = await request.json().catch(() => null);
  const challengeId =
    typeof body?.challengeId === 'string' ? body.challengeId : '';
  const code = typeof body?.code === 'string' ? body.code.trim() : '';
  if (!isMemberFeeUuid(challengeId) || !/^\d{6}$/.test(code))
    return NextResponse.json(
      { error: 'Invalid or expired verification code.' },
      { status: 400 }
    );

  const db = feeDatabase(await createAdminClient());
  const { data: challenge } = await db
    .from('member_fee_verification_challenges')
    .select('email_normalized, expires_at')
    .eq('id', challengeId)
    .maybeSingle();
  const email = challenge?.email_normalized;
  const rateLimit = await checkMemberFeeRateLimit(
    request,
    'verify',
    email,
    challengeId
  );
  if (!rateLimit.allowed)
    return NextResponse.json(
      { error: 'Too many verification attempts. Please try again later.' },
      {
        status: 429,
        headers: { 'Retry-After': String(rateLimit.retryAfter ?? 60) },
      }
    );

  const token = createMemberFeeToken();
  try {
    const { data, error } = await db.rpc('member_fee_verify_challenge', {
      p_challenge_id: challengeId,
      p_code_hash: hashMemberFeeValue(challengeId, code),
      p_verification_token_hash: hashMemberFeeValue(challengeId, token),
    });
    if (error || !data?.[0]) throw error ?? new Error('Verification failed');
    return NextResponse.json({
      verificationToken: token,
      member: data[0],
    });
  } catch {
    if (email) await recordMemberFeeVerificationFailure(request, email);
    return NextResponse.json(
      { error: 'Invalid or expired verification code.' },
      { status: 401 }
    );
  }
}
