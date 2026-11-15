import { NextResponse } from 'next/server';
import {
  getActiveSemester,
  getMemberFeeReminderRecipient,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  requireMemberFeeManager,
  sendMemberFeeReminderEmail,
} from '@/lib/member-fee';

const CATEGORIES = ['unpaid', 'pending', 'rejected'] as const;
type ReminderCategory = (typeof CATEGORIES)[number];

function categoryFrom(value: string | null): ReminderCategory | null {
  return CATEGORIES.includes(value as ReminderCategory)
    ? (value as ReminderCategory)
    : null;
}

async function collectionForRequest(db: any, semesterId: string | null) {
  if (!semesterId) return getActiveSemester(db);
  if (!isMemberFeeUuid(semesterId)) return null;
  const { data } = await db
    .from('member_fee_semesters')
    .select('*')
    .eq('id', semesterId)
    .maybeSingle();
  return data;
}

export async function GET(request: Request) {
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const params = new URL(request.url).searchParams;
  const category = categoryFrom(params.get('category'));
  const semester = await collectionForRequest(access.db, params.get('semesterId'));
  if (!semester || !category)
    return NextResponse.json(
      { error: 'A valid collection and reminder category are required.' },
      { status: 400 }
    );

  const [{ data: members, error }, { data: attempts }] = await Promise.all([
    access.db
      .from('member_fee_members')
      .select(
        'id, full_name, reference_code, effective_status, oldbies_email, newbies_email, oldbies_email_normalized, newbies_email_normalized, last_verified_email_normalized'
      )
      .eq('semester_id', semester.id)
      .eq('effective_status', category)
      .order('full_name'),
    access.db
      .from('member_fee_reminder_attempts')
      .select('id, member_id, category, status, requested_at, sent_at, error')
      .eq('semester_id', semester.id)
      .eq('category', category)
      .order('requested_at', { ascending: false })
      .limit(1000),
  ]);
  if (error)
    return NextResponse.json(
      { error: 'Unable to preview reminder recipients.' },
      { status: 500 }
    );

  const latestAttempt = new Map<string, any>();
  for (const attempt of attempts ?? []) {
    if (!latestAttempt.has(attempt.member_id))
      latestAttempt.set(attempt.member_id, attempt);
  }
  const now = Date.now();
  const recipients = (members ?? []).map((member: any) => {
    const recipient = getMemberFeeReminderRecipient(member);
    const attempt = latestAttempt.get(member.id);
    const sentAt = attempt?.sent_at ? new Date(attempt.sent_at).getTime() : 0;
    const unresolved = attempt?.status === 'sending' || attempt?.status === 'unknown';
    const coolingDown =
      (attempt?.status === 'sent' && sentAt > now - 72 * 60 * 60 * 1000) || unresolved;
    return {
      memberId: member.id,
      fullName: member.full_name,
      referenceCode: member.reference_code,
      recipient,
      eligible: Boolean(recipient) && !coolingDown,
      reason: !recipient
        ? 'No verified or roster email is available.'
        : coolingDown
          ? unresolved
            ? 'Delivery is unresolved. Reconcile the provider result before retrying.'
            : 'A reminder is still within its cooldown period.'
          : null,
      lastAttempt: attempt
        ? {
            attemptId: attempt.id,
            status: attempt.status,
            requestedAt: attempt.requested_at,
            sentAt: attempt.sent_at,
            error: attempt.error,
          }
        : null,
    };
  });
  return NextResponse.json(
    {
      semester: { id: semester.id, name: semester.name, deadline_at: semester.deadline_at },
      category,
      recipients,
      eligibleCount: recipients.filter(
        (recipient: { eligible: boolean }) => recipient.eligible
      ).length,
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
  if (body?.action === 'resolve') {
    const attemptId = typeof body.attemptId === 'string' ? body.attemptId : '';
    const outcome = body.outcome === 'sent' || body.outcome === 'failed' ? body.outcome : '';
    const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
    if (!isMemberFeeUuid(attemptId) || !outcome || !reason || reason.length > 1000)
      return NextResponse.json(
        { error: 'A reminder attempt, checked outcome, and reason are required.' },
        { status: 400 }
      );
    const { data, error } = await access.db.rpc('member_fee_resolve_reminder_attempt', {
      p_attempt_id: attemptId,
      p_actor_id: access.user.id,
      p_outcome: outcome,
      p_reason: reason,
    });
    if (error || data !== true)
      return NextResponse.json({ error: 'Could not reconcile this reminder attempt.' }, { status: 409 });
    return NextResponse.json({ ok: true });
  }
  const semesterId = typeof body?.semesterId === 'string' ? body.semesterId : '';
  const category = categoryFrom(typeof body?.category === 'string' ? body.category : null);
  const rawMemberIds = Array.isArray(body?.memberIds) ? body.memberIds : [];
  const memberIds = [...new Set(rawMemberIds)].filter(isMemberFeeUuid);
  if (
    !body?.confirmed ||
    !isMemberFeeUuid(semesterId) ||
    !category ||
    !memberIds.length ||
    memberIds.length > 200 ||
    memberIds.length !== rawMemberIds.length
  )
    return NextResponse.json(
      { error: 'Confirm a valid, bounded reminder recipient list.' },
      { status: 400 }
    );

  const semester = await collectionForRequest(access.db, semesterId);
  if (!semester)
    return NextResponse.json({ error: 'Collection not found.' }, { status: 404 });

  let sent = 0;
  let failed = 0;
  let skipped = 0;
  for (const memberId of memberIds) {
    const { data: claim, error: claimError } = await access.db.rpc(
      'member_fee_claim_reminder',
      {
        p_semester_id: semester.id,
        p_member_id: memberId,
        p_category: category,
        p_actor_id: access.user.id,
      }
    );
    const claimed = claim?.[0];
    if (claimError || !claimed) {
      skipped += 1;
      continue;
    }
    try {
      await sendMemberFeeReminderEmail(
        {
          full_name: claimed.full_name,
          reference_code: claimed.reference_code,
        },
        { name: claimed.collection_name, deadline_at: claimed.deadline_at },
        claimed.recipient_email,
        category
      );
      const { data: finished } = await access.db.rpc('member_fee_finish_reminder', {
        p_attempt_id: claimed.attempt_id,
        p_actor_id: access.user.id,
        p_outcome: 'sent',
        p_error: null,
      });
      if (finished) sent += 1;
      else failed += 1;
    } catch (error) {
      failed += 1;
      const providerStatus =
        typeof error === 'object' && error !== null && '$metadata' in error
          ? (error as { $metadata?: { httpStatusCode?: number } }).$metadata?.httpStatusCode
          : undefined;
      const deliveryOutcome =
        providerStatus !== undefined && providerStatus >= 400 && providerStatus < 500
          ? 'failed'
          : 'unknown';
      await access.db.rpc('member_fee_finish_reminder', {
        p_attempt_id: claimed.attempt_id,
        p_actor_id: access.user.id,
        p_outcome: deliveryOutcome,
        p_error: error instanceof Error ? error.message : 'Email delivery failed',
      });
    }
  }
  return NextResponse.json({ ok: true, sent, failed, skipped });
}
