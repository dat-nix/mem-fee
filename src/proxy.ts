import { createServerClient } from '@supabase/ssr';
import type { NextRequest } from 'next/server';
import { NextResponse } from 'next/server';
import { checkRateLimit, clientIp } from '@/lib/rate-limit';

export async function proxy(request: NextRequest) {
  if (request.nextUrl.pathname.startsWith('/api/')) {
    const path = request.nextUrl.pathname;
    const isUpload =
      path.startsWith('/api/member-fee/submit') ||
      path.startsWith('/api/member-fee/admin/import');
    // A member may send up to three five-megabyte proof images. The route
    // performs a second, per-file limit before anything reaches storage.
    const maxPayload = path.startsWith('/api/member-fee/submit')
      ? 16 * 1024 * 1024
      : isUpload
        ? 6 * 1024 * 1024
        : 200 * 1024;
    const rawContentLength = request.headers.get('content-length');
    const contentLength = rawContentLength ? Number(rawContentLength) : null;
    if (
      (contentLength !== null &&
        (!Number.isSafeInteger(contentLength) || contentLength > maxPayload)) ||
      (contentLength === null &&
        request.method !== 'GET' &&
        request.method !== 'HEAD')
    ) {
      return NextResponse.json(
        { error: 'Request body exceeds limit' },
        { status: 413 }
      );
    }

    const ip = clientIp(request.headers);
    const isRead = request.method === 'GET' || request.method === 'HEAD';
    const limits: [number, number][] = isRead
      ? [[60, 60]]
      : [
          [10, 60],
          [60, 3600],
        ];
    const checks = await Promise.all(
      limits.map(([limit, seconds]) =>
        checkRateLimit(
          `proxy:${ip}:${isRead ? 'read' : 'write'}:${seconds}`,
          limit,
          seconds
        )
      )
    );
    if (checks.some((check) => !check.allowed)) {
      return NextResponse.json(
        { error: 'Too many requests. Please try again later.' },
        { status: 429 }
      );
    }
  }

  let response = NextResponse.next({ request });
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new Error('Supabase environment is incomplete');
  const supabase = createServerClient(url, key, {
    cookies: {
      getAll: () => request.cookies.getAll(),
      setAll(cookiesToSet) {
        for (const { name, value } of cookiesToSet) {
          request.cookies.set(name, value);
        }
        response = NextResponse.next({ request });
        for (const { name, value, options } of cookiesToSet) {
          response.cookies.set(name, value, options);
        }
      },
    },
  });
  await supabase.auth.getUser();
  return response;
}

export const config = {
  matcher: [
    '/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|webp)$).*)',
  ],
};
