import { randomUUID } from 'node:crypto';
import { NextResponse } from 'next/server';
import { createAdminClient } from '@/lib/supabase';
import {
  checkMemberFeeRateLimit,
  createMemberFeeCode,
  feeDatabase,
  getActiveSemester,
  hashMemberFeeValue,
  isSameOriginMemberFeeMutation,
  normalizeFeeEmail,
  sendMemberFeeVerificationEmail,
  UNKNOWN_MEMBER_MESSAGE,
} from '@/lib/member-fee';

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const body = await request.json().catch(() => null);
  const email =
    typeof body?.email === 'string' ? normalizeFeeEmail(body.email) : '';
  if (!email?.includes('@') || email.length > 254)
    return NextResponse.json(
      { error: UNKNOWN_MEMBER_MESSAGE },
      { status: 404 }
    );

  const rateLimit = await checkMemberFeeRateLimit(request, 'lookup', email);
  if (!rateLimit.allowed)
    return NextResponse.json(
      { error: 'Too many verification requests. Please try again later.' },
      {
        status: 429,
        headers: { 'Retry-After': String(rateLimit.retryAfter ?? 60) },
      }
    );

  try {
    const db = feeDatabase(await createAdminClient());
    const semester = await getActiveSemester(db);
    const challengeId = randomUUID();
    const code = createMemberFeeCode();
    const { data: issued, error: issueError } = semester
      ? await db.rpc('member_fee_issue_challenge', {
          p_challenge_id: challengeId,
          p_email_normalized: email,
          p_code_hash: hashMemberFeeValue(challengeId, code),
          p_expires_at: new Date(Date.now() + 15 * 60 * 1000).toISOString(),
        })
      : { data: null, error: null };
    if (issueError) throw issueError;
    const challenge = issued?.[0];
    if (challenge) {
      try {
        await sendMemberFeeVerificationEmail(challenge.recipient_email, code);
        await db
          .from('member_fee_verification_challenges')
          .update({ delivery_state: 'sent' })
          .eq('id', challengeId);
      } catch (error) {
        await db
          .from('member_fee_verification_challenges')
          .update({
            delivery_state: 'failed',
            delivery_error:
              error instanceof Error ? error.message : 'Delivery failed',
          })
          .eq('id', challengeId);
        // Keep the response shape/status generic even when delivery fails.
        // Returning 503 only for roster hits would disclose membership.
      }
    }

    return NextResponse.json({
      challengeId,
      message:
        'If this email is on the active member roster, a verification code has been sent.',
      ...(process.env.NODE_ENV === 'development' &&
      process.env.MEMBER_FEE_EMAIL_ENABLED !== 'true' &&
      challenge
        ? { devCode: code }
        : {}),
    });
  } catch {
    return NextResponse.json(
      { error: 'The system could not be reached. Please try again.' },
      { status: 503 }
    );
  }
}
