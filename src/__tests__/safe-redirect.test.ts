import { expect, it } from 'vitest';
import { getSafeInternalPath } from '@/lib/safe-redirect';

it('allows safe local paths and preserves query strings', () => {
  expect(getSafeInternalPath('/admin?tab=settings')).toBe(
    '/admin?tab=settings'
  );
});

it('rejects external, protocol-relative, encoded, and malformed paths', () => {
  expect(getSafeInternalPath('https://example.invalid')).toBe('/');
  expect(getSafeInternalPath('//example.invalid')).toBe('/');
  expect(getSafeInternalPath('/%2f%2fexample.invalid')).toBe('/');
  expect(getSafeInternalPath('/admin%5c..%5cevil')).toBe('/');
  expect(getSafeInternalPath('/admin\u0000')).toBe('/');
  expect(getSafeInternalPath('/\\example.invalid')).toBe('/');
  expect(getSafeInternalPath('not-a-path', '/')).toBe('/');
});
