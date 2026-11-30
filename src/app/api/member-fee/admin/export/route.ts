import { NextResponse } from 'next/server';
import {
  MEMBER_FEE_BUSINESS_TIME_ZONE,
  getActiveSemester,
  isMemberFeeUuid,
  requireMemberFeeManager,
} from '@/lib/member-fee';

const csvCell = (value: unknown) => {
  const raw = String(value ?? '').replaceAll('"', '""');
  const safe = /^[=+\-@]/.test(raw) ? `'${raw}` : raw;
  return `"${safe}"`;
};

function exportFilename(collectionName: string) {
  const safeName = collectionName
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-zA-Z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .toLowerCase()
    .slice(0, 60) || 'collection';
  const date = new Intl.DateTimeFormat('en-CA', {
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    timeZone: MEMBER_FEE_BUSINESS_TIME_ZONE,
  }).format(new Date());
  return `member-fee-${safeName}-${date}.csv`;
}

export async function GET(request: Request) {
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const requestedSemesterId = new URL(request.url).searchParams.get('semesterId');
  if (requestedSemesterId && !isMemberFeeUuid(requestedSemesterId))
    return NextResponse.json({ error: 'Invalid collection ID' }, { status: 400 });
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

  const { data, error } = await access.db
    .from('member_fee_members')
    .select(
      '*, member_fee_submissions(status, submitted_at, confirmed_at, rejected_at, rejection_reason, fee_amount_vnd_snapshot, received_amount_vnd, member_fee_bank_transactions(bank_transaction_reference, statement_locator, transaction_occurred_at, received_amount_vnd, transfer_description, admin_note, verified_at, fallback_attested))'
    )
    .eq('semester_id', semester.id)
    .order('full_name');
  if (error)
    return NextResponse.json(
      { error: 'Unable to export this collection.' },
      { status: 500 }
    );

  const rows: unknown[][] = [
    [
      'Collection',
      'Collection status',
      'Member name',
      'Oldbies email',
      'Newbies email',
      'Reference code',
      'Payment status',
      'Latest submission',
      'Confirmation',
      'Expected fee amount',
      'Received amount',
      'Bank transaction reference',
      'Bank statement-row locator',
      'Bank transaction date/time',
      'Transfer description',
      'Admin note',
      'Bank verification timestamp',
      'Fallback attested',
      'Rejection reason',
    ],
  ];
  for (const member of data ?? []) {
    const submissions = [...(member.member_fee_submissions ?? [])].sort(
      (a: { submitted_at: string }, b: { submitted_at: string }) =>
        b.submitted_at.localeCompare(a.submitted_at)
    );
    const latest = submissions[0];
    const transaction = latest?.member_fee_bank_transactions?.[0];
    rows.push([
      semester.name,
      semester.status,
      member.full_name,
      member.oldbies_email,
      member.newbies_email,
      member.reference_code,
      member.effective_status,
      latest?.submitted_at,
      latest?.confirmed_at,
      latest?.fee_amount_vnd_snapshot ?? semester.fee_amount_vnd,
      transaction?.received_amount_vnd ?? latest?.received_amount_vnd,
      transaction?.bank_transaction_reference,
      transaction?.statement_locator,
      transaction?.transaction_occurred_at,
      transaction?.transfer_description,
      transaction?.admin_note,
      transaction?.verified_at,
      transaction?.fallback_attested ? 'yes' : '',
      latest?.rejection_reason,
    ]);
  }
  return new NextResponse(
    `\uFEFF${rows.map((row) => row.map(csvCell).join(',')).join('\r\n')}`,
    {
      headers: {
        'Content-Type': 'text/csv; charset=utf-8',
        'Content-Disposition': `attachment; filename="${exportFilename(semester.name)}"`,
        'Cache-Control': 'no-store',
      },
    }
  );
}
