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
import { useEffect, useRef, useState } from 'react';

type Member = {
  full_name: string;
  reference_code: string;
  effective_status: 'unpaid' | 'pending' | 'confirmed' | 'rejected';
  fee_amount_vnd: number;
  collection_status?: 'open' | 'closed';
  deadline_at?: string | null;
  rejection_reason?: string | null;
  latest_rejected_submission_id?: string | null;
  resubmission_requested_at?: string | null;
};

type SelectedProof = { file: File; previewUrl: string };

function uploadFormData(
  form: FormData,
  onProgress: (progress: number) => void
): Promise<{ status: number; data: Record<string, unknown> }> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/member-fee/submit');
    xhr.responseType = 'text';
    xhr.upload.onprogress = (event) => {
      if (event.lengthComputable)
        onProgress(Math.min(99, Math.round((event.loaded / event.total) * 100)));
    };
    xhr.onerror = () => reject(new Error('Network error while uploading proof.'));
    xhr.onload = () => {
      let data: Record<string, unknown> = {};
      try {
        data = xhr.responseText ? JSON.parse(xhr.responseText) : {};
      } catch {
        data = { error: 'Unexpected upload response.' };
      }
      resolve({ status: xhr.status, data });
    };
    xhr.send(form);
  });
}

export default function MemberFeeForm({
  collectionStatus,
}: {
  collectionStatus: 'open' | 'closed';
  deadlineAt: string | null;
}) {
  const [email, setEmail] = useState('');
  const [member, setMember] = useState<Member | null>(null);
  const [challengeId, setChallengeId] = useState('');
  const [verificationToken, setVerificationToken] = useState('');
  const [verificationCode, setVerificationCode] = useState('');
  const [devCode, setDevCode] = useState('');
  const [proofs, setProofs] = useState<SelectedProof[]>([]);
  const proofsRef = useRef<SelectedProof[]>([]);
  const fileInputRef = useRef<HTMLInputElement>(null);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [loading, setLoading] = useState(false);
  const [uploadProgress, setUploadProgress] = useState<number | null>(null);

  useEffect(() => {
    const prefilledEmail = new URLSearchParams(window.location.search).get(
      'email'
    );
    if (prefilledEmail) setEmail(prefilledEmail);
  }, []);

  useEffect(() => {
    proofsRef.current = proofs;
  }, [proofs]);
  useEffect(
    () => () => {
      proofsRef.current.forEach((proof) => URL.revokeObjectURL(proof.previewUrl));
    },
    []
  );

  function clearProofs() {
    setProofs((current) => {
      current.forEach((proof) => URL.revokeObjectURL(proof.previewUrl));
      return [];
    });
    if (fileInputRef.current) fileInputRef.current.value = '';
  }

  function addProofs(files: File[]) {
    setError('');
    const remaining = 3 - proofsRef.current.length;
    if (!remaining) {
      setError('You can submit up to three proof images.');
      return;
    }
    const selected = files.slice(0, remaining);
    const invalid = selected.find(
      (file) =>
        file.size === 0 ||
        file.size > 5 * 1024 * 1024 ||
        !['image/jpeg', 'image/png', 'image/webp'].includes(file.type)
    );
    if (invalid) {
      setError('Choose JPG, PNG, or WebP images smaller than 5 MB each.');
      return;
    }
    if (files.length > remaining)
      setMessage(`Only the first ${remaining} image(s) were added; a submission can contain at most three.`);
    setProofs((current) => [
      ...current,
      ...selected.map((file) => ({ file, previewUrl: URL.createObjectURL(file) })),
    ]);
  }

  async function lookup(event: React.FormEvent) {
    event.preventDefault();
    setError('');
    setMessage('');
    setLoading(true);
    setMember(null);
    setChallengeId('');
    setVerificationToken('');
    setVerificationCode('');
    setDevCode('');
    clearProofs();
    try {
      const response = await fetch('/api/member-fee/lookup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email }),
      });
      const data = await response.json();
      if (!response.ok) return setError(data.error ?? 'Lookup failed.');
      setChallengeId(data.challengeId);
      setDevCode(data.devCode ?? '');
      setMessage(data.message);
    } catch {
      setError('We could not start verification. Check your connection and retry.');
    } finally {
      setLoading(false);
    }
  }

  async function verify(event: React.FormEvent) {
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
      if (!response.ok) return setError(data.error ?? 'Verification failed.');
      setVerificationToken(data.verificationToken);
      setMember(data.member);
      setMessage('Email verified. Your payment instructions and status are below.');
    } catch {
      setError('We could not verify the code. Check your connection and retry.');
    } finally {
      setLoading(false);
    }
  }

  async function copyReference() {
    if (!member) return;
    try {
      await navigator.clipboard.writeText(member.reference_code);
      setMessage('Reference code copied. Paste it into your transfer description.');
    } catch {
      setError('Copy is unavailable in this browser. Select and copy the code manually.');
    }
  }

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!member) return;
    setError('');
    setMessage('');
    if (!proofs.length) {
      setError('Choose at least one transfer proof image.');
      return;
    }
    setLoading(true);
    setUploadProgress(0);
    const form = new FormData();
    form.set('challengeId', challengeId);
    form.set('verificationToken', verificationToken);
    form.set('fullName', member.full_name);
    if (member.latest_rejected_submission_id)
      form.set('resubmissionOfSubmissionId', member.latest_rejected_submission_id);
    proofs.forEach((proof) => form.append('proof', proof.file, proof.file.name));
    try {
      const { status, data } = await uploadFormData(form, setUploadProgress);
      if (status < 200 || status >= 300) {
        setError(String(data.error ?? 'The proof could not be submitted. Retry with the same selected images.'));
        return;
      }
      setUploadProgress(100);
      setMessage(
        `Submitted successfully. Your reference code is ${String(data.referenceCode ?? member.reference_code)}. EBMB will compare your proof with the actual bank transaction.`
      );
      setMember({
        ...member,
        effective_status: 'pending',
        rejection_reason: null,
        latest_rejected_submission_id: null,
        resubmission_requested_at: null,
      });
      clearProofs();
    } catch (uploadError) {
      setError(
        uploadError instanceof Error
          ? uploadError.message
          : 'The proof could not be submitted. Retry with the same selected images.'
      );
    } finally {
      setLoading(false);
      setUploadProgress(null);
    }
  }

  const effectiveCollectionStatus = member?.collection_status ?? collectionStatus;

  return (
    <Card className="border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/10 shadow-xl ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
      <CardHeader>
        <CardTitle>Verify and submit proof</CardTitle>
        <CardDescription>
          Use your Oldbies or Newbies email. We will send a one-time code to
          confirm that you own the address.
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-5">
        <form onSubmit={lookup} className="flex flex-col gap-3 sm:flex-row">
          <Input
            type="email"
            required
            autoComplete="email"
            value={email}
            onChange={(event) => setEmail(event.target.value)}
            placeholder="you@example.com"
          />
          <Button className="w-full whitespace-nowrap sm:w-auto" disabled={loading}>
            Look up
          </Button>
        </form>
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
            className="space-y-3 rounded-xl border border-brand-light-yellow/30 bg-brand-light-yellow/10 p-4"
          >
            <div>
              <Label className="block leading-5" htmlFor="verificationCode">
                Verification code
              </Label>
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
                <p className="mt-2 text-muted-foreground text-xs">
                  Local development code: <strong>{devCode}</strong>
                </p>
              )}
            </div>
            <Button disabled={loading} type="submit" className="w-full">
              Verify email
            </Button>
          </form>
        )}
        {member && (
          <div className="space-y-4 rounded-xl border border-brand-light-blue/20 bg-brand-light-blue/5 p-4">
            <div>
              <p className="text-muted-foreground text-sm">Hello</p>
              <p className="font-semibold text-xl">{member.full_name}</p>
              <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-center">
                <code className="min-w-0 break-all rounded-md bg-background px-3 py-2 font-mono text-primary text-sm">
                  {member.reference_code}
                </code>
                <Button type="button" variant="outline" onClick={() => void copyReference()}>
                  Copy reference
                </Button>
              </div>
              <p className="mt-2 text-muted-foreground text-xs">
                Put this reference in your bank transfer description. It is not a
                bank transaction ID.
              </p>
            </div>
            {member.effective_status === 'confirmed' ? (
              <p className="font-medium text-emerald-700 dark:text-emerald-300">
                Your membership fee has been confirmed after EBMB matched the
                uploaded proof with the bank transaction.
              </p>
            ) : member.effective_status === 'pending' ? (
              <p className="font-medium text-amber-700 dark:text-amber-300">
                Your proof is awaiting EBMB&apos;s two-source bank verification.
              </p>
            ) : effectiveCollectionStatus !== 'open' &&
              !(member.effective_status === 'rejected' &&
                member.latest_rejected_submission_id &&
                member.resubmission_requested_at) ? (
              <p className="font-medium text-destructive">
                This collection is closed. EBMB has not requested another proof
                for this submission.
              </p>
            ) : (
              <form onSubmit={submit} className="space-y-4">
                {effectiveCollectionStatus === 'closed' && (
                  <Alert>
                    <AlertDescription>
                      EBMB requested a replacement for your existing submission.
                      This upload will not create a new payment obligation.
                    </AlertDescription>
                  </Alert>
                )}
                {member.effective_status === 'rejected' && (
                  <Alert variant="destructive">
                    <AlertDescription>
                      <strong>Resubmission requested.</strong>{' '}
                      {member.rejection_reason ??
                        'EBMB requested a clearer or corrected transfer proof.'}
                    </AlertDescription>
                  </Alert>
                )}
                <p className="rounded-lg border border-border bg-background/70 p-3 text-sm">
                  Submitting as <strong>{member.full_name}</strong>. Upload the
                  confirmation screen or photo shown by your banking app.
                </p>
                <div className="space-y-2">
                  <Label className="block leading-5" htmlFor="proof">
                    Transfer proof (up to 3 JPG, PNG, or WebP images; 5 MB each)
                  </Label>
                  <Input
                    ref={fileInputRef}
                    id="proof"
                    name="proof"
                    type="file"
                    accept="image/jpeg,image/png,image/webp"
                    multiple
                    onChange={(event) => {
                      addProofs(Array.from(event.target.files ?? []));
                      event.currentTarget.value = '';
                    }}
                  />
                  <p className="text-muted-foreground text-xs">
                    Your phone can choose a screenshot, camera image, or gallery
                    image. You can review or remove every image before upload.
                  </p>
                </div>
                {proofs.length > 0 && (
                  <div className="grid gap-3 sm:grid-cols-2">
                    {proofs.map((proof, index) => (
                      <div
                        key={proof.previewUrl}
                        className="overflow-hidden rounded-xl border border-border bg-background"
                      >
                        <img
                          src={proof.previewUrl}
                          alt={`Selected proof ${index + 1}`}
                          className="h-44 w-full object-cover"
                        />
                        <div className="flex items-center justify-between gap-2 p-3 text-xs">
                          <span className="min-w-0 truncate">{proof.file.name}</span>
                          <Button
                            type="button"
                            size="sm"
                            variant="outline"
                            onClick={() =>
                              setProofs((current) => {
                                const removed = current[index];
                                if (removed) URL.revokeObjectURL(removed.previewUrl);
                                return current.filter((_, itemIndex) => itemIndex !== index);
                              })
                            }
                          >
                            Remove
                          </Button>
                        </div>
                      </div>
                    ))}
                  </div>
                )}
                {uploadProgress !== null && (
                  <div aria-live="polite" className="space-y-2">
                    <p className="text-sm">Uploading proof: {uploadProgress}%</p>
                    <div className="h-2 overflow-hidden rounded-full bg-muted">
                      <div
                        className="h-full rounded-full bg-brand-light-blue transition-all"
                        style={{ width: `${uploadProgress}%` }}
                      />
                    </div>
                  </div>
                )}
                <Button type="submit" disabled={loading} className="w-full">
                  {loading ? 'Uploading proof…' : 'Submit proof for EBMB review'}
                </Button>
              </form>
            )}
          </div>
        )}
      </CardContent>
    </Card>
  );
}
