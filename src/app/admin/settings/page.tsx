import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase';
import {
  memberFeeAdminPath,
  memberFeeLoginPath,
  requireMemberFeeManager,
} from '@/lib/member-fee';
import SettingsClient from './settings-client';

export const dynamic = 'force-dynamic';

export default async function MemberFeeSettingsPage() {
  if (!(await requireMemberFeeManager())) {
    const {
      data: { user },
    } = await (await createClient()).auth.getUser();
    redirect(user ? '/' : memberFeeLoginPath(memberFeeAdminPath('/settings')));
  }
  return <SettingsClient />;
}
