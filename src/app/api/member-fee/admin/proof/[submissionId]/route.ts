import { NextResponse } from 'next/server';
import { isMemberFeeUuid, requireMemberFeeManager } from '@/lib/member-fee';

export async function GET(
  _request: Request,
  { params }: { params: Promise<{ submissionId: string }> }
) {
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const { submissionId } = await params;
  if (!isMemberFeeUuid(submissionId))
    return NextResponse.json({ error: 'Proof not found' }, { status: 404 });
  const { data: submission } = await access.db
    .from('member_fee_submissions')
    .select('id, semester_id, proof_storage_key')
    .eq('id', submissionId)
    .maybeSingle();
  if (!submission?.proof_storage_key.startsWith(`${submission.semester_id}/`))
    return NextResponse.json({ error: 'Proof not found' }, { status: 404 });
  const { data, error } = await access.db.storage
    .from('member-fee-proofs')
    .createSignedUrl(submission.proof_storage_key, 300);
  if (error || !data?.signedUrl)
    return NextResponse.json({ error: 'Proof unavailable' }, { status: 404 });
  return NextResponse.redirect(data.signedUrl, {
    headers: { 'Cache-Control': 'private, max-age=60' },
  });
}
