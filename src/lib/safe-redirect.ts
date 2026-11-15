export function getSafeInternalPath(
  value: string | null | undefined,
  fallback = '/'
) {
  if (!value?.startsWith('/') || value.startsWith('//')) return fallback;
  if (
    /[\u0000-\u001f\u007f\\]/.test(value) ||
    /%(?:2f|5c)/i.test(value)
  )
    return fallback;
  try {
    const url = new URL(value, 'http://nct-hub.local');
    if (url.origin !== 'http://nct-hub.local') return fallback;
    return `${url.pathname}${url.search}${url.hash}`;
  } catch {
    return fallback;
  }
}
