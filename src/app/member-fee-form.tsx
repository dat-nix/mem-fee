'use client';

import {
  Alert,
  AlertDescription,
  Button,
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
  Input,
  Label,
} from '@/components/ui';
import type { ChangeEvent, FormEvent } from 'react';
import { useState } from 'react';

type Member = {
  full_name: string;
  reference_code: string;
  effective_status: 'unpaid' | 'pending' | 'confirmed' | 'rejected';
  fee_amount_vnd: number;
  collection_status?: 'open' | 'closed';
  rejection_reason?: string | null;
  latest_rejected_submission_id?: string | null;
  resubmission_requested_at?: string | null;
};

const MAX_PROOF_BYTES = 5 * 1024 * 1024;
const PROOF_TYPES = ['image/jpeg', 'image/png', 'image/webp'];

export default function MemberFeeForm({
  collectionStatus,
}: {
  collectionStatus: 'open' | 'closed';
}) {
  const [email, setEmail] = useState('');
  const [member, setMember] = useState<Member | null>(null);
  const [challengeId, setChallengeId] = useState('');
  const [verificationToken, setVerificationToken] = useState('');
  const [verificationCode, setVerificationCode] = useState('');
  const [devCode, setDevCode] = useState('');
  const [proof, setProof] = useState<File | null>(null);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [loading, setLoading] = useState(false);

  function resetMember() {
    setMember(null);
    setChallengeId('');
    setVerificationToken('');
    setVerificationCode('');
    setDevCode('');
    setProof(null);
  }

  function useAnotherEmail() {
    resetMember();
    setEmail('');
    setError('');
    setMessage('');
  }

  async function lookup(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError('');
    setMessage('');
    resetMember();
    setLoading(true);
    try {
      const response = await fetch('/api/member-fee/lookup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email }),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Lookup failed.');
        return;
      }
      setChallengeId(data.challengeId);
      setDevCode(data.devCode ?? '');
      setMessage(data.message);
    } catch {
      setError('We could not start verification. Check your connection and retry.');
    } finally {
      setLoading(false);
    }
  }

  async function verify(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError('');
    setMessage('');
    setLoading(true);
    try {
      const response = await fetch('/api/member-fee/verify', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ challengeId, code: verificationCode }),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Verification failed.');
        return;
      }
      setVerificationToken(data.verificationToken);
      setMember(data.member);
      setMessage('Email verified. Complete the transfer, then upload the receipt below.');
    } catch {
      setError('We could not verify the code. Check your connection and retry.');
    } finally {
      setLoading(false);
    }
  }

  function chooseProof(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0] ?? null;
    event.target.value = '';
    setError('');
    setMessage('');
    if (!file) return;
    if (file.size === 0 || file.size > MAX_PROOF_BYTES || !PROOF_TYPES.includes(file.type)) {
      setProof(null);
      setError('Choose one JPG, PNG, or WebP image smaller than 5 MB.');
      return;
    }
    setProof(file);
  }

  async function copyReference() {
    if (!member) return;
    try {
      await navigator.clipboard.writeText(member.reference_code);
      setMessage('Reference copied. Use it in your bank transfer description.');
    } catch {
      setError('Copy is unavailable. Select and copy the reference manually.');
    }
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!member || !proof) {
      setError('Choose your transfer receipt before submitting.');
      return;
    }

    setError('');
    setMessage('');
    setLoading(true);
    const form = new FormData();
    form.set('challengeId', challengeId);
    form.set('verificationToken', verificationToken);
    form.set('fullName', member.full_name);
    if (member.latest_rejected_submission_id)
      form.set('resubmissionOfSubmissionId', member.latest_rejected_submission_id);
    form.set('proof', proof, proof.name);

    try {
      const response = await fetch('/api/member-fee/submit', {
        method: 'POST',
        body: form,
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'The receipt could not be submitted.');
        return;
      }
      window.location.assign('/thank-you');
    } catch {
      setError('The receipt could not be submitted. Check your connection and retry.');
    } finally {
      setLoading(false);
    }
  }

  const activeCollectionStatus = member?.collection_status ?? collectionStatus;
  const canResubmit = Boolean(
    member?.effective_status === 'rejected' &&
      member.latest_rejected_submission_id &&
      member.resubmission_requested_at
  );
  const collectionClosed = activeCollectionStatus !== 'open' && !canResubmit;

  return (
    <Card>
      <CardHeader>
        <CardTitle>Submit your payment</CardTitle>
        <CardDescription>
          Enter the email you used for your NCT membership. We’ll send you a code
          to confirm it’s you.
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-6">
        <section className="space-y-3">
          <p className="font-semibold text-sm">1. Look up your email</p>
          <form onSubmit={lookup} className="flex flex-col gap-3 sm:flex-row">
            <Input
              type="email"
              required
              autoComplete="email"
              value={email}
              disabled={loading || Boolean(member)}
              onChange={(event) => setEmail(event.target.value)}
              placeholder="s1234567@rmit.edu.vn"
            />
            {member ? (
              <Button
                type="button"
                variant="outline"
                disabled={loading}
                className="w-full shrink-0 whitespace-nowrap sm:w-auto"
                onClick={useAnotherEmail}
              >
                Use another email
              </Button>
            ) : (
              <Button
                type="submit"
                disabled={loading}
                className="w-full shrink-0 whitespace-nowrap sm:w-auto"
              >
                Look up
              </Button>
            )}
          </form>
        </section>

        {error && (
          <Alert variant="destructive" role="alert">
            <AlertDescription>{error}</AlertDescription>
          </Alert>
        )}
        {message && (
          <Alert>
            <AlertDescription>{message}</AlertDescription>
          </Alert>
        )}

        {challengeId && !member && (
          <form
            onSubmit={verify}
            className="space-y-3 rounded-xl border border-brand-light-yellow/40 bg-brand-light-yellow/10 p-4"
          >
            <div className="space-y-2">
              <Label htmlFor="verificationCode">2. Enter the code sent to your email</Label>
              <Input
                id="verificationCode"
                inputMode="numeric"
                autoComplete="one-time-code"
                maxLength={6}
                pattern="[0-9]{6}"
                required
                value={verificationCode}
                onChange={(event) => setVerificationCode(event.target.value)}
                placeholder="123456"
              />
              {devCode && (
                <p className="text-muted-foreground text-xs">
                  Local development code: <strong>{devCode}</strong>
                </p>
              )}
            </div>
            <Button type="submit" disabled={loading} className="w-full">
              Verify email
            </Button>
          </form>
        )}

        {member && (
          <section className="space-y-4 border-t border-border pt-6">
            <p className="font-semibold text-sm">3. Transfer and upload</p>
            <div>
              <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-center">
                <code className="min-w-0 break-all rounded-md bg-muted px-3 py-2 font-mono text-primary text-sm">
                  {member.reference_code}
                </code>
                <Button
                  type="button"
                  variant="outline"
                  className="w-full shrink-0 sm:w-auto"
                  onClick={() => void copyReference()}
                >
                  Copy reference
                </Button>
              </div>
              <p className="mt-2 text-muted-foreground text-xs">
                Put this code in the bank transfer description.
              </p>
            </div>

            {member.effective_status === 'confirmed' ? (
              <p className="font-medium text-emerald-700 dark:text-emerald-300">
                Your member fee is confirmed.
              </p>
            ) : member.effective_status === 'pending' ? (
              <p className="font-medium text-amber-700 dark:text-amber-300">
                Your receipt is waiting for admin review.
              </p>
            ) : collectionClosed ? (
              <p className="font-medium text-destructive">
                This payment collection is closed and no new receipt is requested.
              </p>
            ) : (
              <form onSubmit={submit} className="space-y-4">
                {member.effective_status === 'rejected' && (
                  <Alert variant="destructive">
                    <AlertDescription className="space-y-2">
                      <strong className="block">New receipt requested.</strong>
                      {member.rejection_reason && (
                        <span className="block border-destructive/20 border-t pt-2">
                          {member.rejection_reason}
                        </span>
                      )}
                    </AlertDescription>
                  </Alert>
                )}
                <p className="rounded-lg border border-border bg-muted/40 p-3 text-sm">
                  Transfer <strong>{member.fee_amount_vnd.toLocaleString('vi-VN')} ₫</strong>{' '}
                  to the account shown above, then upload the confirmation image.
                </p>
                <div className="space-y-2">
                  <Label htmlFor="proof">Bank transfer receipt</Label>
                  <Input
                    id="proof"
                    type="file"
                    accept="image/jpeg,image/png,image/webp"
                    className="file:mr-3 file:rounded-md file:border-0 file:bg-primary file:px-3 file:py-2 file:font-medium file:text-primary-foreground file:text-sm"
                    onChange={chooseProof}
                  />
                  <p className="text-muted-foreground text-xs">
                    One JPG, PNG, or WebP image up to 5 MB.
                  </p>
                  {proof && (
                    <p className="rounded-md bg-muted px-3 py-2 text-sm">
                      Selected: <strong>{proof.name}</strong>
                    </p>
                  )}
                </div>
                <Button type="submit" disabled={loading || !proof} className="w-full">
                  {loading ? 'Submitting…' : 'Submit receipt'}
                </Button>
              </form>
            )}
          </section>
        )}
      </CardContent>
    </Card>
  );
}
