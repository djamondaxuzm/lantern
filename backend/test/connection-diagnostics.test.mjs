import test from 'node:test';
import assert from 'node:assert/strict';
import {BankError} from '../plaid.mjs';
import {diagnoseConnection} from '../connection-diagnostics.mjs';

const accessToken = 'access-production-synthetic-secret';
const itemId = 'synthetic-item-id', institutionId = 'ins_synthetic';
const account = (id, overrides = {}) => ({
  account_id: id, name: 'Private account name', mask: '9876', type: 'depository',
  subtype: 'savings', balances: {current: 25, available: 25, iso_currency_code: 'USD'},
  ...overrides,
});
const loan = overrides => account('private-loan-id', {
  type: 'loan', subtype: 'auto',
  balances: {current: 10123.45, available: null, iso_currency_code: 'USD'}, ...overrides,
});
function fixture({accounts = [account('private-savings-id'), loan()], item = {}, status,
  accountsResponse, itemResponse, accountsFailure, itemFailure} = {}) {
  const calls = [];
  const source = {accessToken, institution: 'Private institution',
    identity: {institutionId}};
  const accountData = accountsResponse ?? {accounts, request_id: 'accounts-request-123',
    item: {item_id: itemId, institution_id: institutionId}};
  const itemData = itemResponse ?? {
    item: {item_id: itemId, institution_id: institutionId, error: null,
      products: ['transactions'], consented_products: ['transactions'],
      consented_data_scopes: ['account_balance_info', 'transactions'],
      update_type: 'background', ...item},
    status: status ?? {transactions: {last_successful_update: '2026-12-07T05:00:00Z',
      last_failed_update: '2026-12-06T05:00:00Z'}},
    request_id: 'item-request-456',
  };
  const plaid = {secret: 'private-api-secret', clientId: 'private-client-id',
    async call(endpoint, payload) {
      calls.push({endpoint, payload});
      if (endpoint === '/accounts/get') {
        if (accountsFailure) throw accountsFailure;
        return accountData;
      }
      assert.equal(endpoint, '/item/get');
      if (itemFailure) throw itemFailure;
      return itemData;
    },
  };
  return {plaid, source, calls, accountData, itemData,
    run: () => diagnoseConnection(plaid, source)};
}

test('counts a usable auto loan without requiring Liabilities consent and changes no state', async () => {
  const f = fixture();
  const before = JSON.stringify([f.source, f.accountData, f.itemData]);
  const result = await f.run();
  assert.equal(result.version, 1);
  assert.equal(result.classification, 'LOAN_AVAILABLE');
  assert.equal(result.nextAction, 'SELECT_LOAN');
  assert.deepEqual({
    total: result.accounts.totalCount, loans: result.accounts.loanCount,
    supported: result.accounts.supportedCount, supportedLoans: result.accounts.supportedLoanCount,
  }, {total: 2, loans: 1, supported: 2, supportedLoans: 1});
  assert.ok(result.accounts.groups.some(group =>
    group.type === 'loan' && group.subtype === 'auto' &&
    group.supportStatus === 'SUPPORTED' && group.count === 1));
  assert.equal(result.item.itemId, itemId);
  assert.equal(result.item.institutionId, institutionId);
  assert.equal(result.item.lastSuccessfulTransactionsUpdate, '2026-12-07T05:00:00.000Z');
  assert.equal(result.accounts.requestId, 'accounts-request-123');
  assert.equal(result.item.requestId, 'item-request-456');
  assert.deepEqual(f.calls.map(call => call.endpoint), ['/accounts/get', '/item/get']);
  assert.ok(f.calls.every(call => Object.keys(call.payload).join() === 'access_token'));
  assert.equal(JSON.stringify([f.source, f.accountData, f.itemData]), before);
  for (const privateValue of [accessToken, 'Private account name', 'private-loan-id',
    'private-savings-id', '9876', '10123.45', 'private-api-secret', 'private-client-id']) {
    assert.ok(!JSON.stringify(result).includes(privateValue));
  }
});

test('savings only means loan not returned, never a claim that the institution cannot support loans', async () => {
  const result = await fixture({accounts: [account('savings')], item: {
    products: ['transactions', 'liabilities'],
    consented_products: ['transactions', 'liabilities'],
    consented_data_scopes: ['account_balance_info', 'credit_loan_info', 'transactions'],
  }}).run();
  assert.equal(result.classification, 'LOAN_NOT_RETURNED');
  assert.equal(result.nextAction, 'CONTACT_PROVIDER');
  assert.equal(result.accounts.loanCount, 0);
  assert.equal(result.accounts.supportedLoanCount, 0);
});

test('groups filtered loans by actual currency and balance availability without exposing amounts', async () => {
  const result = await fixture({accounts: [
    loan({account_id: 'non-usd', balances: {current: 1000, iso_currency_code: 'EUR'}}),
    loan({account_id: 'no-balance', balances: {current: null, iso_currency_code: 'USD'}}),
    account('investment', {type: 'investment', subtype: 'brokerage'}),
  ]}).run();
  assert.equal(result.classification, 'LOAN_FILTERED');
  assert.equal(result.accounts.loanCount, 2);
  assert.equal(result.accounts.supportedLoanCount, 0);
  assert.deepEqual(result.accounts.groups.map(group => group.supportStatus).sort(),
    ['BALANCE_UNAVAILABLE', 'UNSUPPORTED_CURRENCY', 'UNSUPPORTED_TYPE']);
  assert.equal(result.nextAction, 'REVIEW_FILTERED_ACCOUNTS');
});

test('an empty successful account response differs from an unavailable account response', async () => {
  const result = await fixture({accounts: []}).run();
  assert.equal(result.classification, 'NO_ACCOUNTS');
  assert.equal(result.accounts.totalCount, 0);
  const failed = await fixture({accountsFailure: new BankError('INSTITUTION_DOWN', 'private body')}).run();
  assert.equal(failed.classification, 'DIAGNOSTICS_INCOMPLETE');
  assert.equal(failed.accounts.totalCount, null);
  assert.equal(failed.accounts.errorCode, 'INSTITUTION_DOWN');
  assert.equal(failed.item.status, 'ok');
});

test('cached loan data cannot hide an Item error or failed Item status request', async () => {
  const errored = await fixture({item: {error: {
    error_code: 'ITEM_LOGIN_REQUIRED', error_message: 'secret upstream message',
  }}}).run();
  assert.equal(errored.accounts.supportedLoanCount, 1);
  assert.equal(errored.classification, 'CONNECTION_NEEDS_REPAIR');
  assert.equal(errored.nextAction, 'REPAIR_CONNECTION');
  assert.equal(errored.item.errorCode, 'ITEM_LOGIN_REQUIRED');
  assert.ok(!JSON.stringify(errored).includes('secret upstream'));
  const f = fixture({itemFailure: new BankError('RATE_LIMIT_EXCEEDED', 'private body')});
  const failed = await f.run();
  assert.equal(f.calls.length, 2);
  assert.equal(failed.classification, 'DIAGNOSTICS_INCOMPLETE');
  assert.equal(failed.item.status, 'error');
  assert.equal(failed.item.requestErrorCode, 'RATE_LIMIT_EXCEEDED');
  assert.equal(failed.item.itemId, itemId);
});

test('both endpoints fail independently and error messages and unknown codes never escape', async () => {
  const f = fixture({
    accountsFailure: new Error('private-api-secret in error'),
    itemFailure: new BankError('PRIVATE_UPSTREAM_TOKEN', 'another secret'),
  });
  const result = await f.run();
  assert.equal(f.calls.length, 2);
  assert.equal(result.accounts.errorCode, 'PROVIDER_UNAVAILABLE');
  assert.equal(result.item.requestErrorCode, 'PROVIDER_ERROR');
  assert.equal(result.classification, 'DIAGNOSTICS_INCOMPLETE');
  assert.equal(result.nextAction, 'RETRY_DIAGNOSTIC');
  assert.ok(!JSON.stringify(result).includes('PRIVATE_UPSTREAM_TOKEN'));
});

test('an unresolved newer extraction failure takes priority over usable cached balances', async () => {
  const result = await fixture({status: {transactions: {
    last_successful_update: '2026-12-06T05:00:00Z',
    last_failed_update: '2026-12-07T05:00:00Z',
  }}}).run();
  assert.equal(result.classification, 'CONNECTION_ERROR');
  assert.equal(result.item.errorCode, null);
  assert.equal(result.nextAction, 'RETRY_DIAGNOSTIC');
});

test('timestamps are actual provider values, normalized to UTC; impossible dates remain unknown', async () => {
  const result = await fixture({status: {transactions: {
    last_successful_update: '2026-12-07T01:00:00-04:00',
    last_failed_update: '2026-02-30T05:00:00Z',
  }}}).run();
  assert.equal(result.item.lastSuccessfulTransactionsUpdate, '2026-12-07T05:00:00.000Z');
  assert.equal(result.item.lastFailedTransactionsUpdate, null);
  const unknown = await fixture({status: {}}).run();
  assert.equal(unknown.item.lastSuccessfulTransactionsUpdate, null);
  assert.equal(unknown.item.lastFailedTransactionsUpdate, null);
});

test('only allowlisted metadata and bounded noncredential support identifiers are returned', async () => {
  const f = fixture({item: {
    products: ['transactions', 'transactions', 'private-api-secret', {token: accessToken}],
    consented_products: ['identity', 'unknown_private_data'],
    consented_data_scopes: ['transactions', 'private-client-id'],
    update_type: accessToken,
    error: {error_code: 'RAW_PRIVATE_SECRET', display_message: accessToken},
  }});
  f.accountData.request_id = accessToken;
  f.itemData.request_id = f.plaid.secret;
  const result = await f.run();
  assert.deepEqual(result.item.products, ['transactions']);
  assert.deepEqual(result.item.consentedProducts, ['identity']);
  assert.deepEqual(result.item.consentedDataScopes, ['transactions']);
  assert.equal(result.item.updateType, null);
  assert.equal(result.item.errorCode, 'PROVIDER_ERROR');
  assert.equal(result.accounts.requestId, null);
  assert.equal(result.item.requestId, null);
  for (const value of [accessToken, f.plaid.secret, f.plaid.clientId, 'RAW_PRIVATE_SECRET'])
    assert.ok(!JSON.stringify(result).includes(value));
});

test('invalid and mismatched Item identifiers cannot yield a successful diagnosis', async () => {
  for (const providerItem of [
    {item_id: itemId},
    {item_id: 'different-item', error: null},
    {item_id: accessToken, error: null},
    {item_id: itemId, institution_id: 'ins_different', error: null},
  ]) {
    const result = await fixture({itemResponse: {item: providerItem}}).run();
    assert.equal(result.classification, 'DIAGNOSTICS_INCOMPLETE');
    assert.equal(result.item.requestErrorCode, 'INVALID_BANK_DATA');
  }
});

test('invalid monetary data, duplicate accounts and oversized responses fail closed', async () => {
  for (const accounts of [
    [loan({balances: {current: 100.123, iso_currency_code: 'USD'}})],
    [account('duplicate'), account('duplicate')],
    Array.from({length: 251}, (_, i) => account('many-' + i)),
    [null],
  ]) {
    const result = await fixture({accounts}).run();
    assert.equal(result.classification, 'DIAGNOSTICS_INCOMPLETE');
    assert.equal(result.accounts.status, 'error');
    assert.equal(result.accounts.errorCode, 'INVALID_BANK_DATA');
    assert.equal(result.accounts.totalCount, null);
    assert.deepEqual(result.accounts.groups, []);
  }
});

test('unknown account metadata is collapsed instead of echoed and grouping counts are exact', async () => {
  const result = await fixture({accounts: [
    account('a'), account('b'),
    account('c', {type: 'private-type-value', subtype: 'private-subtype-value',
      balances: {current: 50, iso_currency_code: 'private-currency-value'}}),
  ]}).run();
  assert.equal(result.accounts.totalCount, 3);
  assert.equal(result.accounts.groups.find(group => group.type === 'depository').count, 2);
  assert.deepEqual(result.accounts.groups.find(group => group.type === 'unknown'), {
    type: 'unknown', subtype: 'unknown', currency: 'unknown',
    supportStatus: 'UNSUPPORTED_TYPE', count: 1,
  });
  assert.ok(!JSON.stringify(result).includes('private-type-value'));
});

test('malformed local connection is rejected before making any provider requests', async () => {
  const f = fixture();
  await assert.rejects(diagnoseConnection(f.plaid, {accessToken: 'bad\ncredential'}),
    error => error instanceof BankError && error.code === 'INVALID_REQUEST');
  assert.equal(f.calls.length, 0);
});
