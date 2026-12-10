import test from 'node:test';
import assert from 'node:assert/strict';
import {accountIdentity, matchingAccounts, duplicateIds} from '../connection-identity.mjs';

const bank = {institution_id: 'ins-test', name: 'Synthetic credit union'};
const account = (overrides = {}) => ({
  account_id: 'savings-1', persistent_account_id: 'persistent-1',
  name: 'Savings', mask: '1234', type: 'depository', subtype: 'savings',
  ...overrides,
});
const identity = (accounts = [account()], institution = bank) =>
  accountIdentity(accounts, institution);

test('account identity stores bounded metadata only, never balances or credentials', () => {
  const value = identity(Array.from({length: 300}, () => account({
    name: '\u0000  Savings\n ', mask: '1'.repeat(80),
    access_token: 'synthetic-secret', balances: {current: 12345},
  })));
  assert.equal(value.accounts.length, 250);
  assert.equal(value.accounts[0].name, 'Savings');
  assert.equal(value.accounts[0].mask.length, 32);
  assert.deepEqual(Object.keys(value.accounts[0]).sort(),
    ['id', 'mask', 'name', 'persistentId', 'subtype', 'type']);
  assert.ok(!JSON.stringify(value).includes('synthetic-secret'));
  assert.ok(!JSON.stringify(value).includes('12345'));
  assert.deepEqual(accountIdentity(null, null).accounts, []);
});

test('institution IDs override equal display names and account metadata', () => {
  assert.deepEqual(matchingAccounts(identity(), identity([account()],
    {...bank, institution_id: 'ins-other'})), []);
});

test('normalized non-generic institution names can identify older connections', () => {
  const first = identity([account()], {name: ' Synthetic   CREDIT Union '});
  const second = identity([account()], {name: 'synthetic credit union'});
  assert.equal(matchingAccounts(first, second).length, 1);
  for (const name of ['', 'Connected bank']) {
    assert.deepEqual(matchingAccounts(identity([account()], {name}),
      identity([account()], {name})), []);
  }
});

test('persistent account identity survives provider ID and label changes', () => {
  const second = identity([account({account_id: 'new-account-id',
    name: 'Renamed savings', mask: '9876'})]);
  assert.deepEqual(matchingAccounts(identity(), second),
    [{first: 'savings-1', second: 'new-account-id', name: 'Savings', mask: '1234'}]);
});

test('equal provider IDs can identify the same account without a persistent ID', () => {
  assert.equal(matchingAccounts(
    identity([account({persistent_account_id: ''})]),
    identity([account({persistent_account_id: '', name: 'Renamed', mask: '4321'})]),
  ).length, 1);
});

test('last-four match requires name, account type and subtype, never balance alone', () => {
  const first = identity([account({persistent_account_id: ''})]);
  const other = overrides => identity([account({
    account_id: 'other-id', persistent_account_id: '', ...overrides,
  })]);
  assert.equal(matchingAccounts(first, other({name: ' savings '})).length, 1);
  for (const overrides of [
    {mask: ''}, {name: ''}, {name: 'Checking'}, {type: ''},
    {type: 'credit'}, {subtype: 'checking'}, {mask: '9999'},
  ]) assert.deepEqual(matchingAccounts(first, other(overrides)), [], JSON.stringify(overrides));
  assert.deepEqual(matchingAccounts(identity([{balances: {current: 25}}]),
    identity([{balances: {current: 25}}])), []);
});

test('duplicate lists omit self and unrelated connections even at the same bank', () => {
  const connections = {
    first: {identity: identity()},
    duplicate: {identity: identity([account({account_id: 'second-id'})])},
    other: {identity: identity([account({account_id: 'other-id',
      persistent_account_id: 'other-persistent', name: 'Checking', mask: '9999'})])},
    legacy: {},
  };
  assert.deepEqual(duplicateIds(connections, 'first'), ['duplicate']);
  assert.deepEqual(duplicateIds(connections, 'duplicate'), ['first']);
  assert.deepEqual(duplicateIds(connections, 'missing'), []);
  assert.deepEqual(duplicateIds(connections, 'legacy'), []);
});

test('authoritative matching never treats a name and mask guess as certain', () => {
  const first = identity([account({persistent_account_id: ''})]);
  const other = identity([account({account_id: 'other', persistent_account_id: ''})]);
  assert.equal(matchingAccounts(first, other).length, 1);
  assert.deepEqual(matchingAccounts(first, other, {authoritativeOnly: true}), []);
  const conflict = identity([account({persistent_account_id: 'different-persistent'})]);
  assert.deepEqual(matchingAccounts(identity(), conflict, {authoritativeOnly: true}), []);
});
