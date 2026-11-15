import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from '@/components/ui';
import Image from 'next/image';
import { createAdminClient } from '@/lib/supabase';
import {
  feeDatabase,
  getActiveSemester,
  getMemberFeeQrUrl,
  MEMBER_FEE_BUSINESS_TIME_ZONE,
} from '@/lib/member-fee';
import MemberFeeForm from './member-fee-form';

export const dynamic = 'force-dynamic';

export default async function MemberFeePage() {
  const db = feeDatabase(await createAdminClient());
  let semester = null;
  let semesterLoadFailed = false;
  try {
    semester = await getActiveSemester(db);
  } catch (error) {
    semesterLoadFailed = true;
    console.error('Member fee semester lookup failed', error);
  }
  const qrUrl = semester
    ? await getMemberFeeQrUrl(semester.qr_image_path, semester.id, db)
    : null;
  const deadlineLabel = semester?.deadline_at
    ? new Intl.DateTimeFormat('en-GB', {
        dateStyle: 'medium',
        timeStyle: 'short',
        timeZone: MEMBER_FEE_BUSINESS_TIME_ZONE,
      }).format(new Date(semester.deadline_at))
    : null;
  const deadlinePassed =
    semester?.status === 'open' &&
    semester.deadline_at &&
    new Date(semester.deadline_at).getTime() < Date.now();
  return (
    <main className="relative min-h-screen overflow-hidden bg-background px-4 py-12 text-foreground sm:px-6">
      <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(circle_at_top_right,rgba(74,184,221,0.18),transparent_38%),radial-gradient(circle_at_bottom_left,rgba(251,200,33,0.12),transparent_34%)] dark:opacity-70" />
      <div className="relative mx-auto max-w-5xl">
        <div className="relative mb-10 overflow-hidden rounded-3xl bg-brand-dark-blue px-6 py-8 text-brand-white shadow-2xl shadow-brand-dark-blue/20 sm:px-10 sm:py-10">
          <div className="pointer-events-none absolute -top-24 -right-16 size-64 rounded-full bg-brand-light-blue/25 blur-3xl" />
          <div className="pointer-events-none absolute -bottom-32 -left-12 size-64 rounded-full bg-brand-light-yellow/20 blur-3xl" />
          <div className="relative max-w-2xl">
            <p className="mb-4 inline-flex rounded-full border border-brand-light-yellow/50 bg-brand-light-yellow/10 px-3 py-1 font-semibold text-brand-light-yellow text-sm uppercase tracking-[0.2em]">
              Member fee
            </p>
            <h1 className="font-semibold text-4xl tracking-tight sm:text-6xl">
              Pay your member fee
            </h1>
            <p className="mt-4 text-brand-white/75 text-lg">
              Find your member record, transfer the fee using your reference
              code, and upload your receipt for EBMB to review.
            </p>
            <div className="mt-6 h-1 w-24 rounded-full bg-linear-to-r from-brand-light-yellow to-brand-light-blue" />
          </div>
        </div>
        {semesterLoadFailed ? (
          <Card>
            <CardContent className="p-6">
              We could not load the fee semester. Please check the local
              Supabase services and try again.
            </CardContent>
          </Card>
        ) : !semester ? (
          <Card>
            <CardContent className="p-6">
              There is no active fee semester at the moment.
            </CardContent>
          </Card>
        ) : (
          <div className="grid gap-6 lg:grid-cols-[0.8fr_1.2fr]">
            <Card className="border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/10 shadow-xl ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
              <CardHeader>
                <CardTitle>{semester.name}</CardTitle>
                <CardDescription>Transfer details</CardDescription>
              </CardHeader>
              <CardContent className="space-y-5">
                <div className="font-semibold text-4xl text-brand-light-blue">
                  {semester.fee_amount_vnd.toLocaleString('vi-VN')} ₫
                </div>
                {deadlineLabel && (
                  <div
                    className={`rounded-xl border p-3 text-sm ${
                      deadlinePassed
                        ? 'border-destructive/30 bg-destructive/5 text-destructive'
                        : 'border-brand-light-yellow/30 bg-brand-light-yellow/10'
                    }`}
                  >
                    <p className="font-medium">
                      Payment deadline: {deadlineLabel} (Asia/Ho_Chi_Minh)
                    </p>
                    {deadlinePassed && (
                      <p className="mt-1">
                        The deadline has passed. EBMB can still review submitted proof;
                        contact them if you need help.
                      </p>
                    )}
                  </div>
                )}
                <dl className="space-y-3 text-sm">
                  <Info label="Bank" value={semester.bank_name} />
                  <Info
                    label="Account number"
                    value={semester.bank_account_number}
                  />
                  <Info
                    label="Account holder"
                    value={semester.account_holder}
                  />
                </dl>
                {qrUrl && (
                  <div className="rounded-xl border border-brand-light-blue/20 bg-brand-light-blue/5 p-4">
                    <p className="mb-3 font-medium text-sm">Scan to pay</p>
                    <Image
                      src={qrUrl}
                      alt="Bank transfer QR code"
                      width={320}
                      height={320}
                      unoptimized
                      className="mx-auto max-h-64 rounded-md bg-white p-2"
                    />
                  </div>
                )}
                <p className="rounded-lg border border-primary/20 bg-primary/10 p-3 text-sm">
                  Transfer description: use the <strong>reference code</strong>
                  {' '}shown after lookup.
                </p>
                {semester.status === 'closed' && (
                  <p className="rounded-lg border border-destructive/30 bg-destructive/5 p-3 text-sm text-destructive">
                    This collection is closed. You can still verify your email to
                    view an existing submission, but new proof cannot be submitted.
                  </p>
                )}
              </CardContent>
            </Card>
            <MemberFeeForm
              collectionStatus={semester.status}
              deadlineAt={semester.deadline_at}
            />
          </div>
        )}
      </div>
    </main>
  );
}

function Info({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex justify-between gap-4 border-white/10 border-b pb-2">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="text-right font-medium">{value}</dd>
    </div>
  );
}
