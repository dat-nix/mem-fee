import { NextResponse } from 'next/server';
import { createAdminClient } from '@/lib/supabase';
import {
  feeDatabase,
  getActiveSemester,
} from '@/lib/member-fee';

const IMAGE_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);

export async function GET() {
  try {
    const db = feeDatabase(await createAdminClient());
    const semester = await getActiveSemester(db);
    if (!semester?.qr_image_path?.startsWith(`qr/${semester.id}/`))
      return NextResponse.json({ error: 'QR code not available' }, { status: 404 });

    const { data, error } = await db.storage
      .from('member-fee-proofs')
      .createSignedUrl(semester.qr_image_path, 60);
    if (error || !data?.signedUrl)
      return NextResponse.json({ error: 'QR code not available' }, { status: 404 });

    const imageResponse = await fetch(data.signedUrl, { cache: 'no-store' });
    const contentType = imageResponse.headers.get('content-type')?.split(';')[0] ?? '';
    if (!imageResponse.ok || !IMAGE_TYPES.has(contentType))
      return NextResponse.json({ error: 'QR code not available' }, { status: 404 });

    const extension = contentType === 'image/jpeg' ? 'jpg' : contentType.slice(6);
    return new NextResponse(await imageResponse.arrayBuffer(), {
      headers: {
        'Content-Type': contentType,
        'Content-Disposition': `attachment; filename="nct-member-fee-qr.${extension}"`,
        'Cache-Control': 'private, no-store',
      },
    });
  } catch {
    return NextResponse.json({ error: 'QR code not available' }, { status: 404 });
  }
}
