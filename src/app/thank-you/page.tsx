import Link from 'next/link';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui';

export default function ThankYouPage() {
  return (
    <main className="flex min-h-screen items-center justify-center bg-background px-4 py-10 text-foreground">
      <Card className="w-full max-w-md shadow-sm">
        <CardHeader>
          <p className="font-semibold text-brand-light-blue text-sm uppercase tracking-[0.18em]">
            NCT member fee
          </p>
          <CardTitle>Thank you</CardTitle>
          <CardDescription>Receipt submitted for review.</CardDescription>
        </CardHeader>
        <CardContent className="space-y-5">
          <div className="flex h-12 w-12 items-center justify-center rounded-full bg-emerald-100 font-semibold text-emerald-700 text-xl dark:bg-emerald-950 dark:text-emerald-300" aria-hidden="true">
            ✓
          </div>
          <p className="text-muted-foreground text-sm">
            The admin will review the receipt and update your payment status.
          </p>
          <Link
            href="/"
            className="inline-flex min-h-10 w-full items-center justify-center rounded-lg bg-primary px-4 py-2 font-medium text-primary-foreground text-sm transition hover:opacity-90"
          >
            Back to payment page
          </Link>
        </CardContent>
      </Card>
    </main>
  );
}
