import {
  Card,
  CardContent,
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
    <main className="min-h-screen bg-background px-4 py-8 text-foreground sm:px-6 sm:py-12">
      <div className="mx-auto max-w-5xl">
        <header className="mb-8 max-w-2xl">
          <p className="font-semibold text-brand-light-blue text-sm uppercase tracking-[0.18em]">
            NCT member fee
          </p>
          <h1 className="mt-2 font-semibold text-4xl tracking-tight sm:text-5xl">
            Pay your member fee
          </h1>
        </header>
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
          <div className="grid items-start gap-6 lg:grid-cols-[0.85fr_1.15fr]">
            <Card>
              <CardHeader>
                <CardTitle>Transfer details</CardTitle>
              </CardHeader>
              <CardContent className="space-y-5">
                <div className="font-semibold text-3xl text-brand-dark-blue">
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
                      Payment deadline: {deadlineLabel}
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
                  <div className="rounded-xl border border-border bg-muted/30 p-5">
                    <p className="mb-3 font-medium text-sm">Scan to pay</p>
                    <Image
                      src={qrUrl}
                      alt="Bank transfer QR code"
                      width={320}
                      height={320}
                      loading="eager"
                      unoptimized
                      className="mx-auto h-auto max-h-80 w-full max-w-80 rounded-md bg-white p-2"
                    />
                    <a
                      href="/api/member-fee/qr"
                      download="nct-member-fee-qr"
                      className="mt-4 inline-flex min-h-10 w-full items-center justify-center rounded-lg border border-input bg-background px-4 py-2 font-medium text-foreground text-sm transition hover:bg-muted"
                    >
                      Download QR code
                    </a>
                  </div>
                )}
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
            />
          </div>
        )}
      </div>
    </main>
  );
}

function Info({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex justify-between gap-4 border-border border-b pb-2">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="min-w-0 break-words text-right font-medium">{value}</dd>
    </div>
  );
}
