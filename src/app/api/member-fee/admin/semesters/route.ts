import { NextResponse } from 'next/server';
import {
  businessDateTimeToIso,
  getActiveSemester,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  requireMemberFeeManager,
  validateSemesterInput,
} from '@/lib/member-fee';

function payload(body: Record<string, unknown>) {
  return {
    name: String(body.name ?? '').trim(),
    feeAmountVnd: Number(body.feeAmountVnd),
    bankName: String(body.bankName ?? '').trim(),
    bankAccountNumber: String(body.bankAccountNumber ?? '').trim(),
    accountHolder: String(body.accountHolder ?? '').trim(),
    startDate: String(body.startDate ?? ''),
    deadlineAt: businessDateTimeToIso(body.deadlineAt),
    referencePrefix: String(body.referencePrefix ?? '')
      .trim()
      .toUpperCase(),
  };
}

export async function GET() {
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const { data, error } = await access.db
    .from('member_fee_semesters')
    .select('*')
    .order('start_date', { ascending: false });
  if (error)
    return NextResponse.json(
      { error: 'Unable to load collections' },
      { status: 500 }
    );
  return NextResponse.json({ semesters: data });
}

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const body = await request.json().catch(() => null);
  const errorMessage = validateSemesterInput(body ?? {});
  if (errorMessage)
    return NextResponse.json({ error: errorMessage }, { status: 400 });

  const input = payload(body);
  const { data, error } = await access.db.rpc('member_fee_create_collection', {
    p_name: input.name,
    p_fee_amount_vnd: input.feeAmountVnd,
    p_bank_name: input.bankName,
    p_bank_account_number: input.bankAccountNumber,
    p_account_holder: input.accountHolder,
    p_start_date: input.startDate,
    p_deadline_at: input.deadlineAt,
    p_reference_prefix: input.referencePrefix,
    p_actor_id: access.user.id,
  });
  const semesterId = data?.[0]?.semester_id;
  if (error || !semesterId)
    return NextResponse.json(
      { error: 'The collection could not be created.' },
      { status: 409 }
    );
  const { data: semester } = await access.db
    .from('member_fee_semesters')
    .select('*')
    .eq('id', semesterId)
    .single();
  return NextResponse.json({ semester });
}

export async function PATCH(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const body = await request.json().catch(() => null);
  const id = typeof body?.id === 'string' ? body.id : '';
  const errorMessage = validateSemesterInput(body ?? {});
  if (!isMemberFeeUuid(id) || errorMessage)
    return NextResponse.json(
      { error: errorMessage ?? 'The collection ID is required.' },
      { status: 400 }
    );

  const input = payload(body);
  const { error } = await access.db.rpc('member_fee_update_draft_collection', {
    p_semester_id: id,
    p_name: input.name,
    p_fee_amount_vnd: input.feeAmountVnd,
    p_bank_name: input.bankName,
    p_bank_account_number: input.bankAccountNumber,
    p_account_holder: input.accountHolder,
    p_start_date: input.startDate,
    p_deadline_at: input.deadlineAt,
    p_reference_prefix: input.referencePrefix,
    p_actor_id: access.user.id,
  });
  if (error)
    return NextResponse.json(
      {
        error: error.message.includes('Only draft')
          ? error.message
          : 'The collection could not be updated.',
      },
      { status: 409 }
    );
  return NextResponse.json({ ok: true });
}

export async function PUT(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const body = await request.json().catch(() => null);
  const id = typeof body?.id === 'string' ? body.id : '';
  const action = body?.action;
  const reason = typeof body?.reason === 'string' ? body.reason.trim() : '';
  if (!isMemberFeeUuid(id) || !['open', 'close', 'reopen'].includes(action))
    return NextResponse.json(
      { error: 'Collection ID and lifecycle action are required.' },
      { status: 400 }
    );
  if (action === 'reopen' && (!reason || reason.length > 2000))
    return NextResponse.json(
      { error: 'A reopen reason is required.' },
      { status: 400 }
    );

  const { data, error } = await access.db.rpc(
    'member_fee_transition_collection',
    {
      p_semester_id: id,
      p_action: action,
      p_actor_id: access.user.id,
      p_reason: reason || null,
    }
  );
  if (error || !data?.[0])
    return NextResponse.json(
      { error: error?.message ?? 'The collection state could not be changed.' },
      { status: 409 }
    );
  return NextResponse.json({
    collection: data[0],
    activeSemester: await getActiveSemester(access.db),
  });
}
