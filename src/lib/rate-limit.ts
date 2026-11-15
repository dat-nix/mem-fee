import { Ratelimit } from '@upstash/ratelimit';
import { Redis } from '@upstash/redis';

const redisUrl = process.env.UPSTASH_REDIS_REST_URL;
const redisToken = process.env.UPSTASH_REDIS_REST_TOKEN;
const redis =
  redisUrl && redisToken ? new Redis({ url: redisUrl, token: redisToken }) : null;
const limiters = new Map<string, Ratelimit>();
const localBuckets = new Map<string, { count: number; until: number }>();

function limiter(limit: number, seconds: number) {
  // The limiter instance is configuration-scoped; the attacker-controlled
  // subject belongs only in .limit(key). Otherwise every new IP/email grows
  // this process-wide map indefinitely.
  const name = limit + ':' + seconds;
  let instance = limiters.get(name);
  if (!instance && redis) {
    instance = new Ratelimit({
      redis,
      limiter: Ratelimit.slidingWindow(
        limit,
        seconds >= 60 ? `${Math.floor(seconds / 60)} m` : `${seconds} s`
      ),
      prefix: 'member-fee-rate-limit',
    });
    limiters.set(name, instance);
  }
  return instance;
}

export async function checkRateLimit(
  key: string,
  limit: number,
  seconds: number
) {
  const activeLimiter = limiter(limit, seconds);
  if (!activeLimiter && process.env.NODE_ENV === 'production') {
    throw new Error('Shared Redis rate limiting is required in production');
  }
  if (activeLimiter) {
    try {
      const result = await activeLimiter.limit(key);
      return {
        allowed: result.success,
        retryAfter: Math.max(1, Math.ceil((result.reset - Date.now()) / 1000)),
      };
    } catch {
      if (process.env.NODE_ENV === 'production') {
        throw new Error('Shared Redis rate limiting is unavailable');
      }
      // Redis is defense-in-depth. If it is temporarily unavailable, retain
      // a bounded local limit instead of silently disabling throttling.
    }
  }

  const now = Date.now();
  if (localBuckets.size > 10_000) {
    for (const [bucketKey, bucketValue] of localBuckets) {
      if (bucketValue.until <= now) localBuckets.delete(bucketKey);
    }
  }
  const bucket = localBuckets.get(key);
  if (!bucket || bucket.until <= now) {
    localBuckets.set(key, { count: 1, until: now + seconds * 1000 });
    return { allowed: true, retryAfter: 0 };
  }
  bucket.count += 1;
  return {
    allowed: bucket.count <= limit,
    retryAfter: Math.max(1, Math.ceil((bucket.until - now) / 1000)),
  };
}

export function clientIp(headers: Headers) {
  // These headers are safe only when the public edge overwrites them. The
  // deployment contract must therefore set TRUST_PROXY_HEADERS=true only
  // behind that edge; direct deployments use a non-shared fallback so one
  // spoofed request cannot lock out every visitor.
  if (process.env.TRUST_PROXY_HEADERS === 'true') {
    const realIp = headers.get('x-real-ip')?.trim();
    if (realIp) return realIp.slice(0, 128);
    const forwardedFor = headers.get('x-forwarded-for');
    if (forwardedFor) {
      const first = forwardedFor.split(',')[0]?.trim();
      if (first) return first.slice(0, 128);
    }
  }
  const userAgent = headers.get('user-agent')?.trim().slice(0, 160) ?? '';
  const language = headers.get('accept-language')?.trim().slice(0, 80) ?? '';
  return 'direct:' + userAgent + ':' + language;
}
