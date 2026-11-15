import { createHmac, randomBytes, randomInt } from 'node:crypto';
import { SESClient, SendEmailCommand } from '@aws-sdk/client-ses';
import { createAdminClient, createClient } from '@/lib/supabase';
import { checkRateLimit, clientIp } from '@/lib/rate-limit';

export const UNKNOWN_MEMBER_MESSAGE =
  'We could not find your information. Please contact EBMB for help.';

export const normalizeFeeEmail = (email: string) => email.trim().toLowerCase();

export const memberFeeAdminPath = (suffix = '') => `/admin${suffix}`;

export const memberFeeLoginPath = (nextPath: string) =>
  `/login?nextUrl=${encodeURIComponent(nextPath)}`;

export const MEMBER_FEE_CHALLENGE_TTL_SECONDS = 15 * 60;
export const MEMBER_FEE_MAX_PROOFS = 3;
export const MEMBER_FEE_MAX_PROOF_BYTES = 5 * 1024 * 1024;
export const MEMBER_FEE_BUSINESS_TIME_ZONE = 'Asia/Ho_Chi_Minh';
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function isMemberFeeUuid(value: unknown): value is string {
  return typeof value === 'string' && UUID_PATTERN.test(value);
}

export function isSameOriginMemberFeeMutation(request: Request) {
  let expectedOrigin: string;
  try {
    expectedOrigin = new URL(
      process.env.BASE_URL ?? 'http://localhost:7804'
    ).origin;
  } catch {
    return false;
  }
  const origin = request.headers.get('origin');
  if (origin) return origin === expectedOrigin;
  const referer = request.headers.get('referer');
  if (!referer) return false;
  try {
    return new URL(referer).origin === expectedOrigin;
  } catch {
    return false;
  }
}

export function createMemberFeeCode() {
  return randomInt(100000, 1000000).toString();
}

export function createMemberFeeToken() {
  return randomBytes(32).toString('base64url');
}

export function hashMemberFeeValue(id: string, value: string) {
  const secret =
    process.env.MEMBER_FEE_VERIFICATION_SECRET ??
    (process.env.NODE_ENV === 'development' || process.env.NODE_ENV === 'test'
      ? process.env.SUPABASE_SERVICE_KEY
      : undefined);
  if (!secret || secret.length < 32)
    throw new Error('Member fee verification secret is missing or too weak');
  return createHmac('sha256', secret).update(`${id}:${value}`).digest('hex');
}

export async function checkMemberFeeRateLimit(
  request: Request,
  operation: 'lookup' | 'verify' | 'submit',
  email?: string,
  scope?: string
) {
  const ip = clientIp(request.headers);
  const emailKey = email
    ? normalizeFeeEmail(email)
    : 'challenge:' + (scope ?? 'request');
  const policies =
    operation === 'lookup'
      ? [
          [`lookup:ip:${ip}`, 5, 600],
          [`lookup:email:${normalizeFeeEmail(email ?? '')}`, 5, 600],
        ]
      : operation === 'verify'
        ? [
            [`verify:ip:${ip}`, 10, 600],
            ['verify:email:' + emailKey, 8, 600],
            ['failed-verify:' + ip + ':' + emailKey, 10, 3600],
          ]
        : [[`submit:ip:${ip}`, 10, 3600]];
  const results = await Promise.all(
    policies.map(([key, limit, seconds]) =>
      checkRateLimit(String(key), Number(limit), Number(seconds))
    )
  );
  return {
    allowed: results.every((result) => result.allowed),
    retryAfter: Math.max(...results.map((result) => result.retryAfter)),
  };
}

export async function recordMemberFeeVerificationFailure(
  request: Request,
  email: string
) {
  const ip = clientIp(request.headers);
  await checkRateLimit(
    `failed-verify:${ip}:${normalizeFeeEmail(email)}`,
    10,
    3600
  );
}

export function feeDatabase(client: unknown) {
  // The generated Supabase types are refreshed by `bun db:sb:typegen` after
  // applying the migration. Keeping this boundary server-only avoids leaking
  // the service key while allowing the app to build before typegen runs.
  return client as any;
}

export async function requireMemberFeeManager() {
  const userClient = feeDatabase(await createClient());
  const { data: userData } = await userClient.auth.getUser();
  if (!userData.user) return null;

  // Manager records are server-only; the browser never reads this table.
  const adminClient = feeDatabase(await createAdminClient());
  const { data: role } = await adminClient
    .from('member_fee_managers')
    .select('enabled')
    .eq('user_id', userData.user.id)
    .maybeSingle();

  if (!role?.enabled) return null;
  return { user: userData.user, db: adminClient };
}

export async function getActiveSemester(db?: any) {
  const database = db ?? feeDatabase(await createAdminClient());
  const { data, error } = await database
    .from('member_fee_semesters')
    .select('*')
    .eq('is_active', true)
    .maybeSingle();
  if (error) throw error;
  return data;
}

export async function getMemberFeeQrUrl(
  path: string | null | undefined,
  semesterId: string,
  db?: any
) {
  if (!path || !path.startsWith('qr/' + semesterId + '/')) return null;
  const database = db ?? feeDatabase(await createAdminClient());
  const { data, error } = await database.storage
    .from('member-fee-proofs')
    .createSignedUrl(path, 3600);
  return error ? null : data.signedUrl;
}

export type MemberFeeImageInfo = {
  contentType: 'image/jpeg' | 'image/png' | 'image/webp';
  extension: 'jpg' | 'png' | 'webp';
};

export function isValidProof(file: File) {
  return file.size > 0 && file.size <= MEMBER_FEE_MAX_PROOF_BYTES;
}

export async function getMemberFeeImageInfo(
  file: File
): Promise<MemberFeeImageInfo | null> {
  const bytes = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  const jpeg =
    bytes.length >= 3 &&
    bytes[0] === 0xff &&
    bytes[1] === 0xd8 &&
    bytes[2] === 0xff;
  const png =
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a;
  const webp =
    bytes.length >= 12 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50;
  if (jpeg) return { contentType: 'image/jpeg', extension: 'jpg' };
  if (png) return { contentType: 'image/png', extension: 'png' };
  if (webp) return { contentType: 'image/webp', extension: 'webp' };
  return null;
}

export async function hasValidImageSignature(file: File) {
  return Boolean(await getMemberFeeImageInfo(file));
}

function isValidCalendarDate(value: string) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const [year, month, day] = value.split('-').map(Number);
  const parsed = new Date(Date.UTC(year, month - 1, day));
  return (
    parsed.getUTCFullYear() === year &&
    parsed.getUTCMonth() === month - 1 &&
    parsed.getUTCDate() === day
  );
}

/** HTML datetime-local values are entered in EBMB's business timezone. */
export function businessDateTimeToIso(value: unknown) {
  if (typeof value !== 'string') return null;
  const match = value.match(
    /^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/
  );
  if (!match || !isValidCalendarDate(match[1])) return null;
  const hour = Number(match[2]);
  const minute = Number(match[3]);
  const second = Number(match[4] ?? '0');
  if (hour > 23 || minute > 59 || second > 59) return null;
  return `${match[1]}T${match[2]}:${match[3]}:${String(second).padStart(2, '0')}+07:00`;
}

export function getMemberFeeReminderRecipient(member: {
  last_verified_email_normalized?: string | null;
  oldbies_email_normalized?: string | null;
  newbies_email_normalized?: string | null;
  oldbies_email?: string | null;
  newbies_email?: string | null;
}) {
  return (
    member.last_verified_email_normalized ??
    member.oldbies_email_normalized ??
    member.newbies_email_normalized ??
    member.oldbies_email ??
    member.newbies_email ??
    null
  );
}

export function validateSemesterInput(input: Record<string, unknown>) {
  const name = typeof input.name === 'string' ? input.name.trim() : '';
  const bankName =
    typeof input.bankName === 'string' ? input.bankName.trim() : '';
  const accountNumber =
    typeof input.bankAccountNumber === 'string'
      ? input.bankAccountNumber.trim()
      : '';
  const accountHolder =
    typeof input.accountHolder === 'string' ? input.accountHolder.trim() : '';
  const startDate = typeof input.startDate === 'string' ? input.startDate : '';
  const deadlineAt = businessDateTimeToIso(input.deadlineAt);
  const prefix =
    typeof input.referencePrefix === 'string'
      ? input.referencePrefix.trim().toUpperCase()
      : '';
  const feeAmount = Number(input.feeAmountVnd);
  if (
    !name ||
    !bankName ||
    !accountNumber ||
    !accountHolder ||
    !/^\d{4}-\d{2}-\d{2}$/.test(startDate)
  )
    return 'Name, bank, account number, account holder, and start date are required.';
  if (
    name.length > 120 ||
    bankName.length > 120 ||
    accountNumber.length > 64 ||
    accountHolder.length > 160
  )
    return 'Semester and bank details are too long.';
  const parsedDate = new Date(startDate + 'T00:00:00Z');
  if (
    Number.isNaN(parsedDate.getTime()) ||
    parsedDate.toISOString().slice(0, 10) !== startDate
  )
    return 'Start date must be a valid calendar date.';
  if (!Number.isInteger(feeAmount) || feeAmount <= 0 || feeAmount > 100_000_000)
    return 'Fee must be a valid positive whole number.';
  if (!/^[A-Z0-9-]{2,12}$/.test(prefix))
    return 'Reference prefix must be 2-12 characters using A-Z, 0-9, or hyphens.';
  if (!deadlineAt)
    return 'Payment deadline must be a valid date and time in Asia/Ho_Chi_Minh.';
  if (deadlineAt.slice(0, 10) < startDate)
    return 'Payment deadline cannot be before the collection start date.';
  return null;
}

export type BankConfirmationInput = {
  bankTransactionReference: string;
  statementLocator: string;
  statementPeriodStart: string;
  statementPeriodEnd: string;
  transactionOccurredAt: string;
  receivedAmountVnd: number;
  transferDescription: string;
  counterpartyInformation: string;
  adminNote: string;
  bankComparisonConfirmed: boolean;
  fallbackAttested: boolean;
};

export function parseBankConfirmationInput(
  input: Record<string, unknown>
): { value: BankConfirmationInput | null; error: string | null } {
  const bankTransactionReference =
    typeof input.bankTransactionReference === 'string'
      ? input.bankTransactionReference.trim()
      : '';
  const statementLocator =
    typeof input.statementLocator === 'string'
      ? input.statementLocator.trim()
      : '';
  const statementPeriodStart =
    typeof input.statementPeriodStart === 'string' ? input.statementPeriodStart.trim() : '';
  const statementPeriodEnd =
    typeof input.statementPeriodEnd === 'string' ? input.statementPeriodEnd.trim() : '';
  const transactionOccurredAt = businessDateTimeToIso(
    input.transactionOccurredAt
  );
  const receivedAmountVnd = Number(input.receivedAmountVnd);
  const transferDescription =
    typeof input.transferDescription === 'string'
      ? input.transferDescription.trim()
      : '';
  const counterpartyInformation =
    typeof input.counterpartyInformation === 'string'
      ? input.counterpartyInformation.trim()
      : '';
  const adminNote =
    typeof input.adminNote === 'string' ? input.adminNote.trim() : '';
  const bankComparisonConfirmed = input.bankComparisonConfirmed === true;
  const fallbackAttested = input.fallbackAttested === true;

  if (!transactionOccurredAt || !Number.isInteger(receivedAmountVnd))
    return {
      value: null,
      error: 'Transaction date/time and whole VND amount are required.',
    };
  if (receivedAmountVnd <= 0 || receivedAmountVnd > 1_000_000_000)
    return { value: null, error: 'Received amount is outside the allowed range.' };
  if (!transferDescription || transferDescription.length > 2000)
    return {
      value: null,
      error: 'Transfer description is required and must be 2,000 characters or fewer.',
    };
  if (adminNote.length > 2000)
    return { value: null, error: 'Admin note must be 2,000 characters or fewer.' };
  if (bankTransactionReference.length > 200 || statementLocator.length > 300)
    return { value: null, error: 'Transaction identifier is too long.' };
  if (counterpartyInformation.length > 500)
    return { value: null, error: 'Counterparty information is too long.' };
  if (!bankComparisonConfirmed)
    return {
      value: null,
      error: 'Confirm that the uploaded proof and bank transaction were compared.',
    };
  const validPeriod = (value: string) =>
    /^\d{4}-\d{2}-\d{2}$/.test(value) &&
    !Number.isNaN(new Date(`${value}T00:00:00Z`).getTime()) &&
    new Date(`${value}T00:00:00Z`).toISOString().slice(0, 10) === value;
  if (
    !bankTransactionReference &&
    (!statementLocator || !fallbackAttested || !validPeriod(statementPeriodStart) ||
      !validPeriod(statementPeriodEnd) || statementPeriodEnd < statementPeriodStart)
  )
    return {
      value: null,
      error: 'Without a bank transaction ID, provide an attested statement locator and valid statement period.',
    };
  return {
    value: {
      bankTransactionReference,
      statementLocator,
      statementPeriodStart,
      statementPeriodEnd,
      transactionOccurredAt,
      receivedAmountVnd,
      transferDescription,
      counterpartyInformation,
      adminNote,
      bankComparisonConfirmed,
      fallbackAttested,
    },
    error: null,
  };
}

function emailClient() {
  return new SESClient({
    region: process.env.AWS_REGION,
    credentials:
      process.env.AWS_ACCESS_KEY_ID && process.env.AWS_SECRET_ACCESS_KEY
        ? {
            accessKeyId: process.env.AWS_ACCESS_KEY_ID,
            secretAccessKey: process.env.AWS_SECRET_ACCESS_KEY,
          }
        : undefined,
  });
}

function emailSource() {
  const source = process.env.SOURCE_EMAIL;
  if (!source) throw new Error('Member fee email configuration is incomplete');
  return process.env.SOURCE_NAME
    ? `${process.env.SOURCE_NAME} <${source}>`
    : source;
}

export async function sendMemberFeeRejectionEmail(
  member: {
    full_name: string;
    oldbies_email: string | null;
    newbies_email: string | null;
    reference_code: string;
  },
  reason: string,
  recipientOverride?: string | null
) {
  if (process.env.MEMBER_FEE_EMAIL_ENABLED !== 'true')
    throw new Error('Member fee email delivery is disabled');
  const recipient = recipientOverride ?? member.oldbies_email ?? member.newbies_email;
  if (!recipient)
    throw new Error('Member fee email configuration is incomplete');
  const link = process.env.BASE_URL ?? 'http://localhost:7804';
  await emailClient().send(
    new SendEmailCommand({
      Source: emailSource(),
      Destination: { ToAddresses: [recipient] },
      Message: {
        Subject: { Data: 'NCT: Membership fee proof requires resubmission' },
        Body: {
          Text: {
            Data: `Hello ${member.full_name},\n\nYour submission ${member.reference_code} needs to be resubmitted. Reason: ${reason}\n\nOpen ${link} and upload new transfer proof.`,
          },
        },
      },
    })
  );
}

export async function sendMemberFeeReminderEmail(
  member: { full_name: string; reference_code: string },
  collection: { name: string; deadline_at: string | null },
  recipient: string,
  category: 'unpaid' | 'pending' | 'rejected'
) {
  if (process.env.MEMBER_FEE_EMAIL_ENABLED !== 'true')
    throw new Error('Member fee email delivery is disabled');
  const action =
    category === 'rejected'
      ? 'submit updated transfer proof'
      : category === 'pending'
        ? 'check your payment submission status'
        : 'complete your member-fee payment and submit proof';
  const deadline = collection.deadline_at
    ? ` The collection deadline is ${new Intl.DateTimeFormat('en-GB', {
        dateStyle: 'medium',
        timeStyle: 'short',
        timeZone: MEMBER_FEE_BUSINESS_TIME_ZONE,
      }).format(new Date(collection.deadline_at))} (Asia/Ho_Chi_Minh).`
    : '';
  await emailClient().send(
    new SendEmailCommand({
      Source: emailSource(),
      Destination: { ToAddresses: [recipient] },
      Message: {
        Subject: { Data: 'NCT: Member fee reminder' },
        Body: {
          Text: {
            Data: `Hello ${member.full_name},\n\nThis is a reminder for ${collection.name}. Please ${action}.${deadline}\n\nYour member payment reference is ${member.reference_code}. Open ${process.env.BASE_URL ?? 'http://localhost:7804'} to view payment instructions and your status.`,
          },
        },
      },
    })
  );
}

export async function sendMemberFeeVerificationEmail(
  recipient: string,
  code: string
) {
  if (process.env.MEMBER_FEE_EMAIL_ENABLED !== 'true')
    throw new Error('Member fee email delivery is disabled');
  await emailClient().send(
    new SendEmailCommand({
      Source: emailSource(),
      Destination: { ToAddresses: [recipient] },
      Message: {
        Subject: { Data: 'NCT: Verify your member fee submission' },
        Body: {
          Text: {
            Data: `Your NCT member fee verification code is ${code}. It expires in 15 minutes. If you did not request this code, you can ignore this email.`,
          },
        },
      },
    })
  );
}
