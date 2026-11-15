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
    return NextResponse.json({ error: 'Proofs not found' }, { status: 404 });

  const { data: submission } = await access.db
    .from('member_fee_submissions')
    .select('id, semester_id, member_fee_submission_proofs(id, storage_key, position)')
    .eq('id', submissionId)
    .maybeSingle();
  const proofs = submission?.member_fee_submission_proofs ?? [];
  if (!submission || !proofs.length)
    return NextResponse.json({ error: 'Proofs not found' }, { status: 404 });

  const signed = await Promise.all(
    proofs
      .filter((proof: { storage_key: string }) =>
        proof.storage_key.startsWith(`${submission.semester_id}/`)
      )
      .sort(
        (a: { position: number }, b: { position: number }) =>
          a.position - b.position
      )
      .map(async (proof: { id: string; storage_key: string; position: number }) => {
        const { data, error } = await access.db.storage
          .from('member-fee-proofs')
          .createSignedUrl(proof.storage_key, 300);
        return error || !data?.signedUrl
          ? null
          : { id: proof.id, position: proof.position, url: data.signedUrl };
      })
  );
  const visibleProofs = signed.filter(Boolean);
  if (!visibleProofs.length)
    return NextResponse.json({ error: 'Proofs are unavailable' }, { status: 404 });
  return NextResponse.json(
    { proofs: visibleProofs },
    { headers: { 'Cache-Control': 'private, no-store' } }
  );
}
