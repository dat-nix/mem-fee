'use client';

import {
  Alert,
  AlertDescription,
  Badge,
  Button,
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
  Input,
  Label,
} from '@/components/ui';
import { createBrowserSupabaseClient } from '@/lib/supabase-browser';
import type { FormEvent } from 'react';
import { useCallback, useEffect, useState } from 'react';

type BankTransaction = {
  id: string;
  receiving_bank_name: string | null;
  receiving_account_identity: string | null;
  bank_transaction_reference: string | null;
  statement_locator: string | null;
  statement_period_start: string | null;
  statement_period_end: string | null;
  transaction_occurred_at: string;
  received_amount_vnd: number;
  transfer_description: string;
  counterparty_information: string | null;
  admin_note: string | null;
  fallback_attested: boolean;
  verification_state: 'awaiting_secondary_review' | 'verified' | 'rejected';
};

type Submission = {
  id: string;
  status: 'pending' | 'confirmed' | 'rejected';
  submitted_at: string;
  confirmed_at: string | null;
  reopened_at: string | null;
  reopen_reason: string | null;
  rejected_at: string | null;
  rejection_reason: string | null;
  fee_amount_vnd_snapshot: number;
  received_amount_vnd: number | null;
  member_fee_submission_proofs: { id: string; position: number }[];
  member_fee_bank_transactions: BankTransaction[];
};

type MemberRow = {
  id: string;
  full_name: string;
  oldbies_email: string | null;
  newbies_email: string | null;
  reference_code: string;
  effective_status: 'unpaid' | 'pending' | 'confirmed' | 'rejected';
  member_fee_submissions: Submission[];
};

type Semester = {
  id: string;
  name: string;
  fee_amount_vnd: number;
  bank_name: string;
  bank_account_number: string;
  deadline_at: string | null;
  status: 'draft' | 'open' | 'closed';
};

type ReviewMode = 'confirm' | 'reconfirm' | 'reject' | 'reopen' | 'second-review';
type ReviewState = {
  row: MemberRow;
  submission: Submission;
  mode: ReviewMode;
  proofs: { id: string; position: number; url: string }[];
};

type ReviewForm = {
  bankTransactionReference: string;
  statementLocator: string;
  statementPeriodStart: string;
  statementPeriodEnd: string;
  transactionOccurredAt: string;
  receivedAmountVnd: string;
  transferDescription: string;
  counterpartyInformation: string;
  adminNote: string;
  bankComparisonConfirmed: boolean;
  fallbackAttested: boolean;
  reason: string;
};

type ImportPreview = {
  rowCount: number;
  validCount: number;
  invalidCount: number;
  canImport: boolean;
  importToken: string | null;
  rowErrors: { sourceRow: number; csvIdentifier?: string; errors: string[] }[];
};

const labels: Record<MemberRow['effective_status'], string> = {
  unpaid: 'Unpaid',
  pending: 'Pending review',
  confirmed: 'Confirmed',
  rejected: 'Receipt rejected',
};

function latestSubmission(row: MemberRow) {
  return [...(row.member_fee_submissions ?? [])].sort((a, b) =>
    b.submitted_at.localeCompare(a.submitted_at)
  )[0];
}

function formatVnd(value: number | null | undefined) {
  return `${Number(value ?? 0).toLocaleString('vi-VN')} ₫`;
}

function formatDate(value: string | null | undefined) {
  if (!value) return '—';
  return new Intl.DateTimeFormat('en-GB', {
    dateStyle: 'medium',
    timeStyle: 'short',
    timeZone: 'Asia/Ho_Chi_Minh',
  }).format(new Date(value));
}

function businessNowInput() {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Ho_Chi_Minh',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(new Date());
  const get = (type: string) => parts.find((part) => part.type === type)?.value;
  return `${get('year')}-${get('month')}-${get('day')}T${get('hour')}:${get('minute')}`;
}

function businessDateTimeInput(value: string | null | undefined) {
  if (!value) return businessNowInput();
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

function emptyReviewForm(): ReviewForm {
  return {
    bankTransactionReference: '',
    statementLocator: '',
    statementPeriodStart: '',
    statementPeriodEnd: '',
    transactionOccurredAt: businessNowInput(),
    receivedAmountVnd: '',
    transferDescription: '',
    counterpartyInformation: '',
    adminNote: '',
    bankComparisonConfirmed: false,
    fallbackAttested: false,
    reason: '',
  };
}

export default function AdminDashboard() {
  const [rows, setRows] = useState<MemberRow[]>([]);
  const [semesters, setSemesters] = useState<Semester[]>([]);
  const [semester, setSemester] = useState<Semester | null>(null);
  const [selectedSemesterId, setSelectedSemesterId] = useState('');
  const [selectedFile, setSelectedFile] = useState<File | null>(null);
  const [importPreview, setImportPreview] = useState<ImportPreview | null>(null);
  const [importBusy, setImportBusy] = useState(false);
  const [importMessage, setImportMessage] = useState('');
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [query, setQuery] = useState('');
  const [statusFilter, setStatusFilter] = useState('');
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [review, setReview] = useState<ReviewState | null>(null);
  const [reviewForm, setReviewForm] = useState<ReviewForm>(emptyReviewForm);
  const [busy, setBusy] = useState(false);

  const loadCollections = useCallback(async () => {
    const response = await fetch('/api/member-fee/admin/semesters');
    const data = await response.json();
    if (response.ok) setSemesters(data.semesters ?? []);
    else setError(data.error ?? 'Unable to load collections.');
  }, []);

  const load = useCallback(async (signal?: AbortSignal) => {
    const params = new URLSearchParams();
    if (selectedSemesterId) params.set('semesterId', selectedSemesterId);
    const searchQuery = query.trim();
    if (searchQuery) params.set('q', searchQuery);
    if (statusFilter) params.set('status', statusFilter);
    try {
      const response = await fetch(`/api/member-fee/admin?${params.toString()}`, { signal });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Unable to load the dashboard.');
        return;
      }
      setError('');
      setRows(data.members ?? []);
      setSemester(data.semester ?? null);
      setSelectedSemesterId((current) => current || data.semester?.id || '');
      setCounts(data.counts ?? {});
    } catch (caught) {
      if (caught instanceof DOMException && caught.name === 'AbortError') return;
      setError('Unable to load the dashboard. Check your connection and retry.');
    }
  }, [query, selectedSemesterId, statusFilter]);

  useEffect(() => {
    void loadCollections();
  }, [loadCollections]);

  useEffect(() => {
    const controller = new AbortController();
    void load(controller.signal);
    return () => controller.abort();
  }, [load]);

  const canImport = semester?.status === 'draft';
  const exportHref = semester
    ? `/api/member-fee/admin/export?semesterId=${encodeURIComponent(semester.id)}`
    : '/api/member-fee/admin/export';

  async function previewRoster() {
    if (!selectedFile || !semester || !canImport) return;
    setImportBusy(true);
    setImportPreview(null);
    setError('');
    setImportMessage('');
    const form = new FormData();
    form.append('file', selectedFile);
    form.append('semesterId', semester.id);
    try {
      const response = await fetch('/api/member-fee/admin/import', {
        method: 'POST',
        headers: { 'x-member-fee-preview': 'true' },
        body: form,
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Roster preview failed.');
        return;
      }
      setImportPreview(data);
    } catch {
      setError('Roster preview failed. Check your connection and retry.');
    } finally {
      setImportBusy(false);
    }
  }

  async function confirmRosterImport() {
    if (!semester || !importPreview?.canImport || !importPreview.importToken || !canImport)
      return;
    setImportBusy(true);
    setError('');
    const form = new FormData();
    form.append('importToken', importPreview.importToken);
    try {
      const response = await fetch('/api/member-fee/admin/import', {
        method: 'POST',
        body: form,
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Roster import failed.');
        return;
      }
      setImportMessage(`${data.imported ?? importPreview.validCount} member(s) imported.`);
      setImportPreview(null);
      setSelectedFile(null);
      await loadCollections();
      await load();
    } catch {
      setError('Roster import failed. Check your connection and retry.');
    } finally {
      setImportBusy(false);
    }
  }

  async function openReview(row: MemberRow, submission: Submission, mode: ReviewMode) {
    setError('');
    setBusy(true);
    try {
      const response = await fetch(`/api/member-fee/admin/proofs/${submission.id}`);
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not load the receipt.');
        return;
      }
      setReview({ row, submission, mode, proofs: data.proofs ?? [] });
      const transaction = submission.member_fee_bank_transactions[0];
      setReviewForm({
        ...emptyReviewForm(),
        bankTransactionReference: transaction?.bank_transaction_reference ?? '',
        statementLocator: transaction?.statement_locator ?? '',
        statementPeriodStart: transaction?.statement_period_start ?? '',
        statementPeriodEnd: transaction?.statement_period_end ?? '',
        transactionOccurredAt: businessDateTimeInput(transaction?.transaction_occurred_at),
        receivedAmountVnd: String(
          transaction?.received_amount_vnd ?? submission.fee_amount_vnd_snapshot
        ),
        transferDescription: transaction?.transfer_description ?? '',
        counterpartyInformation: transaction?.counterparty_information ?? '',
        adminNote: transaction?.admin_note ?? '',
        fallbackAttested: transaction?.fallback_attested ?? false,
      });
    } catch {
      setError('Could not load the receipt. Check your connection and retry.');
    } finally {
      setBusy(false);
    }
  }

  async function submitReview(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!review) return;
    setBusy(true);
    setError('');

    const body =
      review.mode === 'confirm' || review.mode === 'reconfirm'
        ? {
            submissionId: review.submission.id,
            action: review.mode,
            bankTransactionReference: reviewForm.bankTransactionReference,
            statementLocator: reviewForm.statementLocator,
            statementPeriodStart: reviewForm.statementPeriodStart,
            statementPeriodEnd: reviewForm.statementPeriodEnd,
            transactionOccurredAt: reviewForm.transactionOccurredAt,
            receivedAmountVnd: Number(reviewForm.receivedAmountVnd),
            transferDescription: reviewForm.transferDescription,
            counterpartyInformation: reviewForm.counterpartyInformation,
            adminNote: reviewForm.adminNote,
            bankComparisonConfirmed: reviewForm.bankComparisonConfirmed,
            fallbackAttested: reviewForm.fallbackAttested,
          }
        : review.mode === 'second-review'
          ? {
              submissionId: review.submission.id,
              action: 'finalize_fallback',
              bankComparisonConfirmed: reviewForm.bankComparisonConfirmed,
            }
          : review.mode === 'reopen'
            ? {
                submissionId: review.submission.id,
                action: 'reopen',
                reason: reviewForm.reason,
              }
          : {
              submissionId: review.submission.id,
              action: 'reject',
              reason: reviewForm.reason,
            };

    try {
      const response = await fetch('/api/member-fee/admin', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not update this payment.');
        return;
      }
      setReview(null);
      setMessage(
        review.mode === 'confirm'
          ? data.awaitingSecondaryReview
            ? 'Transaction recorded and waiting for a second admin review.'
            : 'Payment confirmed.'
          : review.mode === 'reconfirm'
            ? data.awaitingSecondaryReview
              ? 'Updated transaction recorded and waiting for a second admin review.'
              : 'Payment confirmed again.'
          : review.mode === 'reopen'
            ? 'Payment reopened for review.'
          : review.mode === 'second-review'
            ? 'Payment confirmed after the second review.'
            : 'Receipt rejected and a replacement was requested.'
      );
      await load();
    } catch {
      setError('Could not update this payment. Check your connection and retry.');
    } finally {
      setBusy(false);
    }
  }

  async function signOut() {
    await createBrowserSupabaseClient().auth.signOut();
    window.location.assign('/login');
  }

  return (
    <main className="min-h-screen bg-background px-4 py-6 text-foreground sm:px-8 sm:py-10">
      <div className="mx-auto max-w-6xl">
        <header className="mb-6 rounded-2xl bg-brand-dark-blue p-5 text-brand-white shadow-sm sm:p-6">
          <div className="flex flex-col gap-5 lg:flex-row lg:items-center lg:justify-between">
            <div className="space-y-1">
              <p className="font-semibold text-brand-light-yellow text-sm uppercase tracking-[0.18em]">
                NCT member fee
              </p>
              <h1 className="font-semibold text-3xl tracking-tight">Admin dashboard</h1>
            </div>
            <div className="flex flex-wrap gap-2 lg:justify-end">
              <Button
                type="button"
                variant="inverse"
                onClick={() => window.location.assign('/admin/settings')}
              >
                Collections
              </Button>
              <a
                href={exportHref}
                download
                className="inline-flex min-h-10 items-center justify-center rounded-lg border border-brand-light-yellow/50 bg-brand-light-yellow px-4 py-2 font-medium text-brand-dark-blue text-sm transition hover:bg-brand-light-yellow/90"
              >
                Export for Excel
              </a>
              <Button type="button" variant="inverse" onClick={() => void signOut()}>
                Sign out
              </Button>
            </div>
          </div>
          <div className="mt-6 border-brand-white/15 border-t pt-5">
            <label className="min-w-0 text-sm">
              <span className="mb-1.5 block font-medium text-brand-white/70">Collection</span>
              <select
                className="min-h-11 w-full rounded-xl border border-brand-white/30 bg-brand-white px-3 text-foreground shadow-sm outline-none focus:ring-2 focus:ring-brand-light-blue"
                value={selectedSemesterId}
                onChange={(event) => {
                  setSelectedSemesterId(event.target.value);
                  setStatusFilter('');
                  setImportPreview(null);
                  setSelectedFile(null);
                }}
              >
                {semesters.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.name} · {item.status}
                  </option>
                ))}
              </select>
            </label>
          </div>
        </header>

        {error && (
          <Alert className="mb-6" variant="destructive" role="alert">
            <AlertDescription>{error}</AlertDescription>
          </Alert>
        )}
        {message && (
          <Alert className="mb-6">
            <AlertDescription>{message}</AlertDescription>
          </Alert>
        )}

        <Card className="mb-6">
          <CardHeader>
            <CardTitle>Member roster</CardTitle>
            <CardDescription>
              {canImport
                ? 'Upload a CSV or Excel file for the selected draft collection.'
                : 'Member lists are changed from a draft collection.'}
            </CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            {canImport ? (
              <>
                <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
                  <Input
                    type="file"
                    accept=".csv,.xlsx,text/csv,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                    disabled={importBusy}
                    className="file:mr-3 file:rounded-md file:border-0 file:bg-primary file:px-3 file:py-2 file:font-medium file:text-primary-foreground file:text-sm"
                    onChange={(event) => {
                      setSelectedFile(event.target.files?.[0] ?? null);
                      setImportPreview(null);
                      setImportMessage('');
                    }}
                  />
                  <Button
                    type="button"
                    variant="outline"
                    disabled={!selectedFile || importBusy}
                    onClick={() => void previewRoster()}
                  >
                    Preview file
                  </Button>
                  {importPreview?.canImport && importPreview.importToken && (
                    <Button
                      type="button"
                      disabled={importBusy}
                      onClick={() => void confirmRosterImport()}
                    >
                      Import {importPreview.validCount} row(s)
                    </Button>
                  )}
                </div>
                {importMessage && <p className="text-emerald-700 text-sm dark:text-emerald-300">{importMessage}</p>}
                {importPreview && (
                  <div className="rounded-lg border border-border bg-muted/30 p-3 text-sm">
                    <p>
                      {importPreview.rowCount} parsed · {importPreview.validCount} valid · {importPreview.invalidCount} invalid
                    </p>
                    {importPreview.rowErrors.length > 0 && (
                      <ul className="mt-2 max-h-32 list-disc space-y-1 overflow-auto pl-5 text-destructive">
                        {importPreview.rowErrors.slice(0, 10).map((row) => (
                          <li key={row.sourceRow}>
                            Row {row.sourceRow}: {row.errors.join(' ')}
                          </li>
                        ))}
                      </ul>
                    )}
                  </div>
                )}
              </>
            ) : (
              <div className="flex flex-col gap-3 rounded-xl border border-border bg-muted/30 p-4 sm:flex-row sm:items-center sm:justify-between">
                <div>
                  <p className="font-medium text-sm">Member list is set for this collection.</p>
                  <p className="mt-1 text-muted-foreground text-sm">
                    Select or create a draft collection to import a different list.
                  </p>
                </div>
                <Button
                  type="button"
                  variant="outline"
                  className="shrink-0"
                  onClick={() => window.location.assign('/admin/settings')}
                >
                  Manage collections
                </Button>
              </div>
            )}
          </CardContent>
        </Card>

        <div className="mb-6 grid grid-cols-2 gap-3 sm:grid-cols-4">
          <Summary label="Members" value={Object.values(counts).reduce((sum, count) => sum + count, 0)} />
          <Summary label="Unpaid" value={counts.unpaid ?? 0} />
          <Summary label="Pending" value={counts.pending ?? 0} />
          <Summary label="Confirmed" value={counts.confirmed ?? 0} />
        </div>

        <Card>
          <CardHeader>
            <CardTitle>Member payments</CardTitle>
            <CardDescription>Search a member and review their private receipt.</CardDescription>
            <div className="grid gap-3 pt-3 sm:grid-cols-[1fr_180px]">
              <Input
                value={query}
                onChange={(event) => setQuery(event.target.value)}
                placeholder="Search name or email"
                aria-label="Search members"
              />
              <select
                className="min-h-10 rounded-lg border border-input bg-background px-3 text-sm outline-none focus:ring-2 focus:ring-ring"
                value={statusFilter}
                onChange={(event) => setStatusFilter(event.target.value)}
                aria-label="Filter by status"
              >
                <option value="">All statuses</option>
                <option value="unpaid">Unpaid</option>
                <option value="pending">Pending review</option>
                <option value="confirmed">Confirmed</option>
                <option value="rejected">Receipt rejected</option>
              </select>
            </div>
          </CardHeader>
          <CardContent>
            {rows.length ? (
              <div className="grid gap-3 md:grid-cols-2">
                {rows.map((row) => (
                  <MemberCard
                    key={row.id}
                    row={row}
                    busy={busy}
                    openReview={openReview}
                  />
                ))}
              </div>
            ) : (
              <p className="text-muted-foreground text-sm">No members match this filter.</p>
            )}
          </CardContent>
        </Card>
      </div>

      {review && (
        <div className="fixed inset-0 z-10 overflow-y-auto bg-black/40 p-4" role="dialog" aria-modal="true">
          <Card className="mx-auto my-8 max-w-2xl">
            <CardHeader>
              <div className="flex items-start justify-between gap-4">
                <div>
                  <CardTitle>{review.row.full_name}</CardTitle>
                  <CardDescription>{review.row.reference_code} · {labels[review.row.effective_status]}</CardDescription>
                </div>
                <Button type="button" size="sm" variant="outline" onClick={() => setReview(null)}>
                  Close
                </Button>
              </div>
            </CardHeader>
            <CardContent>
              <form onSubmit={submitReview} className="space-y-5">
                <div className="grid gap-3 sm:grid-cols-2">
                  {review.proofs.map((proof) => (
                    <img
                      key={proof.id}
                      src={proof.url}
                      alt={`Receipt image ${proof.position}`}
                      className="max-h-80 w-full rounded-lg border border-border object-contain"
                    />
                  ))}
                </div>

                {review.mode === 'confirm' || review.mode === 'reconfirm' ? (
                  <section className="space-y-4">
                    <p className="rounded-lg border border-border bg-muted/30 p-3 text-sm">
                      Receiving account: <strong>{semester?.bank_name}</strong> ·{' '}
                      <span className="font-mono">{semester?.bank_account_number}</span>
                    </p>
                    <label className="flex gap-2 rounded-lg border border-brand-light-blue/30 bg-brand-light-blue/10 p-3 text-sm">
                      <input
                        type="checkbox"
                        required
                        checked={reviewForm.bankComparisonConfirmed}
                        onChange={(event) => setReviewForm((current) => ({ ...current, bankComparisonConfirmed: event.target.checked }))}
                      />
                      <span>I matched the receipt with the incoming bank transaction.</span>
                    </label>
                    <div className="grid gap-4 sm:grid-cols-2">
                      <div className="space-y-2 sm:col-span-2">
                        <Label htmlFor="bankTransactionReference">Bank transaction ID</Label>
                        <Input
                          id="bankTransactionReference"
                          value={reviewForm.bankTransactionReference}
                          onChange={(event) => setReviewForm((current) => ({ ...current, bankTransactionReference: event.target.value }))}
                          placeholder="Paste it if the bank provides one"
                        />
                      </div>
                      {!reviewForm.bankTransactionReference.trim() && (
                        <div className="space-y-3 rounded-lg border border-brand-light-yellow/40 bg-brand-light-yellow/10 p-3 sm:col-span-2">
                          <p className="font-medium text-sm">No transaction ID? Use the statement row.</p>
                          <div className="grid gap-3 sm:grid-cols-2">
                            <div className="space-y-2">
                              <Label htmlFor="statementPeriodStart">Statement period start</Label>
                              <Input
                                id="statementPeriodStart"
                                type="date"
                                required
                                value={reviewForm.statementPeriodStart}
                                onChange={(event) => setReviewForm((current) => ({ ...current, statementPeriodStart: event.target.value }))}
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="statementPeriodEnd">Statement period end</Label>
                              <Input
                                id="statementPeriodEnd"
                                type="date"
                                required
                                value={reviewForm.statementPeriodEnd}
                                onChange={(event) => setReviewForm((current) => ({ ...current, statementPeriodEnd: event.target.value }))}
                              />
                            </div>
                          </div>
                          <div className="space-y-2">
                            <Label htmlFor="statementLocator">Statement row locator</Label>
                            <Input
                              id="statementLocator"
                              required
                              value={reviewForm.statementLocator}
                              onChange={(event) => setReviewForm((current) => ({ ...current, statementLocator: event.target.value }))}
                              placeholder="The bank statement row or reference"
                            />
                          </div>
                          <label className="flex gap-2 text-sm">
                            <input
                              type="checkbox"
                              required
                              checked={reviewForm.fallbackAttested}
                              onChange={(event) => setReviewForm((current) => ({ ...current, fallbackAttested: event.target.checked }))}
                            />
                            <span>I checked this transaction directly in the bank app.</span>
                          </label>
                        </div>
                      )}
                      <div className="space-y-2">
                        <Label htmlFor="transactionOccurredAt">Transaction date and time</Label>
                        <Input
                          id="transactionOccurredAt"
                          type="datetime-local"
                          required
                          value={reviewForm.transactionOccurredAt}
                          onChange={(event) => setReviewForm((current) => ({ ...current, transactionOccurredAt: event.target.value }))}
                        />
                      </div>
                      <div className="space-y-2">
                        <Label htmlFor="receivedAmountVnd">Received amount (VND)</Label>
                        <Input
                          id="receivedAmountVnd"
                          type="number"
                          min="1"
                          step="1"
                          required
                          value={reviewForm.receivedAmountVnd}
                          onChange={(event) => setReviewForm((current) => ({ ...current, receivedAmountVnd: event.target.value }))}
                        />
                      </div>
                      <div className="space-y-2 sm:col-span-2">
                        <Label htmlFor="transferDescription">Bank transfer description</Label>
                        <Input
                          id="transferDescription"
                          required
                          value={reviewForm.transferDescription}
                          onChange={(event) => setReviewForm((current) => ({ ...current, transferDescription: event.target.value }))}
                        />
                      </div>
                      <div className="space-y-2 sm:col-span-2">
                        <details className="rounded-lg border border-border bg-muted/20 p-3">
                          <summary className="cursor-pointer text-sm font-medium">Optional details</summary>
                          <div className="mt-3 space-y-3">
                            <div className="space-y-2">
                              <Label htmlFor="counterpartyInformation">Counterparty information</Label>
                              <Input
                                id="counterpartyInformation"
                                maxLength={500}
                                value={reviewForm.counterpartyInformation}
                                onChange={(event) => setReviewForm((current) => ({ ...current, counterpartyInformation: event.target.value }))}
                              />
                            </div>
                            <div className="space-y-2">
                              <Label htmlFor="adminNote">Admin note</Label>
                              <textarea
                                id="adminNote"
                                maxLength={2000}
                                className="min-h-20 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring"
                                value={reviewForm.adminNote}
                                onChange={(event) => setReviewForm((current) => ({ ...current, adminNote: event.target.value }))}
                              />
                            </div>
                          </div>
                        </details>
                      </div>
                    </div>
                    <Button type="submit" disabled={busy} className="w-full">
                      {review.mode === 'reconfirm' ? 'Confirm again' : 'Confirm payment'}
                    </Button>
                  </section>
                ) : review.mode === 'second-review' ? (
                  <section className="space-y-4">
                    <TransactionSummary transaction={review.submission.member_fee_bank_transactions[0]} />
                    <Alert>
                      <AlertDescription>
                        This transaction needs an independent second admin review.
                      </AlertDescription>
                    </Alert>
                    <label className="flex gap-2 rounded-lg border border-brand-light-blue/30 bg-brand-light-blue/10 p-3 text-sm">
                      <input
                        type="checkbox"
                        required
                        checked={reviewForm.bankComparisonConfirmed}
                        onChange={(event) => setReviewForm((current) => ({ ...current, bankComparisonConfirmed: event.target.checked }))}
                      />
                      <span>I checked the bank transaction and receipt independently.</span>
                    </label>
                    <Button type="submit" disabled={busy} className="w-full">
                      Confirm after second review
                    </Button>
                  </section>
                ) : review.mode === 'reopen' ? (
                  <section className="space-y-4">
                    <div className="space-y-2">
                      <Label htmlFor="reopenReason">Why is this payment being reopened?</Label>
                      <textarea
                        id="reopenReason"
                        required
                        maxLength={2000}
                        className="min-h-28 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring"
                        value={reviewForm.reason}
                        onChange={(event) => setReviewForm((current) => ({ ...current, reason: event.target.value }))}
                      />
                    </div>
                    <Button type="submit" disabled={busy} className="w-full">
                      Reopen review
                    </Button>
                  </section>
                ) : (
                  <section className="space-y-4">
                    <div className="space-y-2">
                      <Label htmlFor="rejectionReason">Why is a new receipt needed?</Label>
                      <textarea
                        id="rejectionReason"
                        required
                        maxLength={2000}
                        className="min-h-28 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring"
                        value={reviewForm.reason}
                        onChange={(event) => setReviewForm((current) => ({ ...current, reason: event.target.value }))}
                      />
                    </div>
                    <Button type="submit" variant="destructive" disabled={busy} className="w-full">
                      Reject and request new receipt
                    </Button>
                  </section>
                )}
              </form>
            </CardContent>
          </Card>
        </div>
      )}
    </main>
  );
}

function Summary({ label, value }: { label: string; value: number }) {
  return (
    <Card>
      <CardContent className="p-4">
        <p className="text-muted-foreground text-sm">{label}</p>
        <p className="mt-1 font-semibold text-2xl">{value}</p>
      </CardContent>
    </Card>
  );
}

function StatusBadge({ status }: { status: MemberRow['effective_status'] }) {
  return <Badge variant="secondary">{labels[status]}</Badge>;
}

function MemberCard({
  row,
  busy,
  openReview,
}: {
  row: MemberRow;
  busy: boolean;
  openReview: (row: MemberRow, submission: Submission, mode: ReviewMode) => Promise<void>;
}) {
  const submission = latestSubmission(row);
  const transaction = submission?.member_fee_bank_transactions?.[0];
  const email = [row.oldbies_email, row.newbies_email].filter(Boolean).join(' · ');

  return (
    <article className="rounded-xl border border-border bg-background p-4">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="font-medium">{row.full_name}</p>
          <p className="truncate text-muted-foreground text-xs">{email || 'No email'}</p>
        </div>
        <StatusBadge status={row.effective_status} />
      </div>
      <p className="mt-3 break-all font-mono text-primary text-xs">{row.reference_code}</p>
      {submission && (
        <p className="mt-2 text-muted-foreground text-xs">
          Submitted {formatDate(submission.submitted_at)}
          {submission.received_amount_vnd ? ` · ${formatVnd(submission.received_amount_vnd)}` : ''}
        </p>
      )}
      {submission?.rejection_reason && (
        <p className="mt-2 text-destructive text-xs">{submission.rejection_reason}</p>
      )}
      {submission?.status === 'pending' && submission.reopen_reason && (
        <p className="mt-2 text-muted-foreground text-xs">Reopened: {submission.reopen_reason}</p>
      )}
      <div className="mt-4">
        {!submission ? (
          <span className="text-muted-foreground text-xs">No receipt submitted.</span>
        ) : submission.status === 'pending' ? (
          transaction?.verification_state === 'awaiting_secondary_review' ? (
            <Button
              type="button"
              size="sm"
              disabled={busy}
              onClick={() => void openReview(row, submission, 'second-review')}
            >
              Second review
            </Button>
          ) : (
            <div className="flex flex-wrap gap-2">
              <Button
                type="button"
                size="sm"
                disabled={busy}
                onClick={() =>
                  void openReview(
                    row,
                    submission,
                    submission.reopened_at ? 'reconfirm' : 'confirm'
                  )
                }
              >
                {submission.reopened_at ? 'Review again' : 'Review receipt'}
              </Button>
              <Button
                type="button"
                size="sm"
                variant="destructive"
                disabled={busy}
                onClick={() => void openReview(row, submission, 'reject')}
              >
                Reject
              </Button>
            </div>
          )
        ) : submission.status === 'rejected' ? (
          <span className="text-muted-foreground text-xs">Waiting for a replacement receipt.</span>
        ) : (
          <div className="flex flex-wrap items-center gap-2">
            <span className="text-emerald-700 text-xs dark:text-emerald-300">
              Confirmed {submission.confirmed_at ? `· ${formatDate(submission.confirmed_at)}` : ''}
            </span>
            <Button
              type="button"
              size="sm"
              variant="outline"
              disabled={busy}
              onClick={() => void openReview(row, submission, 'reopen')}
            >
              Reopen review
            </Button>
          </div>
        )}
      </div>
    </article>
  );
}

function TransactionSummary({ transaction }: { transaction?: BankTransaction }) {
  if (!transaction) return null;
  return (
    <div className="space-y-2 rounded-lg border border-border p-3 text-sm">
      <p>Bank transaction ID: <strong>{transaction.bank_transaction_reference ?? '—'}</strong></p>
      <p>Received: {formatVnd(transaction.received_amount_vnd)} · {formatDate(transaction.transaction_occurred_at)}</p>
      <p className="break-words">Description: {transaction.transfer_description}</p>
    </div>
  );
}
