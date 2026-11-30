import { expect, it } from 'vitest';
import {
  getMemberFeeImportFailureMessage,
  MEMBER_FEE_CSV_HEADERS,
  MAX_MEMBER_FEE_CSV_ROWS,
  normalizeMemberFeeSpreadsheetRows,
  parseMemberFeeCsv,
  prepareMemberFeeImportRows,
} from '@/lib/member-fee-csv';
import { getSafeInternalPath } from '@/lib/safe-redirect';

it('bounds Member Fee CSV rows and fields before import work', () => {
  expect(() => parseMemberFeeCsv(`"${'x'.repeat(2001)}"`)).toThrow(
    'CSV field is too long'
  );
  expect(() =>
    parseMemberFeeCsv(
      Array.from({ length: MAX_MEMBER_FEE_CSV_ROWS + 1 }, () => 'x').join('\n')
    )
  ).toThrow('CSV cannot contain more than');
  expect(() => parseMemberFeeCsv('"unterminated')).toThrow(
    'unterminated quoted field'
  );
});

it('normalizes Excel roster headers and dates into the import shape', () => {
  const rows = normalizeMemberFeeSpreadsheetRows([
    ['No', 'Email (Oldbies)', 'Email (Newbies)', 'Full Name', 'DOB(dd/mm/year)', 'Role', 'Department', 'School', 'Major', 'Phone Number', 'Link Facebook', 'Note'],
    ['1', 'member@example.test', '', 'Member One', new Date('2000-02-29T00:00:00.000Z'), 'Student', '', '', '', '', '', ''],
  ]);

  expect(rows[0]).toEqual(MEMBER_FEE_CSV_HEADERS);
  expect(rows[1]?.[4]).toBe('2000-02-29');
});

it('rejects client-controlled external login destinations', () => {
  expect(getSafeInternalPath('https://evil.example')).toBe('/');
  expect(getSafeInternalPath('//evil.example')).toBe('/');
});

it('keeps database details out of import failure messages', () => {
  const message = getMemberFeeImportFailureMessage();
  expect(message).not.toContain('member_fee_members');
  expect(message).not.toContain('duplicate key');
  expect(message).not.toContain('@');
});

const csvRow = (values: Partial<Record<number, string>> = {}) => {
  const row = Array.from({ length: 12 }, () => '');
  for (const [index, value] of Object.entries(values))
    if (value !== undefined) row[Number(index)] = value;
  return row;
};

it('uses one prepared payload for the previewed member fields and generated reference', () => {
  const prepared = prepareMemberFeeImportRows(
    [csvRow({ 0: 'STG-1', 1: '  Member@Example.test ', 3: ' Test Member ', 4: '2000-02-29', 5: 'Student' })],
    {
      semesterId: '11111111-1111-4111-8111-111111111114',
      referencePrefix: 'STG',
      existingEmails: new Set(),
      existingReferences: new Set(),
      makeReference: () => 'STG-0123456789',
    }
  )[0];

  expect(prepared.valid).toBe(true);
  expect(prepared.fullName).toBe(prepared.payload.full_name);
  expect(prepared.oldbiesEmail).toBe(prepared.payload.oldbies_email);
  expect(prepared.referenceCode).toBe(prepared.payload.reference_code);
  expect(prepared.payload.semester_id).toBe('11111111-1111-4111-8111-111111111114');
  expect(prepared.payload.dob).toBe('2000-02-29');
});

it('reports actionable validation errors for malformed, duplicate and existing roster values', () => {
  const rows = prepareMemberFeeImportRows(
    [
      csvRow({ 0: '1', 1: 'bad-email', 3: 'Nope', 4: '2025-02-29' }),
      csvRow({ 0: '2', 1: 'same@example.test', 3: 'Member Two', 4: '2025-02-30' }),
      csvRow({ 0: '3', 2: 'SAME@example.test', 3: 'Member Three' }),
      csvRow({ 0: '4', 1: 'taken@example.test', 3: '' }),
    ],
    {
      semesterId: '11111111-1111-4111-8111-111111111114',
      referencePrefix: 'STG',
      existingEmails: new Set(['taken@example.test']),
      existingReferences: new Set(),
      makeReference: (() => {
        let sequence = 0;
        return () => `STG-${String(++sequence).padStart(10, '0')}`;
      })(),
    }
  );

  expect(rows[0].errors).toContain('Email address is invalid.');
  expect(rows[0].errors).toContain('DOB must use a real YYYY-MM-DD date.');
  expect(rows[2].errors).toContain('Duplicate email in this CSV: same@example.test');
  expect(rows[3].errors).toContain('Full name is required.');
  expect(rows[3].errors.some((error) => error.includes('already belongs'))).toBe(true);
  expect(rows.every((row) => !row.valid)).toBe(true);
});

it('allocates preview references that do not collide with roster or batch references', () => {
  const candidates = ['STG-AAAAAAAAAA', 'STG-BBBBBBBBBB', 'STG-BBBBBBBBBB', 'STG-CCCCCCCCCC'];
  const rows = prepareMemberFeeImportRows(
    [csvRow({ 1: 'one@example.test', 3: 'One' }), csvRow({ 1: 'two@example.test', 3: 'Two' })],
    {
      semesterId: '11111111-1111-4111-8111-111111111114',
      referencePrefix: 'STG',
      existingEmails: new Set(),
      existingReferences: new Set(['STG-AAAAAAAAAA']),
      makeReference: () => candidates.shift() ?? 'STG-FALLBACK001',
    }
  );
  expect(rows.map((row) => row.referenceCode)).toEqual([
    'STG-BBBBBBBBBB',
    'STG-CCCCCCCCCC',
  ]);
  expect(rows.every((row) => row.payload.reference_code === row.referenceCode)).toBe(true);
});
