'use client';

import { Button, Card, CardContent, CardDescription, CardHeader, CardTitle, Input, Label } from '@/components/ui';
import { createBrowserSupabaseClient } from '@/lib/supabase-browser';
import { useSearchParams } from 'next/navigation';
import { Suspense, useEffect, useRef, useState } from 'react';
import { getSafeInternalPath } from '@/lib/safe-redirect';

function friendlyLoginError(message: string) {
  const normalized = message.toLowerCase();
  if (normalized.includes('rate') || normalized.includes('too many'))
    return 'Too many sign-in emails were requested. Wait a few minutes and try again.';
  if (normalized.includes('not found') || normalized.includes('user'))
    return 'This email is not set up for admin access.';
  return 'Could not send the sign-in link. Check the email and try again.';
}

function LoginForm() {
  const params = useSearchParams();
  const [email, setEmail] = useState('');
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const handledCode = useRef<string | null>(null);

  useEffect(() => {
    const code = params.get('code');
    if (!code) {
      if (params.get('error')) {
        setError(
          params.get('error_code') === 'otp_expired'
            ? 'This sign-in link has expired. Request a new one.'
            : 'This sign-in link is invalid. Request a new one.'
        );
        setMessage('');
      }
      return;
    }
    if (handledCode.current === code) return;
    handledCode.current = code;
    setBusy(true);
    const supabase = createBrowserSupabaseClient();
    void supabase.auth.exchangeCodeForSession(code).then(async ({ data, error }) => {
      const session =
        data.session ?? (await supabase.auth.getSession()).data.session;
      if (error && !session) {
        setError('This sign-in link is invalid or has expired.');
        setBusy(false);
        return;
      }
      if (!session) {
        setError('This sign-in link is invalid or has expired.');
        setBusy(false);
        return;
      }
      window.location.replace(
        getSafeInternalPath(params.get('nextUrl'), '/admin')
      );
    }).catch(() => {
      setError('This sign-in link is invalid or has expired.');
      setBusy(false);
    });
  }, [params]);

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError('');
    setMessage('');
    const supabase = createBrowserSupabaseClient();
    const nextPath = getSafeInternalPath(params.get('nextUrl'), '/admin');
    const { error: authError } = await supabase.auth.signInWithOtp({
      email,
      options: {
        shouldCreateUser: false,
        emailRedirectTo: `${window.location.origin}/login?nextUrl=${encodeURIComponent(nextPath)}`,
      },
    });
    if (authError) setError(friendlyLoginError(authError.message));
    else {
      setSent(true);
      setMessage('Check your email for a secure sign-in link.');
    }
    setBusy(false);
  }

  return (
    <main className="flex min-h-screen items-center justify-center bg-background px-4 py-10 text-foreground">
      <Card className="w-full max-w-md">
        <CardHeader>
          <p className="text-sm font-semibold uppercase tracking-[0.18em] text-muted-foreground">
            NCT Member Fee
          </p>
          <CardTitle>
            {sent ? 'Check your email' : 'Admin sign in'}
          </CardTitle>
          <CardDescription>
            {sent ? 'Use the link in the email to continue.' : 'Admin access only.'}
          </CardDescription>
        </CardHeader>
        <CardContent>
          <form className="space-y-4" onSubmit={submit}>
            <div className="space-y-2">
              <Label htmlFor="email">Email</Label>
              <Input
                id="email"
                type="email"
                required
                autoComplete="email"
                value={email}
                onChange={(event) => setEmail(event.target.value)}
              />
            </div>
            {message && <p className="text-muted-foreground text-sm">{message}</p>}
            {error && (
              <p role="alert" className="text-destructive text-sm">
                {error}
              </p>
            )}
            <Button className="w-full" disabled={busy} type="submit">
              {busy
                ? 'Please wait…'
                : sent
                  ? 'Send another link'
                  : 'Send sign-in link'}
            </Button>
          </form>
        </CardContent>
      </Card>
    </main>
  );
}

export default function LoginPage() {
  return (
    <Suspense>
      <LoginForm />
    </Suspense>
  );
}
