import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {BankError} from '../plaid.mjs';
import {fixture, now, page} from './helpers.mjs';

const route = '/v1/connections/item-test';
async function seedOthers(f) {
  f.vault.state.connections['item-other'] = {
    accessToken: 'synthetic-other-secret', institution: 'Other synthetic bank', createdAt: now,
  };
  f.vault.state.sessions.finished = {connectionId: 'item-test', expiresAt: now};
  f.vault.state.sessions.repair = {reconnectId: 'item-test', linkToken: 'synthetic-repair-link', expiresAt: now};
  f.vault.state.sessions.other = {connectionId: 'item-other', expiresAt: now};
  f.vault.state.sessions.unrelated = {linkToken: 'synthetic-unrelated-link', expiresAt: now};
  await f.vault.save();
}

test('targeted disconnect revokes only its Item and removes only explicitly associated sessions', async t => {
  const f = await fixture(t, {handlers: {
    '/item/remove': async () => ({request_id: 'synthetic-request'}),
  }});
  await seedOthers(f);
  const other = structuredClone(f.vault.state.connections['item-other']);
  const unrelated = structuredClone(f.vault.state.sessions.unrelated);
  const result = await f.request(route, {method: 'DELETE'});
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, {
    disconnected: true, connectionId: 'item-test', removedSessionIds: ['finished', 'repair'],
  });
  assert.deepEqual(f.calls.map(call => [call.endpoint, call.payload]), [
    ['/item/remove', {access_token: 'synthetic-access-secret'}],
  ]);
  assert.deepEqual(Object.keys(f.vault.state.connections), ['item-other']);
  assert.deepEqual(f.vault.state.connections['item-other'], other);
  assert.deepEqual(f.vault.state.sessions.unrelated, unrelated);
  assert.ok(f.vault.state.sessions.other);
  for (const secret of ['synthetic-access-secret', 'synthetic-other-secret',
    'synthetic-unrelated-link', 'synthetic-repair-link']) assert.ok(!result.text.includes(secret));
});

test('repeat or already-absent disconnect is idempotent without another provider operation', async t => {
  const f = await fixture(t);
  assert.equal((await f.request(route, {method: 'DELETE'})).status, 200);
  const committed = await readFile(f.vault.file);
  for (const id of ['item-test', 'already-absent']) {
    const result = await f.request('/v1/connections/' + id, {method: 'DELETE'});
    assert.equal(result.status, 200);
    assert.equal(result.body.connectionId, id);
    assert.equal(result.body.disconnected, true);
    assert.deepEqual(result.body.removedSessionIds, []);
  }
  assert.deepEqual(await readFile(f.vault.file), committed);
  assert.equal(f.calls.filter(call => call.endpoint === '/item/remove').length, 1);
});

test('absent Item cleanup removes dangling matching sessions without touching another bank', async t => {
  const f = await fixture(t);
  await seedOthers(f);
  delete f.vault.state.connections['item-test'];
  await f.vault.save();
  const result = await f.request(route, {method: 'DELETE'});
  assert.equal(result.status, 200);
  assert.deepEqual(result.body.removedSessionIds, ['finished', 'repair']);
  assert.ok(f.vault.state.connections['item-other']);
  assert.ok(f.vault.state.sessions.other);
  assert.equal(f.calls.length, 0);
});

test('provider failures and ambiguous invalid tokens preserve credentials and sessions exactly', async t => {
  const f = await fixture(t);
  await seedOthers(f);
  const state = structuredClone(f.vault.state), bytes = await readFile(f.vault.file);
  for (const code of ['INSTITUTION_DOWN', 'INVALID_API_KEYS', 'INVALID_ACCESS_TOKEN']) {
    f.handlers['/item/remove'] = async () => {throw new BankError(code, 'Synthetic provider failure.');};
    const result = await f.request(route, {method: 'DELETE'});
    assert.equal(result.status, 502);
    assert.equal(result.body.error.code, code === 'INVALID_ACCESS_TOKEN' ? 'DISCONNECT_NOT_CONFIRMED' : code);
    assert.deepEqual(f.vault.state, state);
    assert.deepEqual(await readFile(f.vault.file), bytes);
  }
});

test('an explicitly missing provider Item can be safely removed locally', async t => {
  const f = await fixture(t, {handlers: {
    '/item/remove': async () => {throw new BankError('ITEM_NOT_FOUND', 'Already removed.');},
  }});
  await seedOthers(f);
  const result = await f.request(route, {method: 'DELETE'});
  assert.equal(result.status, 200);
  assert.equal(f.vault.state.connections['item-test'], undefined);
  assert.ok(f.vault.state.connections['item-other']);
});

test('malformed or contradictory provider acknowledgements cannot discard credentials', async t => {
  const f = await fixture(t);
  const before = structuredClone(f.vault.state);
  for (const response of [undefined, {}, {removed: false},
      {request_id: 'request-but-not-removed', removed: false}]) {
    f.handlers['/item/remove'] = async () => response;
    const result = await f.request(route, {method: 'DELETE'});
    assert.equal(result.status, 502);
    assert.equal(result.body.error.code, 'DISCONNECT_NOT_CONFIRMED');
    assert.deepEqual(f.vault.state, before);
  }
});

test('failed credential commit retains recoverable state and retries after confirmed provider removal', async t => {
  let removed = false;
  const f = await fixture(t, {handlers: {
    '/item/remove': async () => {
      if (removed) throw new BankError('ITEM_NOT_FOUND', 'Already removed.');
      removed = true;
      return {request_id: 'confirmed-removal'};
    },
  }});
  await seedOthers(f);
  const before = structuredClone(f.vault.state), bytes = await readFile(f.vault.file);
  const save = f.vault.save.bind(f.vault);
  let fail = true;
  f.vault.save = async () => {
    if (fail) throw new Error('synthetic-secret-disk-failure');
    return save();
  };
  const failed = await f.request(route, {method: 'DELETE'});
  assert.equal(failed.status, 503);
  assert.equal(failed.body.error.code, 'DISCONNECT_SAVE_FAILED');
  assert.ok(!failed.text.includes('synthetic-secret-disk-failure'));
  assert.deepEqual(f.vault.state, before);
  assert.deepEqual(await readFile(f.vault.file), bytes);
  fail = false;
  const retry = await f.request(route, {method: 'DELETE'});
  f.vault.save = save;
  assert.equal(retry.status, 200);
  assert.ok(!Object.hasOwn(f.vault.state.connections, 'item-test'));
  assert.ok(f.vault.state.connections['item-other']);
});

test('disconnect waits for an in-flight sync and concurrent disconnect retries revoke once',
  {timeout: 5000}, async t => {
  let entered, release;
  const started = new Promise(resolve => {entered = resolve;});
  const gate = new Promise(resolve => {release = resolve;});
  const f = await fixture(t, {handlers: {
    '/transactions/sync': async () => {entered(); await gate; return page();},
  }});
  const syncing = f.sync();
  await started;
  const first = f.request(route, {method: 'DELETE'});
  const second = f.request(route, {method: 'DELETE'});
  await new Promise(resolve => setTimeout(resolve, 20));
  const removesBeforeRelease = f.calls.filter(call => call.endpoint === '/item/remove').length;
  release();
  const results = await Promise.all([syncing, first, second]);
  assert.equal(removesBeforeRelease, 0);
  assert.deepEqual(results.map(result => result.status), [200, 200, 200]);
  assert.equal(f.calls.filter(call => call.endpoint === '/item/remove').length, 1);
});

test('unauthorized or malformed selected-bank removal cannot reach the provider', async t => {
  const f = await fixture(t);
  const original = structuredClone(f.vault.state);
  assert.equal((await f.request(route, {method: 'DELETE', headers: {Authorization: 'Bearer wrong'}})).status, 401);
  for (const id of ['%00', '%7f', '%GG']) {
    assert.equal((await f.request('/v1/connections/' + id, {method: 'DELETE'})).status, 400);
  }
  assert.equal(f.calls.length, 0);
  assert.deepEqual(f.vault.state, original);
});

test('diagnostics endpoint authenticates, reads only selected Item, and does not mutate the vault', async t => {
  const f = await fixture(t, {handlers: {
    '/item/get': async () => ({
      item: {item_id: 'item-test', institution_id: 'ins-synthetic', error: null,
        products: ['transactions'], consented_products: ['transactions']},
      status: {}, request_id: 'synthetic-diagnostic-request',
    }),
  }});
  await seedOthers(f);
  const original = structuredClone(f.vault.state), bytes = await readFile(f.vault.file);
  const diagnostic = route + '/diagnostics';
  assert.equal((await f.request(diagnostic, {headers: {Authorization: 'Bearer wrong'}})).status, 401);
  assert.equal(f.calls.length, 0);
  const result = await f.request(diagnostic);
  assert.equal(result.status, 200);
  assert.equal(result.body.connectionId, 'item-test');
  assert.deepEqual(f.calls.map(call => call.endpoint).sort(), ['/accounts/get', '/item/get']);
  for (const call of f.calls) assert.equal(call.payload.access_token, 'synthetic-access-secret');
  assert.deepEqual(f.vault.state, original);
  assert.deepEqual(await readFile(f.vault.file), bytes);
  assert.ok(!result.text.includes('synthetic-access-secret'));
  assert.ok(!result.text.includes('synthetic-other-secret'));
  assert.equal((await f.request('/v1/connections/missing/diagnostics')).status, 404);
});

test('lost removal reply retains its cleanup receipt across connector reopen', async t => {
  let dropReply = false;
  const f = await fixture(t, {handlers: {
    '/item/remove': async () => {
      if (dropReply) f.server.closeAllConnections();
      return {request_id: 'synthetic-removed-before-reply'};
    },
  }});
  await seedOthers(f);
  const sessionId = '11111111-2222-4333-8444-555555555555';
  f.vault.state.sessions[sessionId] = {
    reconnectId: 'item-test', linkToken: 'synthetic-link-pending', expiresAt: now,
  };
  await f.vault.save();
  let completed;
  const committed = new Promise(resolve => {completed = resolve;});
  const save = f.vault.save.bind(f.vault);
  f.vault.save = async () => {await save(); completed();};
  dropReply = true;
  await assert.rejects(f.request(route, {method: 'DELETE'}));
  await committed;
  f.vault.save = save;
  const ciphertext = await readFile(f.vault.file);
  assert.ok(!ciphertext.includes(Buffer.from(sessionId)));
  await f.vault.close();
  await f.vault.load();
  assert.ok(!Object.hasOwn(f.vault.state.connections, 'item-test'));
  const retry = await f.request(route, {method: 'DELETE'});
  assert.equal(retry.status, 200);
  assert.deepEqual(retry.body.removedSessionIds, ['finished', 'repair', sessionId]);
  assert.equal(f.calls.filter(call => call.endpoint === '/item/remove').length, 1);
  assert.deepEqual(await readFile(f.vault.file), ciphertext);
  const pending = await f.request('/v1/link/' + sessionId);
  assert.equal(pending.status, 410);
  assert.equal(pending.body.error.code, 'BANK_CONNECTION_REMOVED');
  assert.deepEqual(f.vault.state.sessions.other, {connectionId: 'item-other', expiresAt: now});
  assert.equal((await f.request('/v1/link/' + sessionId, {method: 'DELETE'})).status, 200);
});

test('removal receipts are bounded, identifier-only and never revive old authorization', async t => {
  const f = await fixture(t, {connected: false});
  for (let i = 0; i < 35; i++) {
    const id = 'synthetic-item-' + i;
    f.vault.state.connections[id] = {
      accessToken: 'synthetic-token-' + i, createdAt: now,
    };
    f.vault.state.sessions['synthetic-session-' + i] = {connectionId: id, expiresAt: now};
    const result = await f.request('/v1/connections/' + id, {method: 'DELETE'});
    assert.equal(result.status, 200);
  }
  assert.equal(Object.keys(f.vault.state.removals).length, 32);
  assert.ok(!Object.hasOwn(f.vault.state.removals, 'synthetic-item-0'));
  assert.ok(Object.hasOwn(f.vault.state.removals, 'synthetic-item-34'));
  const receipts = JSON.stringify(f.vault.state.removals);
  assert.ok(Buffer.byteLength(receipts) <= 256 * 1024);
  assert.ok(!receipts.includes('synthetic-token'));
  assert.ok(!receipts.includes('linkToken'));
  assert.deepEqual(Object.keys(f.vault.state.connections), []);
  assert.deepEqual(Object.keys(f.vault.state.sessions), []);
  await f.vault.close();
  await f.vault.load();
  assert.equal(Object.keys(f.vault.state.removals).length, 32);
  const original = await readFile(f.vault.file);
  f.vault.state.removals['synthetic-item-34'].accessToken = 'not-allowed';
  await assert.rejects(f.vault.save(), /Invalid removal receipt/);
  assert.deepEqual(await readFile(f.vault.file), original);
  delete f.vault.state.removals['synthetic-item-34'].accessToken;
});

test('oversized removal-session history keeps recent acknowledgments within limits', async t => {
  const f = await fixture(t);
  for (let i = 0; i < 520; i++) {
    f.vault.state.sessions['session-' + i.toString().padStart(4, '0')] = {
      connectionId: 'item-test', expiresAt: new Date(Date.parse(now) + i * 1000).toISOString(),
    };
  }
  await f.vault.save();
  const result = await f.request(route, {method: 'DELETE'});
  assert.equal(result.body.removedSessionIds.length, 520);
  const receipt = f.vault.state.removals['item-test'];
  assert.equal(receipt.sessionIds.length, 512);
  assert.equal(receipt.sessionIds.at(-1), 'session-0519');
  assert.deepEqual(Object.keys(f.vault.state.sessions), []);
  await f.vault.close();
  await f.vault.load();
  assert.equal((await f.request(route, {method: 'DELETE'})).body.removedSessionIds.length, 512);
});
