import { randomUUID } from 'node:crypto';
import { NextResponse } from 'next/server';
import { createAdminClient } from '@/lib/supabase';
import {
  checkMemberFeeRateLimit,
  feeDatabase,
  getMemberFeeImageInfo,
  hashMemberFeeValue,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  isValidProof,
  MEMBER_FEE_MAX_PROOFS,
} from '@/lib/member-fee';

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });

  const form = await request.formData().catch(() => null);
  const challengeId =
    typeof form?.get('challengeId') === 'string'
      ? (form.get('challengeId') as string)
      : '';
  const verificationToken =
    typeof form?.get('verificationToken') === 'string'
      ? (form.get('verificationToken') as string)
      : '';
  const name =
    typeof form?.get('fullName') === 'string'
      ? (form.get('fullName') as string).trim()
      : '';
  const resubmissionOfSubmissionId =
    typeof form?.get('resubmissionOfSubmissionId') === 'string'
      ? (form.get('resubmissionOfSubmissionId') as string)
      : '';
  const proofs = form
    ?.getAll('proof')
    .filter((value): value is File => value instanceof File) ?? [];

  if (
    !isMemberFeeUuid(challengeId) ||
    (resubmissionOfSubmissionId !== '' && !isMemberFeeUuid(resubmissionOfSubmissionId)) ||
    !verificationToken ||
    !name ||
    proofs.length < 1 ||
    proofs.length > MEMBER_FEE_MAX_PROOFS ||
    proofs.some((proof) => !isValidProof(proof))
  )
    return NextResponse.json(
      {
        error:
          'Please check your details and submit one to three JPG, PNG, or WebP images up to 5 MB each.',
      },
      { status: 400 }
    );
  if (name.length > 200)
    return NextResponse.json(
      { error: 'Full name is too long.' },
      { status: 400 }
    );

  const imageInfo = await Promise.all(proofs.map(getMemberFeeImageInfo));
  if (imageInfo.some((info) => !info))
    return NextResponse.json(
      { error: 'Every proof must be a valid JPG, PNG, or WebP image.' },
      { status: 400 }
    );

  const rateLimit = await checkMemberFeeRateLimit(request, 'submit');
  if (!rateLimit.allowed)
    return NextResponse.json(
      { error: 'Too many submission attempts. Please try again later.' },
      {
        status: 429,
        headers: { 'Retry-After': String(rateLimit.retryAfter ?? 60) },
      }
    );

  const storageKeys: string[] = [];
  try {
    const db = feeDatabase(await createAdminClient());
    const challenge = await db
      .from('member_fee_verification_challenges')
      .select(
        'semester_id, member_id, verified_at, verification_token_hash, expires_at, consumed_at, invalidated_at'
      )
      .eq('id', challengeId)
      .maybeSingle();
    if (
      !challenge.data?.member_id ||
      !challenge.data.verified_at ||
      !challenge.data.verification_token_hash ||
      challenge.data.verification_token_hash !==
        hashMemberFeeValue(challengeId, verificationToken) ||
      challenge.data.consumed_at ||
      challenge.data.invalidated_at ||
      new Date(challenge.data.expires_at).getTime() <= Date.now()
    )
      return NextResponse.json(
        { error: 'Verification is invalid or expired.' },
        { status: 401 }
      );

    const { data: collection } = await db
      .from('member_fee_semesters')
      .select('status, is_active')
      .eq('id', challenge.data.semester_id)
      .maybeSingle();
    if (!collection?.is_active)
      return NextResponse.json(
        { error: 'This collection is closed and cannot accept new submissions.' },
        { status: 409 }
      );
    if (collection.status === 'closed') {
      const requestedReplacement = resubmissionOfSubmissionId
        ? await db
            .from('member_fee_submissions')
            .select('id')
            .eq('id', resubmissionOfSubmissionId)
            .eq('semester_id', challenge.data.semester_id)
            .eq('member_id', challenge.data.member_id)
            .eq('status', 'rejected')
            .not('resubmission_requested_at', 'is', null)
            .maybeSingle()
        : { data: null, error: null };
      if (!requestedReplacement.data)
        return NextResponse.json(
          { error: 'This collection is closed. A replacement must be requested by EBMB.' },
          { status: 409 }
        );
    } else if (collection.status !== 'open') {
      return NextResponse.json(
        { error: 'This collection is not accepting submissions.' },
        { status: 409 }
      );
    }

    const uploadMetadata: Array<{
      storage_key: string;
      content_type: string;
      byte_size: number;
    }> = [];
    for (const [index, proof] of proofs.entries()) {
      const info = imageInfo[index]!;
      const storageKey = `${challenge.data.semester_id}/${challenge.data.member_id}/${randomUUID()}.${info.extension}`;
      const { error: uploadError } = await db.storage
        .from('member-fee-proofs')
        .upload(storageKey, proof, {
          contentType: info.contentType,
          upsert: false,
        });
      if (uploadError) throw new Error('proof-upload-failed');
      storageKeys.push(storageKey);
      uploadMetadata.push({
        storage_key: storageKey,
        content_type: info.contentType,
        byte_size: proof.size,
      });
    }

    const { data, error } = await db.rpc('member_fee_create_submission_v2', {
      p_challenge_id: challengeId,
      p_verification_token_hash: hashMemberFeeValue(
        challengeId,
        verificationToken
      ),
      p_full_name: name,
      p_proofs: uploadMetadata,
      p_resubmission_of_submission_id: resubmissionOfSubmissionId || null,
    });
    if (error) {
      await db.storage.from('member-fee-proofs').remove(storageKeys);
      const message = error.message.includes('already been confirmed')
        ? 'This fee has already been confirmed.'
        : error.message.includes('already pending')
          ? 'Your transfer proof is already waiting for EBMB review.'
          : error.message.includes('closed')
            ? 'This collection is closed and cannot accept new submissions.'
            : error.message.includes('does not match')
              ? 'The confirmation details do not match our records.'
              : 'The submission could not be created.';
      return NextResponse.json({ error: message }, { status: 409 });
    }
    return NextResponse.json({
      referenceCode: data?.[0]?.reference_code,
      status: 'pending',
      submissionId: data?.[0]?.submission_id,
    });
  } catch (error) {
    try {
      if (storageKeys.length) {
        const db = feeDatabase(await createAdminClient());
        await db.storage.from('member-fee-proofs').remove(storageKeys);
      }
    } catch {
      // The bucket is private and generated keys are unguessable. A failed
      // cleanup never exposes proof data and can be handled operationally.
    }
    return NextResponse.json(
      {
        error:
          error instanceof Error && error.message === 'proof-upload-failed'
            ? 'A proof image could not be saved. Please retry without leaving this page.'
            : 'The request could not be processed. Please try again.',
      },
      { status: 503 }
    );
  }
}
