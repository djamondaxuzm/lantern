import test from 'node:test';
import assert from 'node:assert/strict';
import {BankError} from '../plaid.mjs';
import {fixture, account, transaction, page} from './helpers.mjs';

const loan = () => account('loan', {
  name: 'Synthetic auto loan', type: 'loan', subtype: 'auto',
  balances: {current: 10000, available: null, iso_currency_code: 'USD'},
});
const responses = () => ({
  item: {institution_name: 'Synthetic bank'},
  accounts: [account('savings', {subtype: 'savings',
    balances: {current: 25, available: 25, iso_currency_code: 'USD'}}), loan()],
});

test('loan-only selection refreshes debt without requesting unsupported transaction history', async t => {
  const f = await fixture(t, {handlers: {'/accounts/get': async () => responses()}});
  const result = await f.sync({selectedAccountIds: ['loan'], cursor: 'existing-cursor'});
  assert.equal(result.status, 200);
  assert.equal(result.body.transactionsSynced, false);
  assert.equal(result.body.historyStatus, 'BALANCES_ONLY');
  assert.equal(result.body.nextCursor, 'existing-cursor');
  assert.equal(result.body.accounts.length, 1);
  assert.equal(result.body.accounts[0].balanceMinor, -1000000);
  assert.equal(result.body.accounts[0].supportsTransactions, false);
  assert.deepEqual(result.body.accounts[0].transactions, []);
  assert.deepEqual(result.body.accounts[0].removedTransactionIds, []);
  assert.equal(f.calls.filter(call => call.endpoint === '/transactions/sync').length, 0);
});

test('transaction service failure still returns fresh savings/debt balances with the original cursor', async t => {
  const f = await fixture(t, {handlers: {
    '/accounts/get': async () => responses(),
    '/transactions/sync': async () => {
      throw new BankError('PRODUCT_NOT_READY', 'Transactions are not ready.');
    },
  }});
  const result = await f.sync({selectedAccountIds: ['savings', 'loan'], cursor: 'keep-this-cursor'});
  assert.equal(result.status, 200);
  assert.equal(result.body.transactionsSynced, false);
  assert.equal(result.body.historyStatus, 'TRANSACTIONS_UNAVAILABLE');
  assert.equal(result.body.nextCursor, 'keep-this-cursor');
  assert.deepEqual(result.body.accounts.map(value => value.balanceMinor), [2500, -1000000]);
  assert.match(result.body.warnings.join(' '), /Saved history and its sync position were kept/);
  for (const item of result.body.accounts) {
    assert.deepEqual(item.transactions, []);
    assert.deepEqual(item.removedTransactionIds, []);
    assert.equal(item.transactionsComplete, false);
  }
});

test('failed later transaction page cannot leak partial changes or advance the ledger cursor', async t => {
  let pages = 0;
  const f = await fixture(t, {handlers: {
    '/accounts/get': async () => responses(),
    '/transactions/sync': async () => {
      if (++pages === 1) return page({
        added: [transaction('partial-new-row', {account_id: 'savings'})],
        removed: [{transaction_id: 'partial-delete', account_id: 'savings'}],
        next_cursor: 'partial-cursor', has_more: true,
      });
      throw new BankError('INSTITUTION_DOWN', 'Try again later.');
    },
  }});
  const result = await f.sync({selectedAccountIds: ['savings', 'loan'], cursor: 'original-cursor'});
  assert.equal(pages, 2);
  assert.equal(result.status, 200);
  assert.equal(result.body.transactionsSynced, false);
  assert.equal(result.body.nextCursor, 'original-cursor');
  assert.ok(!result.text.includes('partial-new-row'));
  assert.ok(!result.text.includes('partial-delete'));
  assert.ok(!result.text.includes('partial-cursor'));
  assert.ok(!JSON.stringify(f.vault.state).includes('partial-new-row'));
  assert.deepEqual(result.body.accounts.map(value => value.balanceMinor), [2500, -1000000]);
});

test('mixed-account successful sync includes loan debt without importing unsupported loan transactions', async t => {
  const f = await fixture(t, {handlers: {
    '/accounts/get': async () => responses(),
    '/transactions/sync': async () => page({
      added: [
        transaction('saving-transaction', {account_id: 'savings'}),
        transaction('loan-transaction', {account_id: 'loan', amount: 'unsupported-invalid-value'}),
      ],
      removed: [{account_id: 'loan', transaction_id: 'loan-deleted-row'}],
    }),
  }});
  const result = await f.sync({selectedAccountIds: ['savings', 'loan']});
  assert.equal(result.status, 200);
  assert.equal(result.body.transactionsSynced, true);
  assert.equal(result.body.nextCursor, 'cursor-1');
  const [savings, debt] = result.body.accounts;
  assert.deepEqual(savings.transactions.map(item => item.id), ['saving-transaction']);
  assert.equal(debt.balanceMinor, -1000000);
  assert.deepEqual(debt.transactions, []);
  assert.deepEqual(debt.removedTransactionIds, []);
  assert.equal(debt.transactionsComplete, false);
});

test('unexpected programming errors do not masquerade as a successful balance-only sync', async t => {
  const f = await fixture(t, {handlers: {
    '/accounts/get': async () => responses(),
    '/transactions/sync': async () => {throw new Error('synthetic-secret-detail');},
  }});
  const result = await f.sync({selectedAccountIds: ['savings', 'loan']});
  assert.equal(result.status, 500);
  assert.ok(!result.text.includes('synthetic-secret-detail'));
  assert.equal(result.body.accounts, undefined);
});
