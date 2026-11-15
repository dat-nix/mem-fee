import { redirect } from 'next/navigation';
import { createClient } from '@/lib/supabase';
import {
  memberFeeAdminPath,
  memberFeeLoginPath,
  requireMemberFeeManager,
} from '@/lib/member-fee';
import AdminDashboard from './admin-dashboard';

export const dynamic = 'force-dynamic';

export default async function MemberFeeAdminPage() {
  if (!(await requireMemberFeeManager())) {
    const {
      data: { user },
    } = await (await createClient()).auth.getUser();
    redirect(user ? '/' : memberFeeLoginPath(memberFeeAdminPath()));
  }
  return <AdminDashboard />;
}
