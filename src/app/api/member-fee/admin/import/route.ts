import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { NextResponse } from 'next/server';
import {
  isMemberFeeUuid,
  isSameOriginMemberFeeMutation,
  requireMemberFeeManager,
} from '@/lib/member-fee';
import {
  getMemberFeeImportFailureMessage,
  MEMBER_FEE_CSV_HEADERS,
  MAX_MEMBER_FEE_CSV_BYTES,
  parseMemberFeeCsv,
  parseMemberFeeXlsx,
  prepareMemberFeeImportRows,
} from '@/lib/member-fee-csv';

const PREVIEW_ROW_LIMIT = 200;
const ROSTER_PAGE_SIZE = 1000;
const MAX_IMPORT_REQUEST_BYTES = MAX_MEMBER_FEE_CSV_BYTES + 64 * 1024;
const TOKEN_PATTERN = /^[A-Za-z0-9_-]{43}$/;

function makeReference(prefix: string) {
  return `${prefix}-${randomUUID().replaceAll('-', '').slice(0, 10).toUpperCase()}`;
}

function safeCommitError(error: { code?: string; message?: string }) {
  if (error.code === '40001')
    return {
      status: 409,
      error: 'The collection or roster changed after preview. Create a new preview and review it before importing.',
    };
  if (error.code === '55000')
    return {
      status: 409,
      error: 'This preview expired, was replaced by a newer preview, or was already used. Preview the roster file again.',
    };
  if (error.code === '42501')
    return { status: 403, error: 'You are no longer authorized to import this roster.' };
  if (error.code === '23505')
    return {
      status: 409,
      error: 'The roster now conflicts with an existing member or reference. Nothing was imported; preview again and correct the highlighted rows.',
    };
  return {
    status: 422,
    error: 'Import rolled back. ' + getMemberFeeImportFailureMessage(),
  };
}

export async function POST(request: Request) {
  if (!isSameOriginMemberFeeMutation(request))
    return NextResponse.json({ error: 'Invalid request origin' }, { status: 403 });
  const access = await requireMemberFeeManager();
  if (!access)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const contentLength = Number(request.headers.get('content-length'));
  if (Number.isFinite(contentLength) && contentLength > MAX_IMPORT_REQUEST_BYTES)
    return NextResponse.json({ error: 'Roster request must be 5 MB or smaller.' }, { status: 413 });

  const form = await request.formData().catch(() => null);
  if (!form)
    return NextResponse.json({ error: 'Invalid import request.' }, { status: 400 });

  const previewOnly = request.headers.get('x-member-fee-preview') === 'true';
  if (!previewOnly) {
    const token = String(form.get('importToken') ?? '');
    if (!TOKEN_PATTERN.test(token))
      return NextResponse.json({ error: 'A valid preview is required before import.' }, { status: 400 });
    const tokenHash = createHash('sha256').update(token).digest('hex');
    const { data, error } = await access.db.rpc('member_fee_commit_import_preview_v1', {
      p_token_hash: tokenHash,
      p_actor_id: access.user.id,
    });
    if (error) {
      const result = safeCommitError(error);
      return NextResponse.json({ error: result.error }, { status: result.status });
    }
    return NextResponse.json({ imported: Number(data) });
  }

  const file = form.get('file');
  const semesterId = String(form.get('semesterId') ?? '');
  const fileName = file instanceof File ? file.name.toLowerCase() : '';
  const isCsv = fileName.endsWith('.csv');
  const isXlsx = fileName.endsWith('.xlsx');
  if (!(file instanceof File) || !isMemberFeeUuid(semesterId))
    return NextResponse.json(
      { error: 'Roster file and collection are required' },
      { status: 400 }
    );
  if (!isCsv && !isXlsx)
    return NextResponse.json(
      { error: 'Upload a .csv or .xlsx roster file.' },
      { status: 400 }
    );
  if (file.size <= 0 || file.size > MAX_MEMBER_FEE_CSV_BYTES)
    return NextResponse.json(
      { error: 'Roster file must be between 1 byte and 5 MB' },
      { status: 413 }
    );

  const { data: semester, error: semesterError } = await access.db
    .from('member_fee_semesters')
    .select('id, reference_prefix, status, config_revision, roster_revision')
    .eq('id', semesterId)
    .maybeSingle();
  if (semesterError)
    return NextResponse.json({ error: 'Could not load collection settings.' }, { status: 503 });
  if (!semester)
    return NextResponse.json({ error: 'Collection not found' }, { status: 404 });
  if (semester.status !== 'draft')
    return NextResponse.json(
      { error: 'Roster imports are allowed only while a collection is draft.' },
      { status: 409 }
    );

  const bytes = await file.arrayBuffer();
  let csvRows: string[][];
  try {
    if (isXlsx) {
      csvRows = await parseMemberFeeXlsx(bytes);
    } else {
      const source = new TextDecoder('utf-8', { fatal: true }).decode(bytes).replace(/^\uFEFF/, '');
      csvRows = parseMemberFeeCsv(source);
    }
  } catch (error) {
    return NextResponse.json(
      { error: error instanceof Error ? error.message : 'Roster file could not be parsed.' },
      { status: 422 }
    );
  }
  const actualHeaders = csvRows.shift() ?? [];
  if (
    actualHeaders.length !== MEMBER_FEE_CSV_HEADERS.length ||
    MEMBER_FEE_CSV_HEADERS.some((header, index) => actualHeaders[index] !== header)
  )
    return NextResponse.json(
      { error: `Headers must be: ${MEMBER_FEE_CSV_HEADERS.join(', ')}` },
      { status: 400 }
    );
  if (csvRows.length === 0)
    return NextResponse.json(
      { error: 'Roster file must contain at least one member row' },
      { status: 422 }
    );

  const existingEmails = new Set<string>();
  const existingReferences = new Set<string>();
  for (let offset = 0; ; offset += ROSTER_PAGE_SIZE) {
    const { data: members, error } = await access.db
      .from('member_fee_members')
      .select('oldbies_email_normalized, newbies_email_normalized, reference_code')
      .eq('semester_id', semesterId)
      .range(offset, offset + ROSTER_PAGE_SIZE - 1);
    if (error)
      return NextResponse.json({ error: 'Could not validate the existing roster.' }, { status: 503 });
    for (const member of members ?? []) {
      if (member.oldbies_email_normalized) existingEmails.add(member.oldbies_email_normalized);
      if (member.newbies_email_normalized) existingEmails.add(member.newbies_email_normalized);
      existingReferences.add(member.reference_code);
    }
    if ((members?.length ?? 0) < ROSTER_PAGE_SIZE) break;
  }

  const preparedRows = prepareMemberFeeImportRows(csvRows, {
    semesterId,
    referencePrefix: semester.reference_prefix,
    existingEmails,
    existingReferences,
    makeReference: () => makeReference(semester.reference_prefix),
  });
  const invalidCount = preparedRows.filter((row) => !row.valid).length;
  const canImport = invalidCount === 0;
  let importToken: string | null = null;

  if (canImport) {
    importToken = randomBytes(32).toString('base64url');
    const tokenHash = createHash('sha256').update(importToken).digest('hex');
    const sourceHash = createHash('sha256').update(Buffer.from(bytes)).digest('hex');
    const { error } = await access.db.rpc('member_fee_create_import_preview_v1', {
      p_token_hash: tokenHash,
      p_semester_id: semesterId,
      p_actor_id: access.user.id,
      p_config_revision: semester.config_revision,
      p_roster_revision: semester.roster_revision,
      p_source_sha256: sourceHash,
      p_rows: preparedRows.map((row) => row.payload),
    });
    if (error) {
      const result = safeCommitError(error);
      return NextResponse.json({ error: result.error }, { status: result.status });
    }
  }

  return NextResponse.json({
    preview: true,
    rowCount: preparedRows.length,
    validCount: preparedRows.length - invalidCount,
    invalidCount,
    canImport,
    importToken,
    rowErrors: preparedRows.filter((row) => !row.valid).map((row) => ({
      sourceRow: row.sourceRow,
      csvIdentifier: row.csvIdentifier,
      errors: row.errors,
    })),
    rows: preparedRows.slice(0, PREVIEW_ROW_LIMIT).map((row) => ({
      sourceRow: row.sourceRow,
      csvIdentifier: row.csvIdentifier,
      fullName: row.fullName,
      oldbiesEmail: row.oldbiesEmail,
      newbiesEmail: row.newbiesEmail,
      referencePreview: row.referenceCode,
      dob: row.payload.dob,
      role: row.payload.role,
      department: row.payload.department,
      school: row.payload.school,
      major: row.payload.major,
      phoneNumber: row.payload.phone_number,
      facebookLink: row.payload.facebook_link,
      note: row.payload.internal_note,
      valid: row.valid,
      errors: row.errors,
    })),
    truncated: preparedRows.length > PREVIEW_ROW_LIMIT,
    correctionProcedure:
      'Existing roster records are never overwritten. Correct the source file before previewing again, or use the explicit draft-roster correction workflow before opening the collection.',
  });
}
