import { NextResponse } from 'next/server';
import {
  getActiveSemester,
  getMemberFeeReminderRecipient,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  parseBankConfirmationInput,
  requireMemberFeeManager,
  sendMemberFeeRejectionEmail,
} from '@/lib/member-fee';

const VALID_STATUSES = ['unpaid', 'pending', 'confirmed', 'rejected'];

export async function GET(request: Request) {
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const params = new URL(request.url).searchParams;
  const query = params.get('q')?.trim() ?? '';
  const status = params.get('status');
  const requestedSemesterId = params.get('semesterId');
  if (query.length > 100)
    return NextResponse.json(
      { error: 'Search query is too long' },
      { status: 400 }
    );
  if (requestedSemesterId && !isMemberFeeUuid(requestedSemesterId))
    return NextResponse.json(
      { error: 'Invalid collection ID' },
      { status: 400 }
    );

  const semester = requestedSemesterId
    ? (
        await access.db
          .from('member_fee_semesters')
          .select('*')
          .eq('id', requestedSemesterId)
          .maybeSingle()
      ).data
    : await getActiveSemester(access.db);
  if (!semester)
    return NextResponse.json({ error: 'Collection not found' }, { status: 404 });

  const { data: overviewMembers, error: overviewError } = await access.db
    .from('member_fee_members')
    .select('effective_status')
    .eq('semester_id', semester.id);
  if (overviewError)
    return NextResponse.json(
      { error: 'Unable to load overview' },
      { status: 500 }
    );
  const counts = (overviewMembers ?? []).reduce(
    (result: Record<string, number>, member: { effective_status: string }) => {
      result[member.effective_status] =
        (result[member.effective_status] ?? 0) + 1;
      return result;
    },
    {}
  );

  let membersQuery = access.db
    .from('member_fee_members')
    .select(
      '*, member_fee_submissions(id, status, submitted_at, confirmed_at, confirmed_by, reopened_at, reopened_by, reopen_reason, rejected_at, rejected_by, rejection_reason, notification_state, notification_attempts, notification_error, fee_amount_vnd_snapshot, received_amount_vnd, member_fee_submission_proofs(id, position), member_fee_bank_transactions(id, receiving_bank_name, receiving_account_identity, bank_transaction_reference, statement_locator, statement_period_start, statement_period_end, transaction_occurred_at, received_amount_vnd, transfer_description, counterparty_information, admin_note, verified_by, verified_at, fallback_attested, verification_state, second_reviewed_by, second_reviewed_at))'
    )
    .eq('semester_id', semester.id)
    .order('full_name');
  if (status && VALID_STATUSES.includes(status))
    membersQuery = membersQuery.eq('effective_status', status);

  if (query) {
    // Do not pass manager-entered search text to PostgREST's raw .or syntax.
    const pattern = '%' + query.replace(/[\\%_]/g, '\\$&') + '%';
    const [byName, byOldbies, byNewbies] = await Promise.all([
      access.db
        .from('member_fee_members')
        .select('id')
        .eq('semester_id', semester.id)
        .ilike('full_name', pattern),
      access.db
        .from('member_fee_members')
        .select('id')
        .eq('semester_id', semester.id)
        .ilike('oldbies_email', pattern),
      access.db
        .from('member_fee_members')
        .select('id')
        .eq('semester_id', semester.id)
        .ilike('newbies_email', pattern),
    ]);
    const searchError = byName.error ?? byOldbies.error ?? byNewbies.error;
    if (searchError)
      return NextResponse.json(
        { error: 'Unable to search members' },
        { status: 500 }
      );
    const matchingIds = new Set(
      [...(byName.data ?? []), ...(byOldbies.data ?? []), ...(byNewbies.data ?? [])].map(
        (member) => member.id
      )
    );
    if (matchingIds.size === 0) membersQuery = membersQuery.in('id', ['00000000-0000-0000-0000-000000000000']);
    else membersQuery = membersQuery.in('id', [...matchingIds]);
  }

  const [{ data: members, error: membersError }, { data: confirmations }] =
    await Promise.all([
      membersQuery,
      access.db
        .from('member_fee_submissions')
        .select('received_amount_vnd')
        .eq('semester_id', semester.id)
        .eq('status', 'confirmed'),
    ]);
  if (membersError)
    return NextResponse.json(
      { error: 'Unable to load members' },
      { status: 500 }
    );

  const totalCollectedVnd = (confirmations ?? []).reduce(
    (sum: number, row: { received_amount_vnd: number | null }) =>
      sum + (row.received_amount_vnd ?? semester.fee_amount_vnd),
    0
  );
  const totalMembers = overviewMembers?.length ?? 0;
  const deadlinePassed =
    semester.status === 'open' &&
    Boolean(semester.deadline_at) &&
    new Date(semester.deadline_at).getTime() < Date.now();
  const overdueCount = deadlinePassed
    ? (counts.unpaid ?? 0) + (counts.rejected ?? 0)
    : 0;

  return NextResponse.json(
    {
      semester,
      members: members ?? [],
      counts,
      overdueCount,
      deadlinePassed,
      totalCollectedVnd,
      totalExpectedVnd: totalMembers * semester.fee_amount_vnd,
      collectionProgress:
        totalMembers === 0
          ? 0
          : Math.round(((counts.confirmed ?? 0) / totalMembers) * 100),
    },
    { headers: { 'Cache-Control': 'private, no-store' } }
  );
}

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const body = await request.json().catch(() => null);
  const submissionId =
    typeof body?.submissionId === 'string' ? body.submissionId : '';
  const action = body?.action;
  if (
    !isMemberFeeUuid(submissionId) ||
    !['confirm', 'reconfirm', 'reject', 'reopen', 'finalize_fallback'].includes(action)
  )
    return NextResponse.json(
      { error: 'Invalid review request' },
      { status: 400 }
    );

  if (action === 'confirm' || action === 'reconfirm') {
    const confirmation = parseBankConfirmationInput(body ?? {});
    if (!confirmation.value)
      return NextResponse.json(
        { error: confirmation.error ?? 'Invalid bank verification details.' },
        { status: 400 }
      );
    const value = confirmation.value;
    const { data, error } = await access.db.rpc(
      action === 'reconfirm'
        ? 'member_fee_reconfirm_submission'
        : 'member_fee_confirm_submission',
      {
        p_submission_id: submissionId,
        p_admin_id: access.user.id,
        p_bank_transaction_reference: value.bankTransactionReference || null,
        p_statement_locator: value.statementLocator || null,
        p_statement_period_start: value.statementPeriodStart || null,
        p_statement_period_end: value.statementPeriodEnd || null,
        p_transaction_occurred_at: value.transactionOccurredAt,
        p_received_amount_vnd: value.receivedAmountVnd,
        p_transfer_description: value.transferDescription,
        p_counterparty_information: value.counterpartyInformation || null,
        p_admin_note: value.adminNote || null,
        p_comparison_confirmed: value.bankComparisonConfirmed,
        p_fallback_attested: value.fallbackAttested,
      }
    );
    if (error || !data?.[0]) {
      const duplicateTransaction = error?.code === '23505' ||
        error?.message.includes('already associated');
      return NextResponse.json(
        {
          error: duplicateTransaction
            ? 'This bank transaction is already associated with another payment.'
            : error?.message === 'Submission is no longer pending' ||
                error?.message === 'Submission is not awaiting a reopened review'
              ? error.message
              : 'Could not confirm payment.',
        },
        {
          status:
            duplicateTransaction ||
            error?.message === 'Submission is no longer pending' ||
            error?.message === 'Submission is not awaiting a reopened review'
              ? 409
              : 400,
        }
      );
    }
    return NextResponse.json({
      ok: true,
      review: data[0],
      awaitingSecondaryReview: data[0].status === 'awaiting_secondary_review',
    });
  }

  if (action === 'finalize_fallback') {
    const { data, error } = await access.db.rpc(
      'member_fee_finalize_fallback_confirmation',
      {
        p_submission_id: submissionId,
        p_admin_id: access.user.id,
        p_comparison_confirmed: body?.bankComparisonConfirmed === true,
      }
    );
    if (error || !data?.[0])
      return NextResponse.json(
        { error: 'Could not complete the independent second review.' },
        { status: error?.message.includes('manager') ? 403 : 409 }
      );
    return NextResponse.json({ ok: true, review: data[0] });
  }

  if (action === 'reopen') {
    const reason = typeof body?.reason === 'string' ? body.reason.trim() : '';
    if (!reason || reason.length > 2000)
      return NextResponse.json(
        { error: 'A reopen reason is required.' },
        { status: 400 }
      );
    const { data, error } = await access.db.rpc('member_fee_reopen_submission', {
      p_submission_id: submissionId,
      p_reason: reason,
      p_admin_id: access.user.id,
    });
    if (error || !data?.[0])
      return NextResponse.json(
        {
          error:
            error?.message === 'Submission is no longer confirmed'
              ? error.message
              : 'Could not reopen this payment.',
        },
        { status: error?.message === 'Submission is no longer confirmed' ? 409 : 500 }
      );
    return NextResponse.json({ ok: true, review: data[0] });
  }

  const reason = typeof body?.reason === 'string' ? body.reason.trim() : '';
  if (!reason || reason.length > 2000)
    return NextResponse.json(
      { error: 'A rejection reason is required.' },
      { status: 400 }
    );
  const { data: review, error } = await access.db.rpc(
    'member_fee_reject_submission',
    {
      p_submission_id: submissionId,
      p_reason: reason,
      p_admin_id: access.user.id,
    }
  );
  if (error || !review?.[0])
    return NextResponse.json(
      {
        error:
          error?.message === 'Submission is no longer pending'
            ? error.message
            : 'Could not reject submission.',
      },
      { status: error?.message === 'Submission is no longer pending' ? 409 : 500 }
    );

  const notification = await notifyRejection(
    access.db,
    submissionId,
    review[0].member_id,
    review[0].rejection_reason
  );
  return NextResponse.json({ ok: true, review: review[0], notification });
}

async function notifyRejection(
  db: any,
  submissionId: string,
  memberId: string,
  reason: string
) {
  const { data: claim, error: claimError } = await db.rpc(
    'member_fee_claim_notification',
    { p_submission_id: submissionId }
  );
  if (claimError || !claim?.[0]) return 'failed';
  const { data: member } = await db
    .from('member_fee_members')
    .select(
      'full_name, oldbies_email, newbies_email, oldbies_email_normalized, newbies_email_normalized, last_verified_email_normalized, reference_code'
    )
    .eq('id', memberId)
    .single();
  try {
    if (!member) throw new Error('Member record unavailable');
    await sendMemberFeeRejectionEmail(
      member,
      reason,
      getMemberFeeReminderRecipient(member)
    );
    const { data: finished } = await db.rpc('member_fee_finish_notification', {
      p_submission_id: submissionId,
      p_success: true,
      p_error: '',
    });
    return finished ? 'sent' : 'ambiguous';
  } catch (error) {
    await db.rpc('member_fee_finish_notification', {
      p_submission_id: submissionId,
      p_success: false,
      p_error: error instanceof Error ? error.message : 'Email delivery failed',
    });
    return 'failed';
  }
}
