'use client';

import {
  Alert,
  AlertDescription,
  Badge,
  Button,
  Card,
  CardContent,
  CardHeader,
  CardTitle,
  Input,
  Label,
} from '@/components/ui';
import { createBrowserSupabaseClient } from '@/lib/supabase-browser';
import { useCallback, useEffect, useMemo, useState } from 'react';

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
  verified_at: string;
  fallback_attested: boolean;
  verification_state: 'awaiting_secondary_review' | 'verified' | 'rejected';
  verified_by: string;
  second_reviewed_by: string | null;
  second_reviewed_at: string | null;
};

type Submission = {
  id: string;
  status: 'pending' | 'confirmed' | 'rejected';
  submitted_at: string;
  confirmed_at: string | null;
  rejected_at: string | null;
  rejection_reason: string | null;
  notification_state?: string;
  notification_attempts?: number;
  notification_error?: string | null;
  fee_amount_vnd_snapshot: number;
  received_amount_vnd: number | null;
  member_fee_submission_proofs: { id: string; position: number }[];
  member_fee_bank_transactions: BankTransaction[];
};

type Row = {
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
  is_active: boolean;
};

type ImportPreview = {
  rowCount: number;
  validCount: number;
  invalidCount: number;
  canImport: boolean;
  importToken: string | null;
  rowErrors: { sourceRow: number; csvIdentifier: string; errors: string[] }[];
  truncated: boolean;
  correctionProcedure: string;
  rows: {
    sourceRow: number;
    csvIdentifier: string;
    fullName: string;
    oldbiesEmail: string;
    newbiesEmail: string;
    referencePreview: string;
    dob: string;
    role: string;
    department: string;
    school: string;
    major: string;
    phoneNumber: string;
    facebookLink: string;
    note: string;
    valid: boolean;
    errors: string[];
  }[];
};

type ReminderRecipient = {
  memberId: string;
  fullName: string;
  referenceCode: string;
  recipient: string | null;
  eligible: boolean;
  reason: string | null;
  lastAttempt: {
    attemptId: string;
    status: string;
    requestedAt: string;
    sentAt: string | null;
    error: string | null;
  } | null;
};

type ReminderPreview = {
  category: 'unpaid' | 'pending' | 'rejected';
  recipients: ReminderRecipient[];
  eligibleCount: number;
};

type ReviewMode = 'confirm' | 'reject' | 'second-review';
type ReviewState = {
  row: Row;
  submission: Submission;
  mode: ReviewMode;
  proofs: { id: string; position: number; url: string }[];
};

const labels: Record<string, string> = {
  unpaid: 'Unpaid',
  pending: 'Pending review',
  confirmed: 'Confirmed',
  rejected: 'Resubmission required',
};

const collectionLabels: Record<Semester['status'], string> = {
  draft: 'Draft',
  open: 'Open',
  closed: 'Closed',
};

function latestSubmission(row: Row) {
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

const emptyReview = () => ({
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
});

export default function AdminDashboard() {
  const [rows, setRows] = useState<Row[]>([]);
  const [semesters, setSemesters] = useState<Semester[]>([]);
  const [semester, setSemester] = useState<Semester | null>(null);
  const [selectedSemesterId, setSelectedSemesterId] = useState('');
  const [selectedFile, setSelectedFile] = useState<File | null>(null);
  const [importPreview, setImportPreview] = useState<ImportPreview | null>(null);
  const [importBusy, setImportBusy] = useState(false);
  const [importMessage, setImportMessage] = useState('');
  const [totalCollectedVnd, setTotalCollectedVnd] = useState(0);
  const [totalExpectedVnd, setTotalExpectedVnd] = useState(0);
  const [collectionProgress, setCollectionProgress] = useState(0);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [overdueCount, setOverdueCount] = useState(0);
  const [deadlinePassed, setDeadlinePassed] = useState(false);
  const [auditEvents, setAuditEvents] = useState<
    { id: string; action: string; entity_type: string; reason: string | null; created_at: string }[]
  >([]);
  const [query, setQuery] = useState('');
  const [statusFilter, setStatusFilter] = useState('');
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [review, setReview] = useState<ReviewState | null>(null);
  const [reviewForm, setReviewForm] = useState(emptyReview);
  const [reviewBusy, setReviewBusy] = useState(false);
  const [reminderPreview, setReminderPreview] = useState<ReminderPreview | null>(null);
  const [reminderSelection, setReminderSelection] = useState<string[]>([]);
  const [reminderBusy, setReminderBusy] = useState(false);

  const loadCollections = useCallback(async () => {
    const response = await fetch('/api/member-fee/admin/semesters');
    const data = await response.json();
    if (response.ok) setSemesters(data.semesters ?? []);
    else setError(data.error ?? 'Unable to load collections.');
  }, []);

  const load = useCallback(async () => {
    const params = new URLSearchParams();
    if (selectedSemesterId) params.set('semesterId', selectedSemesterId);
    if (query) params.set('q', query);
    if (statusFilter) params.set('status', statusFilter);
    const response = await fetch(`/api/member-fee/admin?${params.toString()}`);
    const data = await response.json();
    if (!response.ok) {
      setError(data.error ?? 'Unable to load the dashboard.');
      return;
    }
    setError('');
    setRows(data.members ?? []);
    setSemester(data.semester);
    setSelectedSemesterId((current) => current || data.semester.id);
    setCounts(data.counts ?? {});
    setOverdueCount(data.overdueCount ?? 0);
    setDeadlinePassed(Boolean(data.deadlinePassed));
    setTotalCollectedVnd(data.totalCollectedVnd ?? 0);
    setTotalExpectedVnd(data.totalExpectedVnd ?? 0);
    setCollectionProgress(data.collectionProgress ?? 0);
    setAuditEvents(data.auditEvents ?? []);
  }, [query, selectedSemesterId, statusFilter]);

  useEffect(() => {
    void loadCollections();
  }, [loadCollections]);
  useEffect(() => {
    void load();
  }, [load]);

  const canImport = semester?.status === 'draft';
  const selectedCollectionName = semester?.name ?? 'collection';
  const exportHref = semester
    ? `/api/member-fee/admin/export?semesterId=${encodeURIComponent(semester.id)}`
    : '/api/member-fee/admin/export';

  async function previewRoster() {
    if (!selectedFile || !semester || !canImport) return;
    setImportBusy(true);
    setImportMessage('');
    setError('');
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
        setError(data.errors?.join(' ') ?? data.error ?? 'CSV preview failed.');
        setImportPreview(null);
        return;
      }
      setImportPreview(data);
    } catch {
      setError('CSV preview failed. Check your connection and retry.');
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
        setError(data.error ?? data.message ?? 'Import failed.');
        if (response.status === 409) setImportPreview(null);
        return;
      }
      setImportMessage(`Imported ${data.imported} member(s) successfully.`);
      setSelectedFile(null);
      setImportPreview(null);
      await Promise.all([load(), loadCollections()]);
    } catch {
      setError('Import failed. Check your connection and retry.');
    } finally {
      setImportBusy(false);
    }
  }

  async function openReview(row: Row, submission: Submission, mode: ReviewMode) {
    setError('');
    setReviewBusy(true);
    try {
      const response = await fetch(`/api/member-fee/admin/proofs/${submission.id}`);
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not load private proof images.');
        return;
      }
      setReview({ row, submission, mode, proofs: data.proofs ?? [] });
      setReviewForm({
        ...emptyReview(),
        receivedAmountVnd: String(submission.fee_amount_vnd_snapshot),
      });
    } catch {
      setError('Could not load private proof images.');
    } finally {
      setReviewBusy(false);
    }
  }

  async function submitReview(event: React.FormEvent) {
    event.preventDefault();
    if (!review) return;
    setReviewBusy(true);
    setError('');
    const body =
      review.mode === 'confirm'
        ? {
            submissionId: review.submission.id,
            action: 'confirm',
            ...reviewForm,
            receivedAmountVnd: Number(reviewForm.receivedAmountVnd),
          }
        : review.mode === 'second-review'
          ? {
              submissionId: review.submission.id,
              action: 'finalize_fallback',
              bankComparisonConfirmed: reviewForm.bankComparisonConfirmed,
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
        setError(data.error ?? 'Could not review payment.');
        return;
      }
      setMessage(
        review.mode === 'confirm'
          ? data.awaitingSecondaryReview
            ? 'Fallback locator recorded. A different manager must independently review it before payment can be confirmed.'
            : 'Payment confirmed with recorded bank transaction evidence.'
          : review.mode === 'second-review'
            ? 'Independent fallback review completed; payment confirmed.'
            : data.notification === 'sent'
              ? 'Submission rejected and resubmission requested. Email accepted for delivery.'
              : 'Submission rejected and resubmission requested. Check notification status if the member needs an email retry.'
      );
      setReview(null);
      await load();
    } catch {
      setError('Could not review payment. Check your connection and retry.');
    } finally {
      setReviewBusy(false);
    }
  }

  async function retryNotification(submissionId: string) {
    const response = await fetch('/api/member-fee/admin/notifications', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ submissionId }),
    });
    const data = await response.json();
    if (!response.ok) setError(data.error ?? 'Email retry failed.');
    else {
      setMessage('Resubmission email accepted for delivery.');
      void load();
    }
  }

  async function previewReminders(category: ReminderPreview['category']) {
    if (!semester) return;
    setReminderBusy(true);
    setError('');
    try {
      const params = new URLSearchParams({ semesterId: semester.id, category });
      const response = await fetch(`/api/member-fee/admin/reminders?${params}`);
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not preview reminders.');
        return;
      }
      setReminderPreview(data);
      setReminderSelection(
        (data.recipients ?? [])
          .filter((recipient: ReminderRecipient) => recipient.eligible)
          .map((recipient: ReminderRecipient) => recipient.memberId)
      );
    } catch {
      setError('Could not preview reminders.');
    } finally {
      setReminderBusy(false);
    }
  }

  async function sendReminders() {
    if (!semester || !reminderPreview || !reminderSelection.length) return;
    const confirmed = window.confirm(
      `Send ${reminderSelection.length} ${reminderPreview.category} reminder(s) for ${selectedCollectionName}? Current status will be rechecked before each email.`
    );
    if (!confirmed) return;
    setReminderBusy(true);
    setError('');
    try {
      const response = await fetch('/api/member-fee/admin/reminders', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          semesterId: semester.id,
          category: reminderPreview.category,
          memberIds: reminderSelection,
          confirmed: true,
        }),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Reminder send failed.');
        return;
      }
      setMessage(
        `Reminder batch complete: ${data.sent} sent, ${data.failed} failed, ${data.skipped} skipped by current eligibility or cooldown.`
      );
      await previewReminders(reminderPreview.category);
      await load();
    } catch {
      setError('Reminder send failed. Check your connection and retry.');
    } finally {
      setReminderBusy(false);
    }
  }

  async function reconcileReminder(attemptId: string, outcome: 'sent' | 'failed') {
    const reason = window.prompt(
      outcome === 'sent'
        ? 'Check provider evidence first. Explain why this reminder was delivered.'
        : 'Check provider evidence first. Explain why retry is safe.'
    )?.trim();
    if (!reason) return;
    setReminderBusy(true);
    setError('');
    try {
      const response = await fetch('/api/member-fee/admin/reminders', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'resolve', attemptId, outcome, reason }),
      });
      const data = await response.json();
      if (!response.ok) {
        setError(data.error ?? 'Could not reconcile the reminder attempt.');
        return;
      }
      setMessage(`Reminder attempt reconciled as ${outcome}.`);
      if (reminderPreview) await previewReminders(reminderPreview.category);
    } catch {
      setError('Could not reconcile the reminder attempt.');
    } finally {
      setReminderBusy(false);
    }
  }

  async function signOut() {
    await createBrowserSupabaseClient().auth.signOut();
    window.location.assign('/login');
  }

  const summaryCards = useMemo(
    () => [
      ['Members', Object.values(counts).reduce((sum, count) => sum + count, 0)],
      ['Unpaid', counts.unpaid ?? 0],
      ['Pending', counts.pending ?? 0],
      ['Confirmed', counts.confirmed ?? 0],
      ['Rejected', counts.rejected ?? 0],
      ['Overdue member action', overdueCount],
    ],
    [counts, overdueCount]
  );

  return (
    <main className="relative min-h-screen overflow-hidden bg-background px-4 py-6 text-foreground sm:px-8 sm:py-10">
      <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(circle_at_top_right,rgba(74,184,221,0.14),transparent_32%),radial-gradient(circle_at_bottom_left,rgba(251,200,33,0.08),transparent_30%)] dark:opacity-70" />
      <div className="relative mx-auto max-w-7xl">
        <div className="mb-6 flex flex-col gap-4 rounded-3xl bg-brand-dark-blue px-5 py-6 text-brand-white shadow-brand-dark-blue/15 shadow-xl sm:px-8">
          <div className="flex flex-col justify-between gap-4 lg:flex-row lg:items-end">
            <div>
              <p className="font-semibold text-brand-light-yellow text-sm uppercase tracking-[0.2em]">
                Member fee
              </p>
              <h1 className="mt-2 font-semibold text-3xl sm:text-4xl">EBMB dashboard</h1>
              <p className="mt-2 text-brand-white/70 text-sm">
                Manual bank verification, reminders, reporting, and collection history.
              </p>
            </div>
            <div className="flex flex-wrap gap-2">
              <a href="/admin/settings" className="text-brand-white">
                <Button className="border-brand-light-blue/40 bg-brand-light-blue text-brand-dark-blue hover:bg-brand-light-blue/85">
                  Collections
                </Button>
              </a>
              <a href={exportHref} className="text-brand-white">
                <Button className="border-brand-light-yellow/50 bg-brand-light-yellow text-brand-dark-blue hover:bg-brand-light-yellow/90">
                  Export CSV
                </Button>
              </a>
              <Button
                className="border-brand-white/40 bg-transparent text-brand-white hover:bg-brand-white/10"
                variant="outline"
                onClick={() => void signOut()}
              >
                Sign out
              </Button>
            </div>
          </div>
          <div className="grid gap-3 sm:grid-cols-[minmax(0,1fr)_auto]">
            <label className="text-sm">
              <span className="mb-1 block text-brand-white/70">View collection</span>
              <select
                className="min-h-11 w-full rounded-lg border border-brand-white/30 bg-brand-white px-3 text-foreground"
                value={selectedSemesterId}
                onChange={(event) => {
                  setSelectedSemesterId(event.target.value);
                  setStatusFilter('');
                  setImportPreview(null);
                  setReminderPreview(null);
                }}
              >
                {semesters.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.name} — {collectionLabels[item.status]}
                    {item.is_active ? ' (member portal)' : ''}
                  </option>
                ))}
              </select>
            </label>
            {semester && (
              <div className="rounded-xl border border-brand-white/20 bg-brand-white/10 px-4 py-3 text-sm">
                <p className="font-medium">
                  {collectionLabels[semester.status]} · {semester.deadline_at ? `Deadline ${formatDate(semester.deadline_at)}` : 'No deadline'}
                </p>
                <p className="mt-1 text-brand-white/70">
                  Deadline is informational; closure is an explicit manager action.
                </p>
              </div>
            )}
          </div>
        </div>

        {deadlinePassed && semester?.status === 'open' && (
          <Alert className="mb-6 border-destructive/30 bg-destructive/5 text-destructive" variant="destructive">
            <AlertDescription>
              The payment deadline has passed. The collection remains open until an
              authorized manager closes it; pending proof can still be reviewed.
            </AlertDescription>
          </Alert>
        )}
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

        <Card className="mb-6 border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/5 shadow-lg ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
          <CardHeader>
            <CardTitle>Roster import</CardTitle>
            <p className="text-muted-foreground text-sm">
              Imports are transactional and only allowed for draft collections.
              Preview the actual rows before committing anything.
            </p>
          </CardHeader>
          <CardContent className="space-y-4">
            {!canImport && (
              <Alert>
                <AlertDescription>
                  This collection is {semester?.status}. Its roster is locked to
                  preserve payment records. Use a new draft collection for a new
                  roster, or follow the controlled draft correction process before opening.
                </AlertDescription>
              </Alert>
            )}
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
              <Input
                type="file"
                accept=".csv,text/csv"
                disabled={!canImport || importBusy}
                onChange={(event) => {
                  setSelectedFile(event.target.files?.[0] ?? null);
                  setImportPreview(null);
                  setImportMessage('');
                }}
              />
              <Button
                variant="outline"
                disabled={!selectedFile || !canImport || importBusy}
                onClick={() => void previewRoster()}
              >
                Preview CSV
              </Button>
              {importPreview?.canImport && importPreview.importToken && (
                <Button
                  disabled={!importPreview.canImport || importBusy}
                  onClick={() => void confirmRosterImport()}
                >
                  Import {importPreview.validCount} valid row(s)
                </Button>
              )}
            </div>
            {importPreview && (
              <div className="space-y-3">
                <p className="text-sm">
                  {importPreview.rowCount} parsed · {importPreview.validCount} valid ·{' '}
                  {importPreview.invalidCount} invalid
                  {importPreview.truncated ? ' · first 200 rows shown' : ''}
                </p>
                {importPreview.invalidCount > 0 && (
                  <Alert variant="destructive">
                    <AlertDescription>
                      <p>{importPreview.invalidCount} row(s) need correction. Full row-level errors are listed below, including errors beyond the first 200 preview rows.</p>
                      <ul className="mt-2 max-h-40 list-disc space-y-1 overflow-auto pl-5">
                        {importPreview.rowErrors.map((row) => (
                          <li key={row.sourceRow}>CSV row {row.sourceRow}{row.csvIdentifier ? ` (${row.csvIdentifier})` : ''}: {row.errors.join(' ')}</li>
                        ))}
                      </ul>
                    </AlertDescription>
                  </Alert>
                )}
                <div className="max-h-96 space-y-2 overflow-auto rounded-xl border border-border p-2">
                  {importPreview.rows.map((row) => (
                    <article key={row.sourceRow} className="rounded-lg border border-border p-3 text-xs">
                      <div className="flex flex-wrap items-start justify-between gap-2">
                        <div>
                          <p className="font-semibold">{row.fullName || 'Unnamed member'} <span className="font-normal text-muted-foreground">· CSV row {row.sourceRow}{row.csvIdentifier ? ` · source ID ${row.csvIdentifier} (not stored)` : ''}</span></p>
                          <p className="mt-1 break-all">Oldbies: {row.oldbiesEmail || '—'} · Newbies: {row.newbiesEmail || '—'}</p>
                        </div>
                        <p className="font-mono font-semibold">{row.referencePreview}</p>
                      </div>
                      <dl className="mt-2 grid grid-cols-1 gap-x-4 gap-y-1 text-muted-foreground sm:grid-cols-2 lg:grid-cols-4">
                        <div><dt className="inline font-medium">DOB: </dt><dd className="inline">{row.dob || '—'}</dd></div>
                        <div><dt className="inline font-medium">Role: </dt><dd className="inline">{row.role || '—'}</dd></div>
                        <div><dt className="inline font-medium">Department: </dt><dd className="inline">{row.department || '—'}</dd></div>
                        <div><dt className="inline font-medium">School: </dt><dd className="inline">{row.school || '—'}</dd></div>
                        <div><dt className="inline font-medium">Major: </dt><dd className="inline">{row.major || '—'}</dd></div>
                        <div><dt className="inline font-medium">Phone: </dt><dd className="inline">{row.phoneNumber || '—'}</dd></div>
                        <div className="break-all"><dt className="inline font-medium">Facebook: </dt><dd className="inline">{row.facebookLink || '—'}</dd></div>
                        <div className="break-words"><dt className="inline font-medium">Note: </dt><dd className="inline">{row.note || '—'}</dd></div>
                      </dl>
                      <p className={row.valid ? 'mt-2 text-emerald-700 dark:text-emerald-300' : 'mt-2 text-destructive'}>
                        {row.valid ? 'Valid' : row.errors.join(' ')}
                      </p>
                    </article>
                  ))}
                </div>
                <p className="text-muted-foreground text-xs">{importPreview.correctionProcedure}</p>
              </div>
            )}
            {importMessage && <p className="text-emerald-700 text-sm dark:text-emerald-300">{importMessage}</p>}
          </CardContent>
        </Card>

        <div className="mb-6 grid gap-3 grid-cols-2 lg:grid-cols-7">
          {summaryCards.map(([label, count]) => (
            <button
              key={String(label)}
              type="button"
              className="rounded-2xl border border-border bg-card p-4 text-left shadow-sm transition hover:border-brand-light-blue/60"
              onClick={() => {
                const status = String(label).toLowerCase();
                setStatusFilter(['unpaid', 'pending', 'confirmed', 'rejected'].includes(status) ? status : '');
              }}
            >
              <p className="text-muted-foreground text-xs sm:text-sm">{label}</p>
              <p className="mt-2 font-semibold text-2xl sm:text-3xl">{count}</p>
            </button>
          ))}
          <Card className="col-span-2 border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-sm ring-1 ring-brand-light-blue/10 lg:col-span-1">
            <CardContent className="p-4">
              <p className="text-muted-foreground text-xs sm:text-sm">Collected</p>
              <p className="mt-2 font-semibold text-xl">{formatVnd(totalCollectedVnd)}</p>
              <p className="mt-1 text-muted-foreground text-xs">
                {collectionProgress}% confirmed · expected {formatVnd(totalExpectedVnd)}
              </p>
            </CardContent>
          </Card>
        </div>

        <div className="mb-6 grid gap-6 xl:grid-cols-[1.45fr_0.55fr]">
          <Card className="border-brand-light-blue/25 bg-card/95 text-card-foreground shadow-brand-light-blue/5 shadow-lg ring-1 ring-brand-light-blue/10 backdrop-blur-sm">
            <CardHeader>
              <CardTitle>Member roster</CardTitle>
              <div className="flex flex-col gap-2 sm:flex-row">
                <Input
                  className="max-w-sm"
                  placeholder="Search by name or email"
                  value={query}
                  onChange={(event) => setQuery(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === 'Enter') void load();
                  }}
                />
                <select
                  className="min-h-10 rounded-lg border border-input bg-background px-3 text-sm"
                  value={statusFilter}
                  onChange={(event) => setStatusFilter(event.target.value)}
                >
                  <option value="">All statuses</option>
                  {Object.entries(labels).map(([value, label]) => (
                    <option key={value} value={value}>{label}</option>
                  ))}
                </select>
                <Button onClick={() => void load()}>Search</Button>
              </div>
            </CardHeader>
            <CardContent>
              <div className="space-y-3 md:hidden">
                {rows.map((row) => (
                  <MemberCard
                    key={row.id}
                    row={row}
                    openReview={openReview}
                    retryNotification={retryNotification}
                    busy={reviewBusy}
                  />
                ))}
              </div>
              <div className="hidden overflow-x-auto md:block">
                <table className="w-full text-left text-sm">
                  <thead className="border-border border-b text-muted-foreground">
                    <tr>
                      <th className="p-3">Member</th>
                      <th className="p-3">Reference</th>
                      <th className="p-3">Status</th>
                      <th className="p-3">Latest submission</th>
                      <th className="p-3">Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {rows.map((row) => {
                      const submission = latestSubmission(row);
                      return (
                        <tr key={row.id} className="border-border border-b align-top">
                          <td className="p-3">
                            <div className="font-medium">{row.full_name}</div>
                            <div className="text-muted-foreground">{row.oldbies_email ?? row.newbies_email}</div>
                          </td>
                          <td className="p-3 font-mono text-primary">{row.reference_code}</td>
                          <td className="p-3"><StatusBadge status={row.effective_status} /></td>
                          <td className="p-3 text-xs">
                            {submission ? (
                              <>
                                <p>{formatDate(submission.submitted_at)}</p>
                                {submission.status === 'rejected' && submission.rejection_reason && (
                                  <p className="mt-1 text-destructive">{submission.rejection_reason}</p>
                                )}
                                {submission.status === 'confirmed' && submission.member_fee_bank_transactions[0] && (
                                  <p className="mt-1 text-emerald-700 dark:text-emerald-300">
                                    {formatVnd(submission.member_fee_bank_transactions[0].received_amount_vnd)} recorded
                                  </p>
                                )}
                              </>
                            ) : 'No proof submitted'}
                          </td>
                          <td className="p-3">
                            <MemberActions
                              row={row}
                              submission={submission}
                              openReview={openReview}
                              retryNotification={retryNotification}
                              busy={reviewBusy}
                            />
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {!rows.length && <p className="py-5 text-muted-foreground text-sm">No members match this view.</p>}
            </CardContent>
          </Card>

          <div className="space-y-6">
            <Card>
              <CardHeader>
                <CardTitle>Send reminders</CardTitle>
                <p className="text-muted-foreground text-sm">
                  Preview only. Opening this panel never sends email. Confirmed members are excluded again at send time.
                </p>
              </CardHeader>
              <CardContent className="space-y-3">
                <div className="grid gap-2 sm:grid-cols-3 xl:grid-cols-1">
                  <Button variant="outline" disabled={!semester || reminderBusy} onClick={() => void previewReminders('unpaid')}>
                    Preview unpaid
                  </Button>
                  <Button variant="outline" disabled={!semester || reminderBusy} onClick={() => void previewReminders('pending')}>
                    Preview pending
                  </Button>
                  <Button variant="outline" disabled={!semester || reminderBusy} onClick={() => void previewReminders('rejected')}>
                    Preview resubmission
                  </Button>
                </div>
                {reminderPreview && (
                  <div className="space-y-3 rounded-xl border border-border p-3">
                    <p className="font-medium text-sm">
                      {reminderPreview.eligibleCount} eligible {reminderPreview.category} recipient(s)
                    </p>
                    <div className="max-h-72 space-y-2 overflow-auto">
                      {reminderPreview.recipients.map((recipient) => (
                        <label key={recipient.memberId} className="flex gap-2 rounded-lg border border-border p-2 text-xs">
                          <input
                            type="checkbox"
                            className="mt-0.5 size-4"
                            checked={reminderSelection.includes(recipient.memberId)}
                            disabled={!recipient.eligible}
                            onChange={(event) =>
                              setReminderSelection((current) =>
                                event.target.checked
                                  ? [...current, recipient.memberId]
                                  : current.filter((id) => id !== recipient.memberId)
                              )
                            }
                          />
                          <span className="min-w-0">
                            <strong className="block">{recipient.fullName}</strong>
                            <span className="block break-all text-muted-foreground">
                              {recipient.recipient ?? recipient.reason}
                            </span>
                            {recipient.lastAttempt?.error && (
                              <span className="block text-destructive">Last failure: {recipient.lastAttempt.error}</span>
                            )}
                            {(recipient.lastAttempt?.status === 'sending' || recipient.lastAttempt?.status === 'unknown') && (
                              <span className="mt-2 flex flex-wrap gap-2">
                                <Button type="button" size="sm" variant="outline" disabled={reminderBusy} onClick={() => void reconcileReminder(recipient.lastAttempt!.attemptId, 'sent')}>Record delivered</Button>
                                <Button type="button" size="sm" variant="outline" disabled={reminderBusy} onClick={() => void reconcileReminder(recipient.lastAttempt!.attemptId, 'failed')}>Record not delivered</Button>
                              </span>
                            )}
                          </span>
                        </label>
                      ))}
                    </div>
                    <Button
                      className="w-full"
                      disabled={!reminderSelection.length || reminderBusy}
                      onClick={() => void sendReminders()}
                    >
                      Send selected reminders ({reminderSelection.length})
                    </Button>
                  </div>
                )}
              </CardContent>
            </Card>

            <Card>
              <CardHeader>
                <CardTitle>Recent audit events</CardTitle>
              </CardHeader>
              <CardContent className="space-y-3">
                {auditEvents.length ? auditEvents.map((event) => (
                  <div key={event.id} className="border-border border-b pb-3 text-xs last:border-0">
                    <p className="font-medium">{event.action.replaceAll('_', ' ')}</p>
                    <p className="text-muted-foreground">{formatDate(event.created_at)} · {event.entity_type}</p>
                    {event.reason && <p className="mt-1 text-muted-foreground">{event.reason}</p>}
                  </div>
                )) : <p className="text-muted-foreground text-sm">No audit events for this collection yet.</p>}
              </CardContent>
            </Card>
          </div>
        </div>
      </div>

      {review && (
        <div className="fixed inset-0 z-50 overflow-y-auto bg-black/60 p-4 sm:p-8" role="dialog" aria-modal="true" aria-label="Review payment proof">
          <form onSubmit={submitReview} className="mx-auto max-w-5xl rounded-2xl bg-background p-4 shadow-2xl sm:p-6">
            <div className="mb-5 flex flex-wrap items-start justify-between gap-3">
              <div>
                <p className="text-muted-foreground text-sm">{review.mode === 'confirm' ? 'Confirm manual bank match' : review.mode === 'second-review' ? 'Independently review bank match' : 'Reject and request resubmission'}</p>
                <h2 className="font-semibold text-2xl">{review.row.full_name}</h2>
                <p className="mt-1 font-mono text-primary text-sm">{review.row.reference_code}</p>
              </div>
              <Button type="button" variant="outline" onClick={() => setReview(null)} disabled={reviewBusy}>Close</Button>
            </div>
            <div className="grid gap-6 lg:grid-cols-[1.1fr_0.9fr]">
              <section className="space-y-3">
                <p className="font-medium text-sm">Uploaded proof images ({review.proofs.length})</p>
                <div className="grid gap-3 sm:grid-cols-2">
                  {review.proofs.map((proof) => (
                    <a key={proof.id} href={proof.url} target="_blank" rel="noreferrer" className="overflow-hidden rounded-xl border border-border bg-card">
                      <img src={proof.url} alt={`Payment proof ${proof.position}`} className="max-h-96 w-full object-contain" />
                    </a>
                  ))}
                </div>
                <Alert>
                  <AlertDescription>
                    The proof is supporting evidence only. Independently locate the incoming transaction in the banking application before confirming.
                  </AlertDescription>
                </Alert>
              </section>
              {review.mode === 'confirm' ? (
                <section className="space-y-4">
                  <p className="rounded-lg border border-border bg-muted/30 p-3 text-sm">
                    Receiving account: <strong>{semester?.bank_name}</strong>
                    {' · '}
                    <span className="font-mono">{semester?.bank_account_number}</span>
                  </p>
                  <div className="space-y-2">
                    <Label htmlFor="bankTransactionReference">Bank transaction ID (if shown by bank)</Label>
                    <Input id="bankTransactionReference" value={reviewForm.bankTransactionReference} onChange={(event) => setReviewForm((current) => ({ ...current, bankTransactionReference: event.target.value }))} />
                  </div>
                  {!reviewForm.bankTransactionReference.trim() && (
                    <div className="space-y-2 rounded-xl border border-brand-light-yellow/40 bg-brand-light-yellow/10 p-3">
                      <p className="text-sm font-medium">No stable transaction ID: fallback requires a second manager</p>
                      <Label htmlFor="statementPeriodStart">Statement period start</Label>
                      <Input id="statementPeriodStart" type="date" required value={reviewForm.statementPeriodStart} onChange={(event) => setReviewForm((current) => ({ ...current, statementPeriodStart: event.target.value }))} />
                      <Label htmlFor="statementPeriodEnd">Statement period end</Label>
                      <Input id="statementPeriodEnd" type="date" required value={reviewForm.statementPeriodEnd} onChange={(event) => setReviewForm((current) => ({ ...current, statementPeriodEnd: event.target.value }))} />
                      <Label htmlFor="statementLocator">Locator from that exact bank statement or period</Label>
                      <Input id="statementLocator" required value={reviewForm.statementLocator} onChange={(event) => setReviewForm((current) => ({ ...current, statementLocator: event.target.value }))} placeholder="Enter the bank's statement row or reference" />
                      <label className="flex gap-2 text-sm">
                        <input type="checkbox" checked={reviewForm.fallbackAttested} onChange={(event) => setReviewForm((current) => ({ ...current, fallbackAttested: event.target.checked }))} />
                        <span>I independently observed this transaction in the bank app. Amount, time, and description alone do not identify it uniquely.</span>
                      </label>
                    </div>
                  )}
                  <div className="grid gap-3 sm:grid-cols-2">
                    <div className="space-y-2"><Label htmlFor="transactionOccurredAt">Bank transaction time</Label><Input id="transactionOccurredAt" type="datetime-local" required value={reviewForm.transactionOccurredAt} onChange={(event) => setReviewForm((current) => ({ ...current, transactionOccurredAt: event.target.value }))} /></div>
                    <div className="space-y-2"><Label htmlFor="receivedAmountVnd">Received amount (VND)</Label><Input id="receivedAmountVnd" type="number" min="1" required value={reviewForm.receivedAmountVnd} onChange={(event) => setReviewForm((current) => ({ ...current, receivedAmountVnd: event.target.value }))} /></div>
                  </div>
                  <div className="space-y-2"><Label htmlFor="transferDescription">Transfer description shown by bank</Label><textarea id="transferDescription" required maxLength={2000} className="min-h-20 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring" value={reviewForm.transferDescription} onChange={(event) => setReviewForm((current) => ({ ...current, transferDescription: event.target.value }))} /></div>
                  <div className="space-y-2"><Label htmlFor="counterpartyInformation">Counterparty information, if shown</Label><Input id="counterpartyInformation" maxLength={500} value={reviewForm.counterpartyInformation} onChange={(event) => setReviewForm((current) => ({ ...current, counterpartyInformation: event.target.value }))} /></div>
                  <div className="space-y-2"><Label htmlFor="adminNote">Admin note (optional)</Label><textarea id="adminNote" maxLength={2000} className="min-h-20 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring" value={reviewForm.adminNote} onChange={(event) => setReviewForm((current) => ({ ...current, adminNote: event.target.value }))} /></div>
                  <label className="flex gap-2 rounded-xl border border-brand-light-blue/30 bg-brand-light-blue/10 p-3 text-sm">
                    <input type="checkbox" required checked={reviewForm.bankComparisonConfirmed} onChange={(event) => setReviewForm((current) => ({ ...current, bankComparisonConfirmed: event.target.checked }))} />
                    <span>I independently checked the banking application and compared this actual transaction with every relevant uploaded proof image.</span>
                  </label>
                  <Button type="submit" className="w-full" disabled={reviewBusy}>Confirm payment and record bank match</Button>
                </section>
              ) : review.mode === 'second-review' ? (
                <section className="space-y-4">
                  {(() => {
                    const transaction = review.submission.member_fee_bank_transactions[0];
                    return transaction ? (
                      <div className="space-y-2 rounded-xl border border-border p-3 text-sm">
                        <p>Receiving account: <strong>{transaction.receiving_bank_name}</strong> · {transaction.receiving_account_identity}</p>
                        <p>Statement period: {transaction.statement_period_start} to {transaction.statement_period_end}</p>
                        <p>Statement locator: <strong>{transaction.statement_locator}</strong></p>
                        <p>Received: {formatVnd(transaction.received_amount_vnd)} · {formatDate(transaction.transaction_occurred_at)}</p>
                        <p className="break-words">Description: {transaction.transfer_description}</p>
                        {transaction.counterparty_information && <p>Counterparty: {transaction.counterparty_information}</p>}
                      </div>
                    ) : null;
                  })()}
                  <Alert><AlertDescription>Fallback matching cannot prove uniqueness from entered data alone. Independently reopen the banking app, inspect the statement period and row, compare the proof, and approve only if this is one real incoming transfer. You must be a different manager from the first reviewer.</AlertDescription></Alert>
                  <label className="flex gap-2 rounded-xl border border-brand-light-blue/30 bg-brand-light-blue/10 p-3 text-sm">
                    <input type="checkbox" required checked={reviewForm.bankComparisonConfirmed} onChange={(event) => setReviewForm((current) => ({ ...current, bankComparisonConfirmed: event.target.checked }))} />
                    <span>I independently checked the bank app, statement locator, counterparty and uploaded proof.</span>
                  </label>
                  <Button type="submit" className="w-full" disabled={reviewBusy}>Complete independent review and confirm</Button>
                  <Button type="button" variant="destructive" className="w-full" disabled={reviewBusy} onClick={() => { setReview((current) => current ? { ...current, mode: 'reject' } : current); setReviewForm((current) => ({ ...current, reason: '' })); }}>Could not verify this transaction — request new proof</Button>
                </section>
              ) : (
                <section className="space-y-4">
                  <p className="text-muted-foreground text-sm">Explain exactly what the member should correct. The reason is shown after email verification and can be sent by email.</p>
                  <div className="space-y-2"><Label htmlFor="rejectionReason">Resubmission reason</Label><textarea id="rejectionReason" required maxLength={2000} className="min-h-36 w-full rounded-lg border border-input bg-background p-3 text-sm outline-none focus:ring-2 focus:ring-ring" value={reviewForm.reason} onChange={(event) => setReviewForm((current) => ({ ...current, reason: event.target.value }))} /></div>
                  <Button type="submit" variant="destructive" className="w-full" disabled={reviewBusy}>Reject and request resubmission</Button>
                </section>
              )}
            </div>
          </form>
        </div>
      )}
    </main>
  );
}

function StatusBadge({ status }: { status: keyof typeof labels }) {
  return <Badge variant="secondary">{labels[status]}</Badge>;
}

function MemberActions({
  row,
  submission,
  openReview,
  retryNotification,
  busy,
}: {
  row: Row;
  submission: Submission | undefined;
  openReview: (row: Row, submission: Submission, mode: ReviewMode) => Promise<void>;
  retryNotification: (submissionId: string) => Promise<void>;
  busy: boolean;
}) {
  if (!submission && row.effective_status === 'unpaid')
    return <span className="text-muted-foreground text-xs">Waiting for member submission</span>;
  if (!submission) return null;
  if (submission.status === 'pending') {
    const transaction = submission.member_fee_bank_transactions?.[0];
    if (transaction?.verification_state === 'awaiting_secondary_review')
      return (
        <div className="space-y-2">
          <span className="block text-amber-700 text-xs">Fallback locator awaiting a different manager</span>
          <Button size="sm" disabled={busy} onClick={() => void openReview(row, submission, 'second-review')}>
            Independent second review
          </Button>
          <Button size="sm" variant="destructive" disabled={busy} onClick={() => void openReview(row, submission, 'reject')}>
            Request new proof
          </Button>
        </div>
      );
    return (
      <div className="flex flex-wrap gap-2">
        <Button size="sm" disabled={busy} onClick={() => void openReview(row, submission, 'confirm')}>Review & confirm</Button>
        <Button size="sm" variant="destructive" disabled={busy} onClick={() => void openReview(row, submission, 'reject')}>Reject</Button>
      </div>
    );
  }
  if (submission.status === 'rejected')
    return (
      <div className="space-y-2">
        <span className="block text-muted-foreground text-xs">Rejected — awaiting resubmission</span>
        {submission.notification_state === 'failed' && <Button size="sm" variant="outline" onClick={() => void retryNotification(submission.id)}>Retry email</Button>}
      </div>
    );
  const transaction = submission.member_fee_bank_transactions?.[0];
  return (
    <span className="text-emerald-700 text-xs dark:text-emerald-300">
      Confirmed{transaction ? ` · ${formatVnd(transaction.received_amount_vnd)}` : ' (legacy record)'}
    </span>
  );
}

function MemberCard({
  row,
  openReview,
  retryNotification,
  busy,
}: {
  row: Row;
  openReview: (row: Row, submission: Submission, mode: ReviewMode) => Promise<void>;
  retryNotification: (submissionId: string) => Promise<void>;
  busy: boolean;
}) {
  const submission = latestSubmission(row);
  return (
    <article className="rounded-xl border border-border bg-background p-4">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0"><p className="font-medium">{row.full_name}</p><p className="truncate text-muted-foreground text-xs">{row.oldbies_email ?? row.newbies_email}</p></div>
        <StatusBadge status={row.effective_status} />
      </div>
      <p className="mt-3 break-all font-mono text-primary text-xs">{row.reference_code}</p>
      {submission?.rejection_reason && <p className="mt-2 text-destructive text-xs">{submission.rejection_reason}</p>}
      <div className="mt-3"><MemberActions row={row} submission={submission} openReview={openReview} retryNotification={retryNotification} busy={busy} /></div>
    </article>
  );
}
