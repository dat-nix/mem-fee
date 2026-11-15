import { expect, it } from 'vitest';
import {
  hasValidImageSignature,
  isValidProof,
  normalizeFeeEmail,
  parseBankConfirmationInput,
  validateSemesterInput,
} from '@/lib/member-fee';

it('normalizes lookup emails consistently', () => {
  expect(normalizeFeeEmail('  MEMBER@Example.COM ')).toBe('member@example.com');
});

it('requires a scoped statement period for fallback transaction evidence', () => {
  const fallback = {
    bankTransactionReference: '',
    statementLocator: 'statement-row-7',
    transactionOccurredAt: '2026-11-15T09:30',
    receivedAmountVnd: 120000,
    transferDescription: 'TEST-REFERENCE',
    counterpartyInformation: 'Member transfer',
    bankComparisonConfirmed: true,
    fallbackAttested: true,
  };
  expect(parseBankConfirmationInput(fallback).value).toBeNull();
  expect(
    parseBankConfirmationInput({
      ...fallback,
      statementPeriodStart: '2026-11-01',
      statementPeriodEnd: '2026-11-30',
    }).value?.statementLocator
  ).toBe('statement-row-7');
  expect(
    parseBankConfirmationInput({
      ...fallback,
      bankTransactionReference: 'BANK-TX-1',
      statementLocator: '',
      fallbackAttested: false,
    }).value?.bankTransactionReference
  ).toBe('BANK-TX-1');
});

it('validates semester settings before persistence', () => {
  expect(
    validateSemesterInput({
      name: 'Fall 2026',
      feeAmountVnd: 120000,
      bankName: 'Test Bank',
      bankAccountNumber: '123',
      accountHolder: 'NCT',
      startDate: '2026-09-01',
      deadlineAt: '2026-12-01T23:59',
      referencePrefix: 'NCT',
    })
  ).toBeNull();
  expect(
    validateSemesterInput({
      name: 'Invalid',
      feeAmountVnd: -1,
      referencePrefix: '!',
    })
  ).toBeTruthy();
});

it('rejects spoofed or oversized proof files', async () => {
  const fake = new File(
    [new TextEncoder().encode('<html>not an image</html>')],
    'proof.png',
    { type: 'image/png' }
  );
  expect(isValidProof(fake)).toBe(true);
  expect(await hasValidImageSignature(fake)).toBe(false);
  const oversized = new File(
    [new Uint8Array(5 * 1024 * 1024 + 1)],
    'proof.png',
    { type: 'image/png' }
  );
  expect(isValidProof(oversized)).toBe(false);

  const shortPng = new File(
    [new Uint8Array([0x89, 0x50, 0x4e, 0x47])],
    'short.png',
    { type: 'image/png' }
  );
  expect(await hasValidImageSignature(shortPng)).toBe(false);
});
