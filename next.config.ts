import type { NextConfig } from 'next';

// On Netlify, fall back to the deploy's own URL (read-only variables Netlify
// sets during builds) when BASE_URL isn't configured explicitly: the primary
// site URL in production, the unique preview/branch URL otherwise. The
// resolved value is inlined below so server code sees the same origin at
// runtime.
const baseUrl =
  process.env.BASE_URL ||
  (process.env.CONTEXT === 'production'
    ? process.env.URL
    : process.env.DEPLOY_PRIME_URL || process.env.URL);

if (process.env.NODE_ENV === 'production') {
  const missing = [
    'NEXT_PUBLIC_SUPABASE_URL',
    'NEXT_PUBLIC_SUPABASE_ANON_KEY',
  ].filter((name) => !process.env[name]);
  if (!baseUrl) missing.push('BASE_URL');
  if (missing.length) {
    throw new Error(
      `Missing required production build environment variable(s): ${missing.join(', ')}`
    );
  }
}

const supabaseOrigin = process.env.NEXT_PUBLIC_SUPABASE_URL
  ? new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin
  : null;
const supabaseWebSocketOrigin = supabaseOrigin?.replace(/^http/, 'ws');

const nextConfig: NextConfig = {
  ...(baseUrl ? { env: { BASE_URL: baseUrl } } : {}),
  reactStrictMode: true,
  poweredByHeader: false,
  images: {
    // QR images are already served from signed Supabase URLs. Keeping the
    // optimizer disabled prevents the public /_next/image endpoint from
    // becoming a server-side proxy for localhost or arbitrary remote hosts.
    unoptimized: true,
  },
  async headers() {
    const headers = [
      { key: 'X-Content-Type-Options', value: 'nosniff' },
      { key: 'X-Frame-Options', value: 'DENY' },
      {
        key: 'Referrer-Policy',
        value: 'strict-origin-when-cross-origin',
      },
      {
        key: 'Permissions-Policy',
        value: 'camera=(), microphone=(), geolocation=(), browsing-topics=()',
      },
    ];

    if (process.env.NODE_ENV === 'production') {
      const connectSources = [
        "'self'",
        ...(supabaseOrigin ? [supabaseOrigin] : []),
        ...(supabaseWebSocketOrigin ? [supabaseWebSocketOrigin] : []),
      ].join(' ');
      headers.push({
        key: 'Content-Security-Policy',
        value: [
          "default-src 'self'",
          "base-uri 'self'",
          "object-src 'none'",
          "frame-ancestors 'none'",
          "form-action 'self'",
          "script-src 'self' 'unsafe-inline'",
          "style-src 'self' 'unsafe-inline'",
          ("img-src 'self' data: blob: " + (supabaseOrigin ?? '')).trim(),
          "connect-src " + connectSources,
        ].join('; '),
      });
    }

    return [{ source: '/(.*)', headers }];
  },
};

export default nextConfig;
