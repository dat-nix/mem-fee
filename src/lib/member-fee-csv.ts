export const MEMBER_FEE_CSV_HEADERS = [
  'No',
  'Email (Oldbies)',
  'Email (Newbies)',
  'Full Name',
  'DOB',
  'Role',
  'Department',
  'School',
  'Major',
  'Phone Number',
  'Link Facebook',
  'Note',
] as const;

export const MAX_MEMBER_FEE_CSV_BYTES = 5 * 1024 * 1024;
export const MAX_MEMBER_FEE_CSV_ROWS = 5000;
export const MAX_MEMBER_FEE_CSV_FIELD_LENGTH = 2000;

export const MEMBER_FEE_IMPORT_FAILURE_MESSAGE =
  'No records were imported. Check for duplicate emails, reference codes, or invalid roster values and try again.';

export function getMemberFeeImportFailureMessage() {
  return MEMBER_FEE_IMPORT_FAILURE_MESSAGE;
}

export type PreparedMemberFeeImportRow = {
  sourceRow: number;
  csvIdentifier: string;
  fullName: string;
  oldbiesEmail: string;
  newbiesEmail: string;
  referenceCode: string;
  valid: boolean;
  errors: string[];
  payload: Record<string, string>;
};

type PrepareMemberFeeImportOptions = {
  semesterId: string;
  referencePrefix: string;
  existingEmails: Set<string>;
  existingReferences: Set<string>;
  makeReference: () => string;
};

function isCalendarDate(value: string) {
  if (!value) return true;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const [year, month, day] = value.split('-').map(Number);
  const parsed = new Date(Date.UTC(year, month - 1, day));
  return (
    parsed.getUTCFullYear() === year &&
    parsed.getUTCMonth() === month - 1 &&
    parsed.getUTCDate() === day
  );
}

/**
 * The validated payload and visible preview are created together. The caller
 * persists this exact payload behind a short-lived, single-use server token;
 * commit never reparses client-provided rows or regenerates references.
 */
export function prepareMemberFeeImportRows(
  rows: string[][],
  options: PrepareMemberFeeImportOptions
): PreparedMemberFeeImportRow[] {
  const seenEmails = new Set<string>();
  const usedReferences = new Set(options.existingReferences);

  return rows.map((values, index) => {
    const errors: string[] = [];
    const oldbiesEmail = normalizeImportEmail(values[1] ?? '');
    let newbiesEmail = normalizeImportEmail(values[2] ?? '');
    if (newbiesEmail && newbiesEmail === oldbiesEmail) newbiesEmail = '';
    const fullName = values[3]?.trim() ?? '';
    const dob = values[4]?.trim() ?? '';
    const emails = [oldbiesEmail, newbiesEmail].filter(Boolean);

    if (values.length !== MEMBER_FEE_CSV_HEADERS.length)
      errors.push(
        `Expected ${MEMBER_FEE_CSV_HEADERS.length} columns, found ${values.length}.`
      );
    if (!fullName) errors.push('Full name is required.');
    if (fullName.length > 200) errors.push('Full name must be 200 characters or fewer.');
    if (!emails.length) errors.push('At least one email is required.');
    if (emails.some((email) => !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)))
      errors.push('Email address is invalid.');

    for (const email of emails) {
      if (seenEmails.has(email)) errors.push(`Duplicate email in this CSV: ${email}`);
      if (options.existingEmails.has(email))
        errors.push(
          `Email already belongs to this draft roster: ${email}. Existing records are never overwritten.`
        );
      seenEmails.add(email);
    }
    if (!isCalendarDate(dob)) errors.push('DOB must use a real YYYY-MM-DD date.');

    let referenceCode = '';
    for (let attempt = 0; attempt < 20; attempt++) {
      const candidate = options.makeReference();
      if (candidate.startsWith(`${options.referencePrefix}-`) && !usedReferences.has(candidate)) {
        referenceCode = candidate;
        usedReferences.add(candidate);
        break;
      }
    }
    if (!referenceCode) errors.push('Could not allocate a unique payment reference. Generate a new preview.');

    const sourceRow = index + 2;
    return {
      sourceRow,
      csvIdentifier: values[0]?.trim(),
      fullName,
      oldbiesEmail,
      newbiesEmail,
      referenceCode,
      valid: errors.length === 0,
      errors,
      payload: {
        semester_id: options.semesterId,
        full_name: fullName,
        oldbies_email: oldbiesEmail,
        newbies_email: newbiesEmail,
        dob,
        role: values[5] ?? '',
        department: values[6] ?? '',
        school: values[7] ?? '',
        major: values[8] ?? '',
        phone_number: values[9] ?? '',
        facebook_link: values[10] ?? '',
        internal_note: values[11] ?? '',
        reference_code: referenceCode,
      },
    };
  });
}

function normalizeImportEmail(email: string) {
  return email.trim().toLowerCase();
}

export function parseMemberFeeCsv(text: string) {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    const next = text[i + 1];
    if (char === '"' && quoted && next === '"') {
      cell += '"';
      i++;
    } else if (char === '"') quoted = !quoted;
    else if (char === ',' && !quoted) {
      row.push(cell.trim());
      cell = '';
    } else if ((char === '\n' || char === '\r') && !quoted) {
      if (char === '\r' && next === '\n') i++;
      row.push(cell.trim());
      if (row.some(Boolean)) rows.push(row);
      if (rows.length > MAX_MEMBER_FEE_CSV_ROWS)
        throw new Error(
          `CSV cannot contain more than ${MAX_MEMBER_FEE_CSV_ROWS} rows`
        );
      row = [];
      cell = '';
    } else {
      cell += char;
      if (cell.length > MAX_MEMBER_FEE_CSV_FIELD_LENGTH)
        throw new Error('CSV field is too long');
    }
  }
  if (quoted) throw new Error('CSV contains an unterminated quoted field');
  if (cell || row.length) {
    row.push(cell.trim());
    rows.push(row);
  }
  if (rows.length > MAX_MEMBER_FEE_CSV_ROWS)
    throw new Error(
      `CSV cannot contain more than ${MAX_MEMBER_FEE_CSV_ROWS} rows`
    );
  return rows;
}
