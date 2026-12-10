export class BankError extends Error {
  constructor(code, message, status = 502) { super(message); this.code = code; this.status = status; }
}

const messages = {
  ITEM_LOGIN_REQUIRED: 'Your bank needs authorization again. Reconnect this bank.',
  PENDING_EXPIRATION: 'Bank authorization is expiring. Reconnect this bank.',
  INVALID_CREDENTIALS: 'The backend Plaid credentials were rejected. Check the backend configuration.',
  INVALID_ACCESS_TOKEN: 'This bank connection is no longer valid. Reconnect it.',
  PRODUCT_NOT_READY: 'The bank is still preparing transaction history. Try again shortly.',
  INSTITUTION_DOWN: 'The bank is temporarily unavailable. Your saved data is unchanged.',
  INSTITUTION_NOT_RESPONDING: 'The bank is not responding. Try again later.',
  RATE_LIMIT_EXCEEDED: 'The bank provider request limit was reached. Try again later.',
  TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION: 'Bank data changed during download. Retry the complete sync.',
};

export class PlaidClient {
  constructor({clientId, secret, environment, fetchImpl = fetch}) {
    if (!['sandbox', 'production'].includes(environment)) throw new Error('PLAID_ENV must be sandbox or production.');
    if (!clientId || !secret) throw new Error('Plaid credentials are required.');
    this.clientId = clientId; this.secret = secret; this.environment = environment; this.fetchImpl = fetchImpl;
  }
  async call(endpoint, payload = {}) {
    let response;
    try {
      response = await this.fetchImpl(`https://${this.environment}.plaid.com${endpoint}`, {
        method: 'POST', redirect: 'error', signal: AbortSignal.timeout(30000),
        headers: {'Content-Type': 'application/json', 'Plaid-Version': '2020-09-14'},
        body: JSON.stringify({...payload, client_id: this.clientId, secret: this.secret}),
      });
      const reader = response.body.getReader();
      const chunks = []; let length = 0;
      try {
        for (;;) {
          const {done, value} = await reader.read(); if (done) break;
          length += value.length;
          if (length > 20 * 1024 * 1024) throw new Error('Response too large');
          chunks.push(Buffer.from(value));
        }
      } finally { await reader.cancel().catch(() => {}); }
      const data = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (!response.ok) {
        const code = typeof data.error_code === 'string' ? data.error_code : 'PROVIDER_ERROR';
        // Never forward upstream bodies, URLs, secrets or raw error messages.
        throw new BankError(code, messages[code] || 'The bank provider could not complete this request. Check your provider dashboard.');
      }
      return data;
    } catch (error) {
      if (error instanceof BankError) throw error;
      throw new BankError('PROVIDER_UNAVAILABLE', 'The bank provider could not be reached or returned invalid data. Try again later.');
    }
  }
}

export function cents(value) {
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new BankError('INVALID_BANK_DATA', 'The bank did not provide a usable balance or amount.');
  const match = /^(-?)(\d+)(?:\.(\d{1,2}))?$/.exec(String(value));
  if (!match) throw new BankError('INVALID_BANK_DATA', 'The bank returned an unsupported monetary precision.');
  const amount = BigInt(match[2]) * 100n + BigInt((match[3] || '').padEnd(2, '0'));
  if (amount > 999999999999n) throw new BankError('INVALID_BANK_DATA', 'The bank amount exceeds the supported range.');
  return Number(match[1] ? -amount : amount);
}

function identifier(value) {
  if (typeof value !== 'string' || !value.length || value.length > 256 || /[\x00-\x1f]/.test(value)) throw new BankError('INVALID_BANK_DATA', 'The bank returned an invalid identifier.');
  return value;
}
function label(value, fallback, max = 200) {
  return (typeof value === 'string' ? value : fallback).replace(/[\x00-\x1f\x7f]/g, ' ').trim().slice(0, max) || fallback;
}

export function normalizedAccounts(accounts, institution, bankUpdatedAt, selectedIds = null) {
  const result = []; const warnings = [];
  if (!Array.isArray(accounts)) throw new BankError('INVALID_BANK_DATA', 'Bank accounts are missing.');
  const seen = new Set();
  for (const account of accounts) {
    const id = identifier(account?.account_id);
    if (seen.has(id)) throw new BankError('INVALID_BANK_DATA', 'The bank returned duplicate accounts.');
    seen.add(id);
    const selected = selectedIds?.has(id);
    const currency = account.balances?.iso_currency_code;
    const kind = account.type === 'credit' && account.subtype === 'credit card' ? 'creditCard'
      : account.type === 'depository' && account.subtype === 'checking' ? 'checking'
      : account.type === 'depository' && account.subtype === 'savings' ? 'savings'
      : account.type === 'loan' ? 'liability' : null;
    if (currency !== 'USD' || !kind) {
      if (selected) throw new BankError('ACCOUNT_CHANGED', 'A selected account is no longer a supported USD checking, savings, credit-card or loan account. Saved data and the sync cursor are unchanged.');
      warnings.push(`${label(account.name, 'Account', 100)} was skipped: only USD checking, savings, credit cards and loans are supported.`); continue;
    }
    if (selectedIds && !selected) continue;
    if (account.balances.current == null) {
      if (selected) throw new BankError('BALANCE_UNAVAILABLE', 'A selected bank account has no current balance. Try again later.');
      warnings.push(`${label(account.name, 'Account', 100)} has no current balance and cannot be selected yet.`); continue;
    }
    // Plaid reports positive current balances as money owed for both credit
    // cards and loans. A negative provider balance is an overpayment/credit;
    // negate it rather than taking its absolute value.
    const debt = kind === 'creditCard' || kind === 'liability';
    const signed = cents(account.balances.current) * (debt ? -1 : 1) || 0;
    result.push({id, name: label(account.name, 'Bank account', 100), institution: label(institution, 'Connected bank', 100),
      currency, kind, balanceMinor: signed,
      // Remaining card/loan borrowing capacity is not spendable cash.
      availableBalanceMinor: !debt && account.balances.available != null ? cents(account.balances.available) : null,
      // Loan balances are usable even when the institution has no supported
      // Transactions feed. Never fabricate loan activity to match a balance.
      supportsTransactions: kind !== 'liability',
      balanceAt: bankUpdatedAt || null, transactions: [], removedTransactionIds: [], transactionsComplete: false});
  }
  if (selectedIds && [...selectedIds].some(id => !seen.has(id))) throw new BankError('ACCOUNT_CHANGED', 'A selected bank account is missing. Review your bank connection; saved data and the sync cursor are unchanged.');
  return {accounts: result, warnings};
}

function calendarDate(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(`${value}T00:00:00.000Z`);
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value;
}

// Display categories from Plaid's PFC v1/v2 taxonomy. These labels do not
// determine cash-flow kind or override a locally corrected category.
// https://plaid.com/documents/pfc-taxonomy-all.csv
const primaryCategories = new Map(Object.entries({
  INCOME: 'Income', LOAN_DISBURSEMENTS: 'Loan proceeds', LOAN_PAYMENTS: 'Loan payments',
  TRANSFER_IN: 'Transfers', TRANSFER_OUT: 'Transfers', BANK_FEES: 'Bank fees',
  ENTERTAINMENT: 'Entertainment', FOOD_AND_DRINK: 'Food & Drink',
  GENERAL_MERCHANDISE: 'Shopping', GENERAL_SERVICES: 'Services',
  GOVERNMENT_AND_NON_PROFIT: 'Government & Nonprofit', HOME_IMPROVEMENT: 'Home improvement',
  MEDICAL: 'Health', PERSONAL_CARE: 'Personal care', RENT_AND_UTILITIES: 'Rent & Utilities',
  TRANSPORTATION: 'Transportation', TRAVEL: 'Travel',
}));

const detailedCategories = new Map(Object.entries({
  INCOME_WAGES: 'Salary', INCOME_SALARY: 'Salary', INCOME_CONTRACTOR: 'Freelance',
  INCOME_GIG_ECONOMY: 'Gig income', INCOME_INTEREST_EARNED: 'Interest',
  INCOME_DIVIDENDS: 'Dividends', INCOME_RENTAL: 'Rental income',
  INCOME_RETIREMENT_PENSION: 'Retirement income', INCOME_TAX_REFUND: 'Tax refunds',
  INCOME_CHILD_SUPPORT: 'Child support', INCOME_UNEMPLOYMENT: 'Unemployment benefits',
  INCOME_LONG_TERM_DISABILITY: 'Disability benefits', INCOME_MILITARY: 'Veterans benefits',
  INCOME_OTHER: 'Other income', INCOME_OTHER_INCOME: 'Other income',
  TRANSFER_IN_CASH_ADVANCES_AND_LOANS: 'Loan proceeds',
  TRANSFER_IN_DEPOSIT: 'Cash deposits', TRANSFER_OUT_WITHDRAWAL: 'Cash withdrawals',
  TRANSFER_IN_SAVINGS: 'Savings transfers', TRANSFER_OUT_SAVINGS: 'Savings transfers',
  TRANSFER_IN_INVESTMENT_AND_RETIREMENT_FUNDS: 'Investment transfers',
  TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS: 'Investment transfers',
  TRANSFER_OUT_CRYPTO: 'Crypto transfers',
  LOAN_PAYMENTS_CREDIT_CARD_PAYMENT: 'Credit card payments',
  LOAN_PAYMENTS_CAR_PAYMENT: 'Auto payments', LOAN_PAYMENTS_MORTGAGE_PAYMENT: 'Mortgage',
  LOAN_PAYMENTS_STUDENT_LOAN_PAYMENT: 'Student loans',
  BANK_FEES_INTEREST_CHARGE: 'Interest charges',
  FOOD_AND_DRINK_GROCERIES: 'Groceries', FOOD_AND_DRINK_COFFEE: 'Coffee',
  FOOD_AND_DRINK_RESTAURANT: 'Restaurants', FOOD_AND_DRINK_FAST_FOOD: 'Restaurants',
  FOOD_AND_DRINK_BEER_WINE_AND_LIQUOR: 'Alcohol',
  FOOD_AND_DRINK_VENDING_MACHINES: 'Snacks',
  GENERAL_MERCHANDISE_BOOKSTORES_AND_NEWSSTANDS: 'Books',
  GENERAL_MERCHANDISE_CLOTHING_AND_ACCESSORIES: 'Clothing',
  GENERAL_MERCHANDISE_ELECTRONICS: 'Electronics',
  GENERAL_MERCHANDISE_GIFTS_AND_NOVELTIES: 'Gifts',
  GENERAL_MERCHANDISE_OFFICE_SUPPLIES: 'Office supplies',
  GENERAL_MERCHANDISE_PET_SUPPLIES: 'Pets',
  GENERAL_MERCHANDISE_SPORTING_GOODS: 'Sports & Outdoors',
  GENERAL_MERCHANDISE_TOBACCO_AND_VAPE: 'Tobacco',
  HOME_IMPROVEMENT_FURNITURE: 'Furniture',
  MEDICAL_DENTAL_CARE: 'Dental care', MEDICAL_EYE_CARE: 'Eye care',
  MEDICAL_PHARMACIES_AND_SUPPLEMENTS: 'Pharmacy', MEDICAL_VETERINARY_SERVICES: 'Pets',
  PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS: 'Fitness',
  PERSONAL_CARE_LAUNDRY_AND_DRY_CLEANING: 'Laundry',
  GENERAL_SERVICES_AUTOMOTIVE: 'Auto maintenance', GENERAL_SERVICES_CHILDCARE: 'Childcare',
  GENERAL_SERVICES_EDUCATION: 'Education', GENERAL_SERVICES_INSURANCE: 'Insurance',
  GENERAL_SERVICES_ACCOUNTING_AND_FINANCIAL_PLANNING: 'Professional services',
  GENERAL_SERVICES_CONSULTING_AND_LEGAL: 'Professional services',
  GENERAL_SERVICES_POSTAGE_AND_SHIPPING: 'Shipping', GENERAL_SERVICES_STORAGE: 'Storage',
  GOVERNMENT_AND_NON_PROFIT_DONATIONS: 'Donations',
  GOVERNMENT_AND_NON_PROFIT_TAX_PAYMENT: 'Taxes',
  TRANSPORTATION_GAS: 'Fuel', TRANSPORTATION_PARKING: 'Parking & Tolls',
  TRANSPORTATION_TOLLS: 'Parking & Tolls', TRANSPORTATION_PUBLIC_TRANSIT: 'Public transit',
  TRANSPORTATION_TAXIS_AND_RIDE_SHARES: 'Rideshare',
  TRAVEL_FLIGHTS: 'Flights', TRAVEL_LODGING: 'Lodging', TRAVEL_RENTAL_CARS: 'Car rentals',
  RENT_AND_UTILITIES_RENT: 'Rent', RENT_AND_UTILITIES_GAS_AND_ELECTRICITY: 'Utilities',
  RENT_AND_UTILITIES_INTERNET_AND_CABLE: 'Utilities', RENT_AND_UTILITIES_TELEPHONE: 'Utilities',
  RENT_AND_UTILITIES_SEWAGE_AND_WASTE_MANAGEMENT: 'Utilities',
  RENT_AND_UTILITIES_WATER: 'Utilities', RENT_AND_UTILITIES_OTHER_UTILITIES: 'Utilities',
}));

function categoryLabel(primary, detailed) {
  if (!/^[A-Z][A-Z0-9_]{0,127}$/.test(primary)) return null;
  // A mismatched detailed code cannot silently borrow a different primary.
  const known = detailed.startsWith(`${primary}_`) ? detailedCategories.get(detailed) : null;
  return known || primaryCategories.get(primary) ||
    label(primary.toLowerCase().split('_').filter(Boolean)
      .map(word => word[0].toUpperCase() + word.slice(1)).join(' '), 'Uncategorized', 80);
}

export function normalizeTransaction(transaction) {
  const id = identifier(transaction.transaction_id);
  const accountId = identifier(transaction.account_id);
  if (transaction.iso_currency_code !== 'USD') throw new BankError('INVALID_BANK_DATA', 'A transaction is not in USD; the update was not imported.');
  if (!calendarDate(transaction.date)) throw new BankError('INVALID_BANK_DATA', 'A bank transaction has no valid calendar date.');
  const amountMinor = -cents(transaction.amount) || 0;
  const pfc = transaction.personal_finance_category || {};
  const primary = typeof pfc.primary === 'string' ? pfc.primary : '';
  const detailed = typeof pfc.detailed === 'string' ? pfc.detailed : '';
  // A bank category is evidence, not a reason to infer transfers by amount.
  const trusted = ['HIGH', 'VERY_HIGH'].includes(pfc.confidence_level);
  let kindHint = null;
  if (trusted && (['TRANSFER_IN', 'TRANSFER_OUT', 'LOAN_DISBURSEMENTS'].includes(primary) || detailed === 'LOAN_PAYMENTS_CREDIT_CARD_PAYMENT')) kindHint = 'transfer';
  else if (trusted && primary === 'INCOME') kindHint = 'income';
  else if (trusted && ['BANK_FEES', 'ENTERTAINMENT', 'FOOD_AND_DRINK', 'GENERAL_MERCHANDISE', 'GENERAL_SERVICES', 'GOVERNMENT_AND_NON_PROFIT', 'HOME_IMPROVEMENT', 'MEDICAL', 'PERSONAL_CARE', 'RENT_AND_UTILITIES', 'TRANSPORTATION', 'TRAVEL'].includes(primary)) kindHint = 'expense';
  return {accountId, id, occurredOn: transaction.date, amountMinor,
    // The original description carries refund/payment clues that an enriched
    // merchant name can conceal. Keep it for classification and auditability.
    description: label(transaction.name || transaction.merchant_name, 'Bank transaction'), isPending: transaction.pending === true,
    replacesPendingId: transaction.pending_transaction_id ? identifier(transaction.pending_transaction_id) : null,
    kindHint, categoryHint: categoryLabel(primary, detailed)};
}

/** Cursor belongs to the client database. A lost response can be retried from
 * the same cursor without losing updates. No ledger is retained by the server. */
export async function downloadDelta(plaid, token, originalCursor, selectedIds = null) {
  for (let restart = 0; restart < 3; restart++) {
    let cursor = originalCursor || undefined;
    const changes = new Map(); const removals = new Map(); let status;
    try {
      for (let page = 0; page < 200; page++) {
        const data = await plaid.call('/transactions/sync', {access_token: token, cursor, count: 500});
        if (!Array.isArray(data.added) || !Array.isArray(data.modified) || !Array.isArray(data.removed) || typeof data.next_cursor !== 'string' || typeof data.has_more !== 'boolean') throw new BankError('INVALID_BANK_DATA', 'The bank returned an incomplete update.');
        for (const raw of [...data.added, ...data.modified]) {
          const accountId = identifier(raw?.account_id);
          if (selectedIds && !selectedIds.has(accountId)) continue;
          const value = normalizeTransaction(raw);
          const key = JSON.stringify([value.accountId, value.id]);
          changes.set(key, value); removals.delete(key);
        }
        for (const raw of data.removed) {
          const accountId = identifier(raw?.account_id);
          if (selectedIds && !selectedIds.has(accountId)) continue;
          const id = identifier(raw.transaction_id); const key = JSON.stringify([accountId, id]);
          changes.delete(key); removals.set(key, {id, accountId});
        }
        status = data.transactions_update_status;
        if (data.has_more && cursor === data.next_cursor) throw new BankError('INVALID_BANK_DATA', 'The bank sync cursor did not advance.');
        cursor = data.next_cursor;
        if (!cursor) throw new BankError('PRODUCT_NOT_READY', messages.PRODUCT_NOT_READY);
        if (!data.has_more) return {changes: [...changes.values()], removals: [...removals.values()], nextCursor: cursor, status};
      }
      throw new BankError('HISTORY_TOO_LARGE', 'The bank history exceeds this preview’s import limit.');
    } catch (error) {
      if (error.code !== 'TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION' || restart === 2) throw error;
    }
  }
}
