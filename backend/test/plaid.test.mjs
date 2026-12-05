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
