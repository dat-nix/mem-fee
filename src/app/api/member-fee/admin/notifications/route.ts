import { NextResponse } from 'next/server';
import {
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  getMemberFeeReminderRecipient,
  requireMemberFeeManager,
  sendMemberFeeRejectionEmail,
} from '@/lib/member-fee';

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const body = await request.json().catch(() => null);
  const submissionId =
    typeof body?.submissionId === 'string' ? body.submissionId : '';
  if (!isMemberFeeUuid(submissionId))
    return NextResponse.json({ error: 'Invalid submission ID' }, { status: 400 });
  const { data: claim, error: claimError } = await access.db.rpc(
    'member_fee_claim_notification',
    { p_submission_id: submissionId }
  );
  if (claimError || !claim?.[0])
    return NextResponse.json(
      { error: 'Notification is not retryable or is already being processed' },
      { status: 409 }
    );
  const { data: member } = await access.db
    .from('member_fee_members')
    .select(
      'full_name, oldbies_email, newbies_email, oldbies_email_normalized, newbies_email_normalized, last_verified_email_normalized, reference_code'
    )
    .eq('id', claim[0].member_id)
    .single();
  try {
    if (!member) throw new Error('Member record unavailable');
    await sendMemberFeeRejectionEmail(
      member,
      claim[0].rejection_reason,
      getMemberFeeReminderRecipient(member)
    );
    const { data: finished, error: finishError } = await access.db.rpc(
      'member_fee_finish_notification',
      { p_submission_id: submissionId, p_success: true, p_error: '' }
    );
    if (finishError || !finished)
      return NextResponse.json(
        { error: 'Email delivery state is ambiguous; retry after review.' },
        { status: 502 }
      );
    return NextResponse.json({ ok: true, delivery: 'accepted' });
  } catch (error) {
    await access.db.rpc('member_fee_finish_notification', {
      p_submission_id: submissionId,
      p_success: false,
      p_error: error instanceof Error ? error.message : 'Email delivery failed',
    });
    return NextResponse.json(
      { error: 'Email delivery failed' },
      { status: 502 }
    );
  }
}
