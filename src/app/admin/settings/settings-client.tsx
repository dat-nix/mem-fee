'use client';

import {
  Alert,
  AlertDescription,
  Button,
  Card,
  CardContent,
  CardHeader,
  CardTitle,
  Input,
  Label,
} from '@/components/ui';
import { createBrowserSupabaseClient } from '@/lib/supabase-browser';
import { useCallback, useEffect, useState } from 'react';

type Semester = {
  id: string;
  name: string;
  fee_amount_vnd: number;
  bank_name: string;
  bank_account_number: string;
  account_holder: string;
  qr_image_path: string | null;
  start_date: string;
  deadline_at: string | null;
  reference_prefix: string;
  status: 'draft' | 'open' | 'closed';
  is_active: boolean;
  reopen_reason: string | null;
};

const empty = {
  name: '',
  feeAmountVnd: 120000,
  bankName: '',
  bankAccountNumber: '',
  accountHolder: '',
  startDate: '',
  deadlineAt: '',
  referencePrefix: 'NCT',
};

function toBusinessDateTimeInput(value: string | null) {
  if (!value) return '';
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Ho_Chi_Minh',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(new Date(value));
  const get = (type: string) => parts.find((part) => part.type === type)?.value;
  return `${get('year')}-${get('month')}-${get('day')}T${get('hour')}:${get('minute')}`;
}

const lifecycleLabel: Record<Semester['status'], string> = {
  draft: 'Draft',
  open: 'Open',
  closed: 'Closed',
};

export default function SettingsClient() {
  const [semesters, setSemesters] = useState<Semester[]>([]);
  const [form, setForm] = useState(empty);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [editingId, setEditingId] = useState<string | null>(null);
  const [qrFile, setQrFile] = useState<File | null>(null);
  const [busy, setBusy] = useState(false);
  const [reopenId, setReopenId] = useState<string | null>(null);
  const [reopenReason, setReopenReason] = useState('');

  const load = useCallback(async () => {
    const response = await fetch('/api/member-fee/admin/semesters');
    const data = await response.json();
    if (response.ok) setSemesters(data.semesters);
    else setError(data.error);
  }, []);
  useEffect(() => {
    void load();
  }, [load]);

  function update(key: keyof typeof empty, value: string | number) {
    setForm((previous) => ({ ...previous, [key]: value }));
  }

  async function save(event: React.FormEvent) {
    event.preventDefault();
    setError('');
    setMessage('');
    setBusy(true);
    try {
      const response = await fetch('/api/member-fee/admin/semesters', {
        method: editingId ? 'PATCH' : 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(editingId ? { ...form, id: editingId } : form),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not save collection.');
        return;
      }
      const semesterId = editingId ?? data.semester?.id;
      if (qrFile && semesterId) {
        const qrForm = new FormData();
        qrForm.append('semesterId', semesterId);
        qrForm.append('file', qrFile);
        const qrResponse = await fetch('/api/member-fee/admin/qr', {
          method: 'POST',
          body: qrForm,
        });
        if (!qrResponse.ok) {
          setError((await qrResponse.json()).error ?? 'Collection saved, but QR upload failed.');
          return;
        }
      }
      setMessage(editingId ? 'Draft collection updated.' : 'Draft collection created.');
      setForm(empty);
      setEditingId(null);
      setQrFile(null);
      await load();
    } catch {
      setError('Could not save collection. Check your connection and retry.');
    } finally {
      setBusy(false);
    }
  }

  async function transition(
    id: string,
    action: 'open' | 'close' | 'reopen',
    reason = ''
  ) {
    setBusy(true);
    setError('');
    setMessage('');
    try {
      const response = await fetch('/api/member-fee/admin/semesters', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id, action, reason }),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not change collection lifecycle.');
        return;
      }
      setMessage(
        action === 'open'
          ? 'Collection opened. Financial settings and roster are now locked.'
          : action === 'close'
            ? 'Collection closed. Existing submissions remain reviewable.'
            : 'Collection reopened and the reason was recorded.'
      );
      setReopenId(null);
      setReopenReason('');
      await load();
    } catch {
      setError('Could not change collection lifecycle. Check your connection and retry.');
    } finally {
      setBusy(false);
    }
  }

  function edit(semester: Semester) {
    if (semester.status !== 'draft') {
      setError('Only draft collections can be edited. Create a new draft for changed bank or fee details.');
      return;
    }
    setEditingId(semester.id);
    setForm({
      name: semester.name,
      feeAmountVnd: semester.fee_amount_vnd,
      bankName: semester.bank_name,
      bankAccountNumber: semester.bank_account_number,
      accountHolder: semester.account_holder,
      startDate: semester.start_date,
      deadlineAt: toBusinessDateTimeInput(semester.deadline_at),
      referencePrefix: semester.reference_prefix,
    });
    setQrFile(null);
  }

  async function signOut() {
    await createBrowserSupabaseClient().auth.signOut();
    window.location.assign('/login');
  }

  return (
    <main className="relative min-h-screen overflow-hidden bg-background px-4 py-8 text-foreground sm:px-8">
      <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(circle_at_top_right,rgba(74,184,221,0.16),transparent_36%),radial-gradient(circle_at_bottom_left,rgba(251,200,33,0.1),transparent_32%)] dark:opacity-70" />
      <div className="relative mx-auto max-w-6xl">
        <div className="mb-6 flex flex-wrap justify-end gap-2">
          <a href="/admin">
            <Button variant="outline">Back to dashboard</Button>
          </a>
          <Button variant="outline" onClick={() => void signOut()}>
            Sign out
          </Button>
        </div>
        <div className="grid gap-6 lg:grid-cols-[0.8fr_1.2fr]">
          <Card className="border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/10 shadow-xl ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
            <CardHeader>
              <CardTitle>
                {editingId ? 'Edit draft collection' : 'Create draft collection'}
              </CardTitle>
              <p className="text-muted-foreground text-sm">
                Review the financial settings and roster while the collection is
                draft. Opening locks these fields to preserve accounting history.
              </p>
            </CardHeader>
            <CardContent>
              <form onSubmit={save} className="space-y-5">
                {[
                  ['name', 'Collection name', 'text'],
                  ['bankName', 'Bank', 'text'],
                  ['bankAccountNumber', 'Account number', 'text'],
                  ['accountHolder', 'Account holder', 'text'],
                  ['startDate', 'Start date', 'date'],
                  ['deadlineAt', 'Payment deadline (Asia/Ho_Chi_Minh)', 'datetime-local'],
                  ['referencePrefix', 'Reference prefix', 'text'],
                ].map(([key, label, type]) => (
                  <div key={key} className="space-y-2">
                    <Label className="block leading-5" htmlFor={key}>
                      {label}
                    </Label>
                    <Input
                      id={key}
                      type={type}
                      required
                      value={String(form[key as keyof typeof form])}
                      onChange={(event) => update(key as keyof typeof empty, event.target.value)}
                    />
                  </div>
                ))}
                <div className="space-y-2">
                  <Label className="block leading-5" htmlFor="feeAmountVnd">
                    Fee (VND)
                  </Label>
                  <Input
                    id="feeAmountVnd"
                    type="number"
                    min="1"
                    required
                    value={form.feeAmountVnd}
                    onChange={(event) => update('feeAmountVnd', Number(event.target.value))}
                  />
                </div>
                <div className="space-y-2">
                  <Label className="block leading-5" htmlFor="qrFile">
                    Payment QR image (optional)
                  </Label>
                  <Input
                    id="qrFile"
                    type="file"
                    accept="image/jpeg,image/png,image/webp"
                    onChange={(event) => setQrFile(event.target.files?.[0] ?? null)}
                  />
                  <p className="text-muted-foreground text-xs">
                    QR images stay private and are displayed through short-lived
                    signed URLs. They cannot be changed after opening.
                  </p>
                </div>
                <div className="flex flex-wrap gap-2">
                  <Button type="submit" disabled={busy}>
                    {editingId ? 'Save draft changes' : 'Create draft'}
                  </Button>
                  {editingId && (
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => {
                        setEditingId(null);
                        setForm(empty);
                        setQrFile(null);
                      }}
                    >
                      Cancel
                    </Button>
                  )}
                </div>
              </form>
              {error && (
                <Alert className="mt-4" variant="destructive">
                  <AlertDescription>{error}</AlertDescription>
                </Alert>
              )}
              {message && (
                <Alert className="mt-4">
                  <AlertDescription>{message}</AlertDescription>
                </Alert>
              )}
            </CardContent>
          </Card>
          <Card className="border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/10 shadow-xl ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
            <CardHeader>
              <CardTitle>Collection lifecycle</CardTitle>
              <p className="text-muted-foreground text-sm">
                Draft → open → closed. The deadline informs members and reminders;
                it never closes a collection automatically.
              </p>
            </CardHeader>
            <CardContent className="space-y-3">
              {semesters.map((semester) => (
                <div
                  key={semester.id}
                  className="rounded-xl border border-border p-4"
                >
                  <div className="flex flex-col justify-between gap-3 sm:flex-row sm:items-start">
                    <div>
                      <div className="flex flex-wrap items-center gap-2">
                        <p className="font-medium">{semester.name}</p>
                        <span className="rounded-full bg-muted px-2 py-1 text-xs font-medium">
                          {lifecycleLabel[semester.status]}
                        </span>
                        {semester.is_active && (
                          <span className="rounded-full bg-emerald-100 px-2 py-1 text-emerald-700 text-xs font-medium dark:bg-emerald-950 dark:text-emerald-300">
                            Current member portal collection
                          </span>
                        )}
                      </div>
                      <p className="mt-1 text-muted-foreground text-sm">
                        {semester.start_date} · deadline{' '}
                        {toBusinessDateTimeInput(semester.deadline_at).replace('T', ' ')} ·{' '}
                        {semester.fee_amount_vnd.toLocaleString('vi-VN')} ₫ ·{' '}
                        {semester.reference_prefix}
                      </p>
                      {semester.reopen_reason && (
                        <p className="mt-2 text-muted-foreground text-xs">
                          Latest reopen reason: {semester.reopen_reason}
                        </p>
                      )}
                    </div>
                    <div className="flex flex-wrap gap-2">
                      <Button
                        size="sm"
                        variant="outline"
                        disabled={busy || semester.status !== 'draft'}
                        onClick={() => edit(semester)}
                      >
                        Edit draft
                      </Button>
                      {semester.status === 'draft' && (
                        <Button
                          size="sm"
                          disabled={busy}
                          onClick={() => void transition(semester.id, 'open')}
                        >
                          Open collection
                        </Button>
                      )}
                      {semester.status === 'open' && (
                        <Button
                          size="sm"
                          variant="destructive"
                          disabled={busy}
                          onClick={() => void transition(semester.id, 'close')}
                        >
                          Close collection
                        </Button>
                      )}
                      {semester.status === 'closed' && (
                        <Button
                          size="sm"
                          variant="outline"
                          disabled={busy}
                          onClick={() => {
                            setReopenId(semester.id);
                            setReopenReason('');
                          }}
                        >
                          Reopen
                        </Button>
                      )}
                    </div>
                  </div>
                  {reopenId === semester.id && (
                    <div className="mt-4 space-y-2 rounded-lg border border-brand-light-yellow/40 bg-brand-light-yellow/10 p-3">
                      <Label htmlFor={`reopen-${semester.id}`}>
                        Why is this closed collection being reopened?
                      </Label>
                      <textarea
                        id={`reopen-${semester.id}`}
                        className="min-h-24 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring"
                        maxLength={2000}
                        value={reopenReason}
                        onChange={(event) => setReopenReason(event.target.value)}
                      />
                      <div className="flex gap-2">
                        <Button
                          size="sm"
                          disabled={busy || !reopenReason.trim()}
                          onClick={() =>
                            void transition(semester.id, 'reopen', reopenReason)
                          }
                        >
                          Record reason and reopen
                        </Button>
                        <Button
                          size="sm"
                          variant="outline"
                          onClick={() => setReopenId(null)}
                        >
                          Cancel
                        </Button>
                      </div>
                    </div>
                  )}
                </div>
              ))}
              {!semesters.length && (
                <p className="text-muted-foreground text-sm">
                  Create a draft collection to begin configuration.
                </p>
              )}
            </CardContent>
          </Card>
        </div>
      </div>
    </main>
  );
}
