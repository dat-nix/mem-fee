import { redirect } from 'next/navigation';
import { memberFeeLoginPath, requireMemberFeeManager } from '@/lib/member-fee';
import AdminDashboard from './admin-dashboard';

export const dynamic = 'force-dynamic';

export default async function MemberFeeAdminPage() {
  if (!(await requireMemberFeeManager())) redirect(memberFeeLoginPath('/admin'));
  return <AdminDashboard />;
}
