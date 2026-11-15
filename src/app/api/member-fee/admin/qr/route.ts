import { randomUUID } from 'node:crypto';
import { NextResponse } from 'next/server';
import {
  feeDatabase,
  getMemberFeeImageInfo,
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  isValidProof,
  requireMemberFeeManager,
} from '@/lib/member-fee';

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const form = await request.formData();
  const semesterId = String(form.get('semesterId') ?? '');
  const file = form.get('file');
  if (!isMemberFeeUuid(semesterId) || !(file instanceof File))
    return NextResponse.json(
      { error: 'Semester and QR image are required' },
      { status: 400 }
    );
  const imageInfo = isValidProof(file)
    ? await getMemberFeeImageInfo(file)
    : null;
  if (!imageInfo)
    return NextResponse.json(
      { error: 'QR image must be a valid JPG, PNG, or WebP file under 5 MB' },
      { status: 400 }
    );

  const { data: semester } = await access.db
    .from('member_fee_semesters')
    .select('id, qr_image_path, status')
    .eq('id', semesterId)
    .maybeSingle();
  if (!semester)
    return NextResponse.json({ error: 'Semester not found' }, { status: 404 });
  if (semester.status !== 'draft')
    return NextResponse.json(
      { error: 'QR details are locked after a collection is opened.' },
      { status: 409 }
    );

  const path = `qr/${semesterId}/${randomUUID()}.${imageInfo.extension}`;
  const db = feeDatabase(access.db);
  const { error: uploadError } = await db.storage
    .from('member-fee-proofs')
    .upload(path, file, { contentType: imageInfo.contentType, upsert: false });
  if (uploadError)
    return NextResponse.json(
      { error: 'Unable to store QR image' },
      { status: 503 }
    );

  const { error: updateError } = await db.rpc('member_fee_set_collection_qr', {
    p_semester_id: semesterId,
    p_qr_image_path: path,
    p_actor_id: access.user.id,
  });
  if (updateError) {
    await db.storage.from('member-fee-proofs').remove([path]);
    return NextResponse.json(
      { error: 'Unable to save QR image' },
      { status: 500 }
    );
  }
  if (semester.qr_image_path)
    await db.storage.from('member-fee-proofs').remove([semester.qr_image_path]);
  return NextResponse.json({ ok: true, path });
}
