import { expect, it } from 'vitest';
import { memberFeeAdminPath, memberFeeLoginPath } from '@/lib/member-fee';

it('builds standalone admin and login paths', () => {
  const adminPath = memberFeeAdminPath('/settings');

  expect(adminPath).toBe('/admin/settings');
  expect(memberFeeLoginPath(adminPath)).toBe(
    '/login?nextUrl=%2Fadmin%2Fsettings'
  );
});
