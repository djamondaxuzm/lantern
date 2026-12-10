import test from 'node:test';
import assert from 'node:assert/strict';
import {BankError, PlaidClient, cents, normalizedAccounts, normalizeTransaction, downloadDelta} from '../plaid.mjs';
import {account, transaction, page, now} from './helpers.mjs';

test('money and signs are exact; refunds remain spending credits and card balances are liabilities', () => {
  assert.equal(cents(19.99), 1999);
  assert.equal(cents(-0.01), -1);
  for (const value of [NaN, Infinity, 0.001, '1.00', 10000000000]) assert.throws(() => cents(value), BankError);
  const pfc = {primary: 'GENERAL_MERCHANDISE', confidence_level: 'VERY_HIGH'};
  const refund = normalizeTransaction(transaction('refund', {amount: -19.99, name: 'REFUND FROM SHOP', merchant_name: 'Shop', personal_finance_category: pfc}));
  assert.equal(refund.amountMinor, 1999);
  assert.equal(refund.kindHint, 'expense');
  assert.equal(refund.description, 'REFUND FROM SHOP');
  const cards = normalizedAccounts([account('card', {type: 'credit', subtype: 'credit card', balances: {current: 123.45, available: 9000, iso_currency_code: 'USD'}})], 'Bank', now);
  assert.equal(cards.accounts[0].balanceMinor, -12345);
  assert.equal(cards.accounts[0].availableBalanceMinor, null);
  const signedBalances = normalizedAccounts([
    account('overpaid-card', {type: 'credit', subtype: 'credit card', balances: {current: -25, available: 9000, iso_currency_code: 'USD'}}),
    account('overdraft', {balances: {current: -25, available: -25, iso_currency_code: 'USD'}}),
  ], 'Bank', now);
  assert.equal(signedBalances.accounts[0].balanceMinor, 2500);
  assert.equal(signedBalances.accounts[1].balanceMinor, -2500);
});

test('explicit provider categories identify transfers; ambiguous/new categories remain unclassified', () => {
  for (const pfc of [{primary: 'TRANSFER_OUT'}, {primary: 'LOAN_PAYMENTS', detailed: 'LOAN_PAYMENTS_CREDIT_CARD_PAYMENT'}]) {
    assert.equal(normalizeTransaction(transaction('t', {personal_finance_category: {...pfc, confidence_level: 'HIGH'}})).kindHint, 'transfer');
  }
  for (const pfc of [{primary: 'TRANSFER_OUT', confidence_level: 'LOW'}, {primary: 'FUTURE_CATEGORY', confidence_level: 'HIGH'}, {primary: 'LOAN_PAYMENTS', confidence_level: 'HIGH'}]) {
    assert.equal(normalizeTransaction(transaction('t', {personal_finance_category: pfc})).kindHint, null);
  }
  assert.equal(normalizeTransaction(transaction('t', {amount: 0, pending: true})).amountMinor, 0);
});

test('bank dates are real calendar dates, independent of local timezone', () => {
  assert.equal(normalizeTransaction(transaction('t', {date: '2024-02-29'})).occurredOn, '2024-02-29');
  for (const date of ['2026-02-29', '2026-02-31', '2026-13-01', '2026-01-00', '2026-12-03T00:00:00Z', '12/03/2026']) assert.throws(() => normalizeTransaction(transaction('t', {date})), /calendar date/);
});

test('pagination mutation restarts from original cursor and discards the failed attempt', async () => {
  const cursors = []; let attempt = 0;
  const plaid = {async call(endpoint, payload) {
    cursors.push(payload.cursor);
    if (cursors.length === 1) return page({added: [transaction('discarded')], next_cursor: 'page-1', has_more: true});
    if (cursors.length === 2) throw new BankError('TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION', 'synthetic');
    if (attempt++ === 0) return page({added: [transaction('kept'), transaction('remove')], next_cursor: 'page-2', has_more: true});
    return page({modified: [transaction('kept', {amount: 23})], removed: [{account_id: 'checking', transaction_id: 'remove'}], next_cursor: 'done'});
  }};
  const delta = await downloadDelta(plaid, 'synthetic-access', 'original');
  assert.deepEqual(cursors, ['original', 'page-1', 'original', 'page-2']);
  assert.deepEqual(delta.changes.map(row => [row.id, row.amountMinor]), [['kept', -2300]]);
  assert.deepEqual(delta.removals, [{id: 'remove', accountId: 'checking'}]);
  assert.equal(delta.nextCursor, 'done');
});

test('delta detects stalled cursors, bounds mutation retries, and reports unready history', async () => {
  await assert.rejects(downloadDelta({call: async () => page({has_more: true, next_cursor: 'same'})}, 'token', 'same'), /did not advance/);
  await assert.rejects(downloadDelta({call: async () => page({next_cursor: '', transactions_update_status: 'NOT_READY'})}, 'token'), error => error.code === 'PRODUCT_NOT_READY');
  let count = 0;
  await assert.rejects(downloadDelta({call: async () => {count++; throw new BankError('TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION', 'retry');}}, 'token'), error => error.code === 'TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION');
  assert.equal(count, 3);
});

test('Plaid transport fixes origin/version, rejects redirects, and redacts provider failures', async () => {
  let captured;
  const client = new PlaidClient({clientId: 'synthetic-client', secret: 'synthetic-secret', environment: 'sandbox', fetchImpl: async (url, options) => {
    captured = {url, options};
    return new Response(JSON.stringify({error_code: 'INVALID_CREDENTIALS', error_message: 'leaked upstream secret synthetic-secret'}), {status: 400});
  }});
  await assert.rejects(client.call('/accounts/get', {client_id: 'override', access_token: 'synthetic-access'}), error => error.code === 'INVALID_CREDENTIALS' && !error.message.includes('synthetic-secret'));
  assert.equal(captured.url, 'https://sandbox.plaid.com/accounts/get');
  assert.equal(captured.options.redirect, 'error');
  assert.equal(captured.options.headers['Plaid-Version'], '2020-09-14');
  assert.equal(JSON.parse(captured.options.body).client_id, 'synthetic-client');
  const invalid = new PlaidClient({clientId: 'c', secret: 's', environment: 'sandbox', fetchImpl: async () => new Response('SECRET BROKEN JSON')});
  await assert.rejects(invalid.call('/accounts/get'), error => error.code === 'PROVIDER_UNAVAILABLE' && !error.message.includes('SECRET'));
});

test('Plaid transport bounds provider payloads and cancels oversized streams', async () => {
  let cancelled = false;
  const client = new PlaidClient({clientId: 'c', secret: 's', environment: 'sandbox', fetchImpl: async () => new Response(new ReadableStream({
    pull(controller) {controller.enqueue(new Uint8Array(1024 * 1024));},
    cancel() {cancelled = true;},
  }))});
  await assert.rejects(client.call('/transactions/sync'), error => error.code === 'PROVIDER_UNAVAILABLE');
  assert.equal(cancelled, true);
});


test('a credit union savings balance and loan principal both contribute with exact signs', () => {
  const result = normalizedAccounts([
    account('savings', {subtype: 'savings', balances: {current: 25, available: 25, iso_currency_code: 'USD'}}),
    account('auto-loan', {type: 'loan', subtype: 'auto', balances: {current: 10000, available: 5000, iso_currency_code: 'USD'}}),
  ], 'Synthetic credit union', now);
  assert.equal(result.warnings.length, 0);
  assert.deepEqual(result.accounts.map(row => [row.id, row.kind, row.balanceMinor, row.availableBalanceMinor, row.supportsTransactions]), [
    ['savings', 'savings', 2500, 2500, true],
    ['auto-loan', 'liability', -1000000, null, false],
  ]);
  assert.equal(result.accounts.reduce((total, row) => total + row.balanceMinor, 0), -997500);
  assert(result.accounts.every(row => row.transactions.length === 0 && row.transactionsComplete === false));
});

test('loan balances preserve zero and lender credits without treating available credit as cash', () => {
  for (const subtype of ['auto', 'consumer', 'mortgage', 'student', 'line of credit', 'loan', null]) {
    const result = normalizedAccounts([
      account('zero', {type: 'loan', subtype, balances: {current: 0, available: 10000, iso_currency_code: 'USD'}}),
      account('credit', {type: 'loan', subtype, balances: {current: -25.01, available: 10000, iso_currency_code: 'USD'}}),
    ], 'Synthetic lender', now);
    assert.deepEqual(result.accounts.map(row => [row.kind, row.balanceMinor, row.availableBalanceMinor, row.supportsTransactions]), [
      ['liability', 0, null, false], ['liability', 2501, null, false],
    ]);
    assert.equal(result.warnings.length, 0);
  }
});

test('a selected loan with missing or unsupported balance fails without silently dropping the debt', () => {
  for (const balances of [
    {current: null, available: 5000, iso_currency_code: 'USD'},
    {current: 10000, available: null, iso_currency_code: 'EUR'},
  ]) {
    const raw = account('loan', {type: 'loan', subtype: 'consumer', balances});
    const preview = normalizedAccounts([raw], 'Synthetic lender', now);
    assert.equal(preview.accounts.length, 0);
    assert.equal(preview.warnings.length, 1);
    assert.throws(() => normalizedAccounts([raw], 'Synthetic lender', now, new Set(['loan'])),
      error => ['BALANCE_UNAVAILABLE', 'ACCOUNT_CHANGED'].includes(error.code));
  }
});

test('granular provider categories map to stable human-readable spending groups', () => {
  const cases = [
    ['FOOD_AND_DRINK', 'FOOD_AND_DRINK_GROCERIES', 'Groceries'],
    ['FOOD_AND_DRINK', 'FOOD_AND_DRINK_COFFEE', 'Coffee'],
    ['FOOD_AND_DRINK', 'FOOD_AND_DRINK_RESTAURANT', 'Restaurants'],
    ['FOOD_AND_DRINK', 'FOOD_AND_DRINK_FAST_FOOD', 'Restaurants'],
    ['GENERAL_MERCHANDISE', 'GENERAL_MERCHANDISE_SUPERSTORES', 'Shopping'],
    ['GENERAL_MERCHANDISE', 'GENERAL_MERCHANDISE_ELECTRONICS', 'Electronics'],
    ['RENT_AND_UTILITIES', 'RENT_AND_UTILITIES_RENT', 'Rent'],
    ['RENT_AND_UTILITIES', 'RENT_AND_UTILITIES_WATER', 'Utilities'],
    ['RENT_AND_UTILITIES', 'RENT_AND_UTILITIES_GAS_AND_ELECTRICITY', 'Utilities'],
    ['LOAN_PAYMENTS', 'LOAN_PAYMENTS_MORTGAGE_PAYMENT', 'Mortgage'],
    ['LOAN_PAYMENTS', 'LOAN_PAYMENTS_PERSONAL_LOAN_PAYMENT', 'Loan payments'],
    ['LOAN_PAYMENTS', 'LOAN_PAYMENTS_BNPL', 'Loan payments'],
    ['LOAN_PAYMENTS', 'LOAN_PAYMENTS_CREDIT_CARD_PAYMENT', 'Credit card payments'],
    ['GENERAL_SERVICES', 'GENERAL_SERVICES_INSURANCE', 'Insurance'],
    ['TRANSPORTATION', 'TRANSPORTATION_GAS', 'Fuel'],
    ['MEDICAL', 'MEDICAL_PHARMACIES_AND_SUPPLEMENTS', 'Pharmacy'],
    ['INCOME', 'INCOME_WAGES', 'Salary'],
    ['INCOME', 'INCOME_SALARY', 'Salary'],
    ['INCOME', 'INCOME_CONTRACTOR', 'Freelance'],
    ['INCOME', 'INCOME_INTEREST_EARNED', 'Interest'],
  ];
  for (const [primary, detailed, expected] of cases) {
    const result = normalizeTransaction(transaction('t', {
      personal_finance_category: {primary, detailed, confidence_level: 'HIGH'},
    }));
    assert.equal(result.categoryHint, expected, detailed);
    assert.equal(result.amountMinor, -1234);
  }
  const refund = normalizeTransaction(transaction('refund', {amount: -19.99,
    personal_finance_category: {primary: 'FOOD_AND_DRINK', detailed: 'FOOD_AND_DRINK_GROCERIES', confidence_level: 'HIGH'}}));
  assert.equal(refund.categoryHint, 'Groceries');
  assert.equal(refund.kindHint, 'expense');
  assert.equal(refund.amountMinor, 1999);
});

test('category labels do not promote weak evidence and unknown metadata safely falls back', () => {
  for (const confidence_level of ['MEDIUM', 'LOW', 'UNKNOWN', undefined]) {
    const result = normalizeTransaction(transaction('t', {personal_finance_category: {
      primary: 'FOOD_AND_DRINK', detailed: 'FOOD_AND_DRINK_GROCERIES', confidence_level,
    }}));
    assert.equal(result.categoryHint, 'Groceries');
    assert.equal(result.kindHint, null);
  }
  const unknown = normalizeTransaction(transaction('t', {personal_finance_category: {
    primary: 'FUTURE_CATEGORY', detailed: 'FUTURE_CATEGORY_SOMETHING', confidence_level: 'HIGH',
  }}));
  assert.equal(unknown.categoryHint, 'Future Category');
  assert.equal(unknown.kindHint, null);
  assert.equal(normalizeTransaction(transaction('t', {personal_finance_category: {
    primary: 'FOOD_AND_DRINK', detailed: 'RENT_AND_UTILITIES_RENT', confidence_level: 'HIGH',
  }})).categoryHint, 'Food & Drink');
  for (const primary of [null, 42, {}, [], 'BAD\u0000CATEGORY', 'A'.repeat(129)]) {
    assert.equal(normalizeTransaction(transaction('t', {personal_finance_category: {primary}})).categoryHint, null);
  }
  assert.equal(normalizeTransaction(transaction('t', {personal_finance_category: {
    primary: 'GENERAL_MERCHANDISE', detailed: 42,
  }})).categoryHint, 'Shopping');
});

test('trusted v2 loan proceeds and reversals are transfers, while repayments and weak evidence stay distinct', () => {
  for (const confidence_level of ['HIGH', 'VERY_HIGH']) {
    for (const amount of [-10000, 10000]) {
      const result = normalizeTransaction(transaction('loan', {amount, personal_finance_category: {
        primary: 'LOAN_DISBURSEMENTS', detailed: 'LOAN_DISBURSEMENTS_PERSONAL', confidence_level,
      }}));
      assert.equal(result.kindHint, 'transfer');
      assert.equal(result.categoryHint, 'Loan proceeds');
      assert.equal(result.amountMinor, -amount * 100);
    }
  }
  for (const confidence_level of ['LOW', 'MEDIUM', 'UNKNOWN', undefined]) {
    const result = normalizeTransaction(transaction('loan', {amount: -10000, personal_finance_category: {
      primary: 'LOAN_DISBURSEMENTS', detailed: 'LOAN_DISBURSEMENTS_PERSONAL', confidence_level,
    }}));
    assert.equal(result.kindHint, null);
    assert.equal(result.categoryHint, 'Loan proceeds');
  }
  for (const detailed of ['LOAN_PAYMENTS_PERSONAL_LOAN_PAYMENT', 'LOAN_PAYMENTS_MORTGAGE_PAYMENT', 'LOAN_PAYMENTS_CAR_PAYMENT']) {
    assert.equal(normalizeTransaction(transaction('payment', {personal_finance_category: {
      primary: 'LOAN_PAYMENTS', detailed, confidence_level: 'HIGH',
    }})).kindHint, null);
  }
});
