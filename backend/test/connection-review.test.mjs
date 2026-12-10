import test from 'node:test';
import assert from 'node:assert/strict';
import {BankError} from '../plaid.mjs';
import {accountIdentity} from '../connection-identity.mjs';
import {fixture, account, now} from './helpers.mjs';

const institution = {institution_id: 'ins-synthetic', name: 'Synthetic bank'};
const savings = (id = 'savings-old', overrides = {}) => account(id, {
  persistent_account_id: 'stable-savings', name: 'Savings', mask: '1234',
  subtype: 'savings', ...overrides,
});
const accountResponse = accounts => ({
  item: {institution_id: institution.institution_id, institution_name: institution.name},
  accounts,
});
const identity = accounts => accountIdentity(accounts, institution);
const entry = (token, accounts) => ({
  accessToken: token, institution: institution.name, createdAt: now,
  ...(accounts ? {identity: identity(accounts)} : {}),
});
async function seed(f, connections) {
  Object.assign(f.vault.state.connections, connections);
  await f.vault.save();
}
async function start(f) {
  const result = await f.request('/v1/link', {method: 'POST', body: {}});
  assert.equal(result.status, 200);
  return {id: result.body.sessionId, route: '/v1/link/' + result.body.sessionId};
}
const success = accounts => ({
  link_sessions: [{results: {item_add_results: [{
    public_token: 'synthetic-new-public-token', institution, accounts,
  }]}}],
});

test('connection review is authenticated, isolates bank failures and never resolves pending Link sessions', async t => {
  const calls = new Map();
  const f = await fixture(t, {connected: false, handlers: {
    '/accounts/get': async ({access_token}) => {
      calls.set(access_token, (calls.get(access_token) || 0) + 1);
      if (access_token === 'synthetic-error') {
        throw new BankError('ITEM_LOGIN_REQUIRED', 'This bank needs authorization again.');
      }
      if (access_token === 'synthetic-private-error') throw new Error('do not expose this synthetic token');
      return accountResponse([savings(access_token === 'synthetic-first' ? 'account-first' : 'account-second')]);
    },
  }});
  await seed(f, {
    first: entry('synthetic-first', [savings('synthetic-first')]),
    second: entry('synthetic-second', [savings('synthetic-second')]),
    broken: entry('synthetic-error'),
    privateError: entry('synthetic-private-error'),
  });
  f.vault.state.sessions['synthetic-pending-session'] = {
    publicToken: 'synthetic-pending-public-token', expiresAt: now,
  };
  await f.vault.save();
  const pending = structuredClone(f.vault.state.sessions);
  assert.equal((await f.request('/v1/connections/review',
    {headers: {Authorization: 'Bearer wrong'}})).status, 401);
  assert.equal(calls.size, 0);
  const result = await f.request('/v1/connections/review');
  assert.equal(result.status, 200);
  assert.equal(result.body.connections.length, 4);
  const byId = Object.fromEntries(result.body.connections.map(item => [item.id, item]));
  assert.deepEqual(byId.first.duplicateConnectionIds, ['second']);
  assert.deepEqual(byId.second.duplicateConnectionIds, ['first']);
  assert.equal(byId.broken.error, 'This bank needs authorization again.');
  assert.equal(byId.privateError.error, 'This bank is unavailable. Saved records are preserved.');
  assert.deepEqual(byId.broken.accounts, []);
  assert.equal(byId.first.accounts[0].balanceMinor, 100025);
  assert.deepEqual(f.vault.state.sessions, pending);
  assert.equal(f.calls.filter(call => call.endpoint !== '/accounts/get').length, 0);
  for (const secret of ['synthetic-first', 'synthetic-second', 'synthetic-error',
    'synthetic-private-error', 'synthetic-pending-public-token', 'do not expose']) {
    assert.ok(!result.text.includes(secret));
  }
  assert.equal(f.vault.state.connections.first.accessToken, 'synthetic-first');
  assert.equal(result.headers.get('cache-control'), 'no-store');
});

test('review bounds provider concurrency to four and retains all connections', async t => {
  let active = 0, maximum = 0;
  const f = await fixture(t, {connected: false, handlers: {
    '/accounts/get': async ({access_token}) => {
      active++; maximum = Math.max(maximum, active);
      try {
        await new Promise(resolve => setTimeout(resolve, 15));
        return accountResponse([savings(access_token, {
          persistent_account_id: access_token, mask: access_token,
        })]);
      } finally { active--; }
    },
  }});
  const connections = {};
  for (let i = 0; i < 9; i++) connections['item-' + i] = entry('fake-token-' + i);
  await seed(f, connections);
  const result = await f.request('/v1/connections/review');
  assert.equal(result.status, 200);
  assert.equal(result.body.connections.length, 9);
  assert.equal(maximum, 4);
  assert.equal(active, 0);
  assert.equal(Object.keys(f.vault.state.connections).length, 9);
});

test('review continues committing later metadata after one metadata save fails', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/accounts/get': async ({access_token}) => accountResponse([
      savings(access_token, {persistent_account_id: access_token}),
    ]),
  }});
  await seed(f, {first: entry('fake-first'), second: entry('fake-second')});
  const save = f.vault.save.bind(f.vault);
  let failures = 1;
  f.vault.save = async () => {
    if (failures-- > 0) throw new Error('synthetic disk failure');
    return save();
  };
  const result = await f.request('/v1/connections/review');
  f.vault.save = save;
  assert.equal(result.status, 200);
  assert.match(result.body.connections[0].error, /Saved records are preserved/);
  assert.equal(result.body.connections[1].error, undefined);
  assert.equal(f.vault.state.connections.second.identity?.accounts[0].id, 'fake-second');
  assert.equal(f.vault.state.connections.first.accessToken, 'fake-first');
});

test('a stable duplicate is reused before exchange without removing or duplicating Items', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => success([savings('new-provider-id')]),
    '/accounts/get': async () => accountResponse([savings()]),
  }});
  await seed(f, {existing: entry('synthetic-existing-secret', [savings()])});
  const link = await start(f);
  for (let attempt = 0; attempt < 2; attempt++) {
    const ready = await f.request(link.route);
    assert.equal(ready.status, 200);
    assert.equal(ready.body.connectionId, 'existing');
    assert.match(ready.body.warnings.join(' '), /already connected/);
    assert.ok(!ready.text.includes('synthetic-existing-secret'));
    assert.ok(!ready.text.includes('synthetic-new-public-token'));
  }
  assert.deepEqual(Object.keys(f.vault.state.connections), ['existing']);
  assert.equal(f.vault.state.sessions[link.id].publicToken, undefined);
  assert.equal(f.vault.state.sessions[link.id].linkToken, undefined);
  assert.equal(f.calls.filter(call => /exchange|remove/.test(call.endpoint)).length, 0);
});

test('uncertain mask/name overlap requires review instead of silently selecting another Item', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => success([savings('new-id', {persistent_account_id: ''})]),
    '/accounts/get': async () => accountResponse([savings('old-id', {persistent_account_id: ''})]),
  }});
  await seed(f, {existing: entry('synthetic-existing-secret',
    [savings('old-id', {persistent_account_id: ''})])});
  const link = await start(f);
  const result = await f.request(link.route);
  assert.equal(result.status, 409);
  assert.equal(result.body.error.code, 'DUPLICATE_REVIEW_REQUIRED');
  assert.equal(f.vault.state.sessions[link.id].connectionId, undefined);
  assert.equal(f.vault.state.sessions[link.id].linkToken, 'synthetic-link-secret');
  assert.equal(f.calls.filter(call => /exchange|remove/.test(call.endpoint)).length, 0);
});

test('unavailable older same-bank metadata preserves pending authorization before exchange', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => success([savings('new-provider-id')]),
    '/accounts/get': async () => {throw new BankError('INSTITUTION_DOWN', 'Try again later.');},
  }});
  await seed(f, {existing: entry('synthetic-existing-secret')});
  const link = await start(f);
  const result = await f.request(link.route);
  assert.equal(result.status, 409);
  assert.equal(result.body.error.code, 'DUPLICATE_REVIEW_REQUIRED');
  assert.equal(f.vault.state.sessions[link.id].linkToken, 'synthetic-link-secret');
  assert.equal(f.vault.state.sessions[link.id].publicToken, 'synthetic-new-public-token');
  assert.equal(f.vault.state.connections.existing.accessToken, 'synthetic-existing-secret');
  assert.equal(f.calls.filter(call => /exchange|remove/.test(call.endpoint)).length, 0);
});

test('saved public-token retries recheck stable duplicates created by another session', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/accounts/get': async () => accountResponse([savings()]),
  }});
  const link = await start(f);
  const session = f.vault.state.sessions[link.id];
  session.publicToken = 'synthetic-persisted-public-token';
  session.identity = identity([savings('new-provider-id')]);
  session.institution = institution.name;
  await seed(f, {existing: entry('synthetic-existing-secret', [savings()])});
  const result = await f.request(link.route);
  assert.equal(result.status, 200);
  assert.equal(result.body.connectionId, 'existing');
  assert.equal(f.calls.filter(call => /exchange|remove/.test(call.endpoint)).length, 0);
  assert.equal(f.vault.state.sessions[link.id].publicToken, undefined);
});

test('unrelated accounts at one bank still exchange once and remain separately discoverable', async t => {
  const newAccount = savings('new-unrelated', {
    persistent_account_id: 'different-account', name: 'Checking', mask: '9876', subtype: 'checking',
  });
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => success([newAccount]),
    '/accounts/get': async ({access_token}) => accountResponse([
      access_token === 'synthetic-new-access' ? newAccount : savings(),
    ]),
    '/item/public_token/exchange': async () =>
      ({item_id: 'new-item', access_token: 'synthetic-new-access'}),
  }});
  await seed(f, {existing: entry('synthetic-existing-secret', [savings()])});
  const link = await start(f);
  assert.equal((await f.request(link.route)).body.connectionId, 'new-item');
  assert.equal((await f.request(link.route)).body.connectionId, 'new-item');
  assert.equal(f.calls.filter(call => call.endpoint === '/item/public_token/exchange').length, 1);
  assert.equal(f.calls.filter(call => call.endpoint === '/item/remove').length, 0);
  const result = await f.request('/v1/connections');
  assert.equal(result.body.connections.length, 2);
  for (const item of result.body.connections) assert.deepEqual(item.duplicateConnectionIds, []);
});

test('multiple authoritative matches require review rather than choosing an arbitrary saved Item', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => success([savings('new-provider-id')]),
  }});
  await seed(f, {
    first: entry('synthetic-first', [savings('first-provider-id')]),
    second: entry('synthetic-second', [savings('second-provider-id')]),
  });
  const link = await start(f);
  const result = await f.request(link.route);
  assert.equal(result.status, 409);
  assert.equal(result.body.error.code, 'DUPLICATE_REVIEW_REQUIRED');
  assert.equal(f.vault.state.sessions[link.id].connectionId, undefined);
  assert.equal(f.vault.state.sessions[link.id].publicToken, 'synthetic-new-public-token');
  assert.deepEqual(Object.keys(f.vault.state.connections), ['first', 'second']);
  assert.equal(f.calls.filter(call => /exchange|remove/.test(call.endpoint)).length, 0);
});
