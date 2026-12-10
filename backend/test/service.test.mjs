import test from 'node:test';
import assert from 'node:assert/strict';
import {BankError} from '../plaid.mjs';
import {fixture, account, transaction, page, now} from './helpers.mjs';

test('real HTTP authenticates every endpoint, rejects browser origins, and sends no-store', async t => {
  const f = await fixture(t);
  for (const headers of [{Authorization: ''}, {Authorization: 'Bearer wrong-key'}, {Authorization: 'Basic anything'}]) assert.equal((await f.request('/v1/status', {headers})).status, 401);
  for (const headers of [{Origin: 'https://malicious.invalid'}, {'Sec-Fetch-Site': 'same-origin'}]) assert.equal((await f.request('/v1/status', {headers})).status, 403);
  const response = await f.request('/v1/status');
  assert.equal(response.status, 200);
  assert.equal(response.body.environment, 'sandbox');
  assert.equal(response.body.instanceId, f.vault.state.userId);
  assert.equal((await f.request('/v1/status')).body.instanceId, response.body.instanceId);
  assert.ok(!response.text.includes('synthetic-access-secret'));
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.headers.get('access-control-allow-origin'), null);
  assert.equal((await f.request('/v1/status?token=secret')).status, 400);
  assert.equal((await f.request('/missing')).status, 404);
});

test('request validation rejects unknown fields, malformed JSON, wrong content type, and oversized bodies over HTTP', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/v1/link', {method: 'POST', body: {accessToken: 'must-not-be-accepted'}})).status, 400);
  assert.equal((await f.request('/v1/link', {method: 'POST', raw: '{'})).status, 400);
  assert.equal((await f.request('/v1/link', {method: 'POST', raw: '[]'})).status, 400);
  assert.equal((await f.request('/v1/link', {method: 'POST', body: {}, headers: {'Content-Type': 'text/plain'}})).status, 415);
  const oversized = await f.request('/v1/link', {method: 'POST', body: {padding: 'x'.repeat(9000)}});
  assert.equal(oversized.status, 413);
  for (const selectedAccountIds of [[], ['checking', 'checking'], ['checking\n'], 'checking', undefined]) assert.equal((await f.sync({selectedAccountIds})).status, 400);
  assert.equal((await f.sync({cursor: 9})).status, 400);
  assert.equal((await f.sync({connectionId: 'unknown'})).status, 404);
  assert.equal(f.calls.length, 0);
});

test('sync filters unselected foreign accounts before normalization, retains zeros, and carries explicit removals', async t => {
  const f = await fixture(t, {handlers: {
    '/accounts/get': async () => ({accounts: [account(), account('eur', {balances: {current: 100, iso_currency_code: 'EUR'}}), account('unavailable', {balances: {current: null, iso_currency_code: 'USD'}})]}),
    '/transactions/sync': async () => page({added: [transaction('pending-zero', {amount: 0, pending: true}), transaction('foreign', {account_id: 'eur', iso_currency_code: 'EUR', amount: 12.345}), transaction('closed-account', {account_id: 'not-selected', date: 'broken'})], modified: [transaction('correction', {amount: -4.32})], removed: [{account_id: 'checking', transaction_id: 'old'}, {account_id: 'not-selected', transaction_id: 'irrelevant'}]}),
  }});
  const result = await f.sync();
  assert.equal(result.status, 200);
  assert.equal(result.body.nextCursor, 'cursor-1');
  assert.equal(result.body.accounts.length, 1);
  assert.deepEqual(result.body.accounts[0].transactions.map(row => [row.id, row.amountMinor, row.isPending]), [['pending-zero', 0, true], ['correction', 432, false]]);
  assert.deepEqual(result.body.accounts[0].removedTransactionIds, ['old']);
  assert.equal(result.body.accounts[0].transactionsComplete, false);
  assert.ok(result.body.warnings.some(w => w.includes('EUR') || w.includes('USD')));
  const state = JSON.stringify(f.vault.state);
  for (const privateData of ['pending-zero', 'correction', 'cursor-1']) assert.ok(!state.includes(privateData), 'backend must not persist transaction history or client cursors');
});

test('missing, unsupported, or unavailable selected accounts fail before downloading a delta', async t => {
  const f = await fixture(t, {handlers: {'/accounts/get': async () => ({accounts: [account(), account('eur', {balances: {current: 100, iso_currency_code: 'EUR'}}), account('empty', {balances: {current: null, iso_currency_code: 'USD'}})]})}});
  for (const [id, code] of [['missing', 'ACCOUNT_CHANGED'], ['eur', 'ACCOUNT_CHANGED'], ['empty', 'BALANCE_UNAVAILABLE']]) {
    const result = await f.sync({selectedAccountIds: [id]});
    assert.equal(result.status, 502);
    assert.equal(result.body.error.code, code);
  }
  assert.equal(f.calls.filter(call => call.endpoint === '/transactions/sync').length, 0);
});

test('hosted Link current success result is exchanged once; ready retry and connections redact secrets', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => ({link_sessions: [{results: {item_add_results: [{public_token: 'synthetic-public-secret', institution: {name: 'Linked bank'}}]}}]}),
    '/item/public_token/exchange': async () => ({item_id: 'new-item', access_token: 'new-access-secret'}),
  }});
  const start = await f.request('/v1/link', {method: 'POST', body: {}});
  assert.equal(start.status, 200);
  const route = `/v1/link/${start.body.sessionId}`;
  const ready = await f.request(route);
  assert.equal(ready.body.status, 'ready');
  assert.equal(ready.body.connectionId, 'new-item');
  assert.equal((await f.request(route)).body.status, 'ready');
  assert.equal(f.calls.filter(call => call.endpoint === '/item/public_token/exchange').length, 1);
  const connections = await f.request('/v1/connections');
  assert.equal(connections.body.connections[0].institution, 'Linked bank');
  for (const response of [start, ready, connections]) for (const secret of ['synthetic-public-secret', 'new-access-secret', 'synthetic-link-secret']) assert.ok(!response.text.includes(secret));
  assert.equal((await f.request(route, {method: 'DELETE'})).status, 200);
  assert.ok(Object.hasOwn(f.vault.state.connections, 'new-item'), 'cancelling the app draft must leave created Item recoverable');
  assert.equal((await f.request('/v1/connections/new-item', {method: 'DELETE'})).status, 200);
  assert.deepEqual(f.vault.state.connections, {});
});

test('legacy on_success works and retained public token retries without another Link success lookup', async t => {
  let exchangeCount = 0;
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => ({link_sessions: [{on_success: {public_token: 'legacy-public-secret', metadata: {institution: {name: 'Legacy bank'}}}}]}),
    '/item/public_token/exchange': async () => {if (++exchangeCount === 1) throw new BankError('PROVIDER_UNAVAILABLE', 'Try again.'); return {item_id: 'legacy-item', access_token: 'legacy-access-secret'};},
  }});
  const start = await f.request('/v1/link', {method: 'POST', body: {}});
  const route = `/v1/link/${start.body.sessionId}`;
  assert.equal((await f.request(route)).status, 502);
  assert.equal(f.vault.state.sessions[start.body.sessionId].publicToken, 'legacy-public-secret');
  f.handlers['/link/token/get'] = () => {throw new Error('Must use saved token');};
  assert.equal((await f.request(route)).body.status, 'ready');
  assert.equal(exchangeCount, 2);
  assert.equal(f.calls.filter(call => call.endpoint === '/link/token/get').length, 1);
});

test('cancelled reconnect never reports success; actual success reuses existing Item without exchange', async t => {
  let succeeded = false;
  const f = await fixture(t, {handlers: {'/link/token/get': async () => ({link_sessions: [succeeded ? {results: {item_add_results: [{public_token: 'unused-update-token'}]}} : {finished_at: now, exit: {error: null}}]})}});
  const start = await f.request('/v1/link', {method: 'POST', body: {reconnectId: 'item-test'} });
  const request = f.calls.find(c => c.endpoint === '/link/token/create').payload;
  assert.equal(request.access_token, 'synthetic-access-secret');
  assert.equal(request.products, undefined);
  const route = `/v1/link/${start.body.sessionId}`;
  assert.equal((await f.request(route)).body.status, 'pending');
  assert.equal(f.vault.state.sessions[start.body.sessionId].connectionId, undefined);
  succeeded = true;
  assert.equal((await f.request(route)).body.connectionId, 'item-test');
  assert.equal(f.calls.filter(c => c.endpoint === '/item/public_token/exchange').length, 0);
  assert.equal(Object.keys(f.vault.state.connections).length, 1);
});

test('legacy update-mode success needs no exchangeable public token', async t => {
  const f = await fixture(t, {handlers: {'/link/token/get': async () => ({link_sessions: [{on_success: {public_token: '', metadata: {institution: {name: 'Synthetic bank'}}}}]})}});
  const start = await f.request('/v1/link', {method: 'POST', body: {reconnectId: 'item-test'}});
  assert.equal((await f.request(`/v1/link/${start.body.sessionId}`)).body.status, 'ready');
  assert.equal(f.calls.filter(c => c.endpoint === '/item/public_token/exchange').length, 0);
});

test('invalid provider URLs and unexpected errors are safely rejected without leaking details', async t => {
  const f = await fixture(t, {handlers: {'/link/token/create': async () => ({hosted_link_url: 'https://secure.plaid.com.evil.invalid/link', link_token: 'secret'})}});
  assert.equal((await f.request('/v1/link', {method: 'POST', body: {}})).body.error.code, 'INVALID_BANK_DATA');
  f.handlers['/accounts/get'] = async () => {throw new Error('SECRET-ACCESS-TOKEN /private/file vault-key');};
  const error = await f.sync();
  assert.equal(error.status, 500);
  assert.equal(error.body.error.code, 'BACKEND_ERROR');
  assert.ok(!error.text.includes('SECRET-ACCESS-TOKEN'));
  assert.ok(!error.text.includes('/private/file'));
});

test('failed vault persistence rolls back in-memory mutations and does not return false success', async t => {
  const f = await fixture(t);
  const prior = structuredClone(f.vault.state);
  const save = f.vault.save.bind(f.vault);
  f.vault.save = async () => {throw new Error('synthetic disk failure');};
  assert.equal((await f.request('/v1/link', {method: 'POST', body: {}})).status, 500);
  assert.deepEqual(f.vault.state, prior);
  f.vault.save = save;
  assert.equal((await f.request('/v1/link', {method: 'POST', body: {}})).status, 200);
});

test('not-ready history refreshes balances without an unusable empty ledger cursor', async t => {
  const f = await fixture(t, {handlers: {'/transactions/sync': async () => page({next_cursor: '', transactions_update_status: 'NOT_READY'})}});
  const result = await f.sync();
  assert.equal(result.status, 200);
  assert.equal(result.body.transactionsSynced, false);
  assert.equal(result.body.historyStatus, 'TRANSACTIONS_UNAVAILABLE');
  assert.equal(result.body.nextCursor, null);
  assert.equal(result.body.accounts[0].balanceMinor, 100025);
  assert.deepEqual(result.body.accounts[0].transactions, []);
  assert.deepEqual(result.body.accounts[0].removedTransactionIds, []);
  assert.match(result.body.warnings.join(' '), /Saved history and its sync position were kept/);
});

test('authenticated request rate is bounded before more provider operations can run', async t => {
  const f = await fixture(t);
  for (let i = 0; i < 90; i++) assert.equal((await f.request('/v1/status')).status, 200);
  const limited = await f.request('/v1/link', {method: 'POST', body: {}});
  assert.equal(limited.status, 429);
  assert.equal(limited.body.error.code, 'RATE_LIMIT');
  assert.equal(f.calls.length, 0);
});

test('cancelling completed but unexchanged authorization preserves a recoverable Item', async t => {
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => ({link_sessions: [{results: {item_add_results: [{public_token: 'cancelled-public-token', institution: {name: 'Retained bank'}}]}}]}),
    '/item/public_token/exchange': async () => ({item_id: 'retained-item', access_token: 'retained-access-token'}),
  }});
  const started = await f.request('/v1/link', {method: 'POST', body: {}});
  const cancelled = await f.request(`/v1/link/${started.body.sessionId}`, {method: 'DELETE'});
  assert.equal(cancelled.body.cancelled, true);
  assert.equal(cancelled.body.connectionId, 'retained-item');
  assert.equal(cancelled.body.recoveryPending, false);
  assert.equal((await f.request('/v1/connections')).body.connections[0].id, 'retained-item');
  assert.equal(f.calls.filter(c => c.endpoint === '/item/remove').length, 0);
});

test('authorization completed after cancellation can still be recovered; network errors retain the encrypted session', async t => {
  let authorized = false;
  let providerAvailable = false;
  const f = await fixture(t, {connected: false, handlers: {
    '/link/token/get': async () => {
      if (!providerAvailable) throw new BankError('PROVIDER_UNAVAILABLE', 'Transient fake error');
      return {link_sessions: authorized ? [{on_success: {public_token: 'later-public-token', metadata: {institution: {name: 'Late bank'}}}}] : []};
    },
    '/item/public_token/exchange': async () => ({item_id: 'later-item', access_token: 'later-access-token'}),
  }});
  const started = await f.request('/v1/link', {method: 'POST', body: {}});
  const cancelled = await f.request(`/v1/link/${started.body.sessionId}`, {method: 'DELETE'});
  assert.equal(cancelled.body.recoveryPending, true);
  assert.equal(f.vault.state.sessions[started.body.sessionId].linkToken, 'synthetic-link-secret');
  assert.ok((await f.request('/v1/connections')).body.warnings.length > 0);
  providerAvailable = true;
  assert.deepEqual((await f.request('/v1/connections')).body.connections, []);
  authorized = true;
  assert.equal((await f.request('/v1/connections')).body.connections[0].id, 'later-item');
  assert.equal(f.calls.filter(c => c.endpoint === '/item/public_token/exchange').length, 1);
  assert.equal(f.calls.filter(c => c.endpoint === '/item/remove').length, 0);
});

test('cancelling update mode never removes the existing connection', async t => {
  const f = await fixture(t, {handlers: {'/link/token/get': async () => ({link_sessions: [{on_success: {public_token: '', metadata: {}}}]})}});
  const start = await f.request('/v1/link', {method: 'POST', body: {reconnectId: 'item-test'}});
  const cancelled = await f.request(`/v1/link/${start.body.sessionId}`, {method: 'DELETE'});
  assert.equal(cancelled.body.connectionId, 'item-test');
  assert.ok(Object.hasOwn(f.vault.state.connections, 'item-test'));
  assert.equal(f.calls.filter(c => c.endpoint === '/item/remove' || c.endpoint === '/item/public_token/exchange').length, 0);
});

test('expired unfinished authorizations keep recovery evidence and warn before replacement', async t => {
  const f = await fixture(t, {connected: false});
  const start = await f.request('/v1/link', {method: 'POST', body: {}});
  f.vault.state.sessions[start.body.sessionId].expiresAt = '2026-12-01T00:00:00Z';
  await f.vault.save();
  const recovered = await f.request('/v1/connections');
  assert.equal(recovered.body.connections.length, 0);
  assert.match(recovered.body.warnings[0], /Plaid dashboard/);
  assert.ok(Object.hasOwn(f.vault.state.sessions, start.body.sessionId));
});

test('graceful drain waits for credential persistence and rejects later operations', {timeout: 10000}, async t => {
  const f = await fixture(t, {connected: false});
  const entered = Promise.withResolvers();
  const release = Promise.withResolvers();
  const save = f.vault.save.bind(f.vault);
  f.vault.save = async () => { entered.resolve(); await release.promise; await save(); };
  const linking = f.request('/v1/link', {method: 'POST', body: {}});
  await entered.promise;
  let finished = false;
  const draining = f.server.drainBankOperations().then(() => { finished = true; });
  try {
    const rejected = await f.request('/v1/status');
    assert.equal(rejected.status, 503);
    assert.equal(rejected.body.error.code, 'STOPPING');
    assert.equal(finished, false);
  } finally {
    release.resolve();
  }
  const linked = await linking;
  assert.equal(linked.status, 200);
  await draining;
  assert.equal(finished, true);
  assert.ok(f.vault.state.sessions[linked.body.sessionId]);
});
