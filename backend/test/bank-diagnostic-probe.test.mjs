import test from 'node:test';
import assert from 'node:assert/strict';
import {createCipheriv, randomBytes} from 'node:crypto';
import {spawn} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {diagnoseEncryptedSnapshot} from '../bank-diagnostic-probe.mjs';

const key = Buffer.alloc(32, 7);
const access = 'access-production-synthetic-monterey-only';
const secret = 'synthetic_secret_never_log_123456';
const clientId = 'synthetic_client_1234';
const identity = 'synthetic-workspace';
const item = (institution = 'Monterey Credit Union', token = access) => ({
  accessToken: token, institution, createdAt: '2026-12-07T00:00:00Z',
  identity: {institution, institutionId: 'ins_synthetic'},
});
function fixture(connections = {'item-monterey': item()}, overrides = {}) {
  const state = {version: 1, userId: identity, connections,
    sessions: {unfinished: {publicToken: 'public-production-synthetic-hidden'}}};
  const nonce = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', key, nonce);
  cipher.setAAD(Buffer.from('cashflow-private-bank-vault:v1'));
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(state)), cipher.final()]);
  return {version: 1, environment: 'production', clientId, secret,
    vaultKey: key.toString('base64url'), instanceId: identity,
    ciphertext: Buffer.concat([Buffer.from([1]), nonce, cipher.getAuthTag(), encrypted]).toString('base64'),
    ...overrides};
}
const account = (type = 'loan', subtype = 'auto') => ({
  account_id: 'secret_account_id', name: 'PRIVATE ACCOUNT NAME', type, subtype,
  balances: {iso_currency_code: 'USD', current: 12345.67},
});
function provider(calls, {id = 'item-monterey', accounts = [account()], error = null} = {}) {
  return async (url, options) => {
    calls.push({url, options, body: JSON.parse(options.body)});
    assert.equal(options.method, 'POST');
    assert.equal(options.redirect, 'error');
    assert.ok(options.signal instanceof AbortSignal);
    const body = JSON.parse(options.body);
    assert.equal(body.client_id, clientId);
    assert.equal(body.secret, secret);
    const endpoint = new URL(url).pathname;
    if (error) return new Response(JSON.stringify({error_code: error,
      error_message: secret + access + 'PRIVATE ACCOUNT NAME'}), {status: 400});
    const metadata = {item_id: id, institution_id: 'ins_synthetic', error: null,
      products: ['transactions'], consented_products: ['transactions'],
      consented_data_scopes: ['account_balance_info']};
    if (endpoint === '/accounts/get') return Response.json({accounts, item: metadata, request_id: 'req_accounts_safe'});
    if (endpoint === '/item/get') return Response.json({item: metadata, request_id: 'req_item_safe'});
    assert.fail('An endpoint outside the read-only allowlist was called.');
  };
}
test('decrypts an immutable snapshot and diagnoses only matching Monterey Items without exposing financial fields', async () => {
  const input = fixture({
    'item-monterey': item(),
    'item-unrelated': item('Other bank', 'access-production-OTHER-DO-NOT-CALL'),
  });
  const before = structuredClone(input), calls = [];
  const result = await diagnoseEncryptedSnapshot(input, {fetchImpl: provider(calls)});
  assert.deepEqual(input, before);
  assert.equal(result.status, 'COMPLETE');
  assert.equal(result.connectionCount, 1);
  assert.equal(result.connections[0].classification, 'LOAN_AVAILABLE');
  assert.equal(result.connections[0].accounts.supportedLoanCount, 1);
  assert.deepEqual(calls.map(call => call.url).sort(),
    ['https://production.plaid.com/accounts/get', 'https://production.plaid.com/item/get']);
  assert.ok(calls.every(call => call.body.access_token === access));
  const output = JSON.stringify(result);
  for (const hidden of [secret, clientId, access, key.toString('base64url'),
    'PRIVATE ACCOUNT NAME', 'secret_account_id', '12345.67', 'public-production-synthetic-hidden',
    'access-production-OTHER-DO-NOT-CALL']) assert.equal(output.includes(hidden), false);
});
test('no exact institution match makes no provider calls and never guesses from a substring', async () => {
  const calls = [];
  const result = await diagnoseEncryptedSnapshot(fixture({
    one: item('Different Monterey Bank'), two: item('Monterey Credit Union OTHER'),
  }), {fetchImpl: provider(calls)});
  assert.deepEqual(result, {version: 1, status: 'NO_MATCHING_CONNECTION', connectionCount: 0, connections: []});
  assert.equal(calls.length, 0);
});
test('normalized institution metadata can find the same bank without querying unrelated banks', async () => {
  const row = item('  MONTEREY   CREDIT UNION ');
  const calls = [];
  const result = await diagnoseEncryptedSnapshot(fixture({'item-monterey': row}),
    {fetchImpl: provider(calls)});
  assert.equal(result.connectionCount, 1);
  assert.equal(calls.length, 2);
});
test('conflicting target identity fails closed before any network request', async () => {
  const row = item(); row.identity.institution = 'Other bank';
  const calls = [];
  await assert.rejects(diagnoseEncryptedSnapshot(fixture({one: row}),
    {fetchImpl: provider(calls)}), {code: 'TARGET_IDENTITY_MISMATCH'});
  assert.equal(calls.length, 0);
});
test('bounds duplicate connections before making requests, but permits four distinct existing Items', async () => {
  const calls = [];
  const five = Object.fromEntries(Array.from({length: 5}, (_, i) => ['item-' + i, item()]));
  await assert.rejects(diagnoseEncryptedSnapshot(fixture(five),
    {fetchImpl: provider(calls)}), {code: 'TOO_MANY_MATCHING_CONNECTIONS'});
  assert.equal(calls.length, 0);
  delete five['item-4'];
  const result = await diagnoseEncryptedSnapshot(fixture(five), {fetchImpl: async (url, options) => {
    const token = JSON.parse(options.body).access_token;
    assert.equal(token, access);
    calls.push(url);
    const count = Math.floor((calls.length - 1) / 2);
    const metadata = {item_id: 'item-' + count, institution_id: 'ins_synthetic', error: null};
    return Response.json(new URL(url).pathname === '/accounts/get'
      ? {accounts: [], item: metadata} : {item: metadata});
  }});
  assert.equal(result.connectionCount, 4); assert.equal(calls.length, 8);
});
test('rejects wrong key, tampered ciphertext and workspace binding without provider requests', async () => {
  const calls = [];
  const original = fixture();
  for (const bad of [
    {...original, vaultKey: Buffer.alloc(32, 9).toString('base64url')},
    {...original, instanceId: 'other-workspace'},
    {...original, ciphertext: Buffer.from(original.ciphertext, 'base64').subarray(0, 40).toString('base64')},
  ]) {
    await assert.rejects(diagnoseEncryptedSnapshot(bad, {fetchImpl: provider(calls)}));
  }
  assert.equal(calls.length, 0);
});
test('input cannot choose arbitrary endpoints, tokens, environments or paths', async () => {
  const calls = [];
  for (const extra of [{clientId: 1234567890}, {secret: 12345678901234567890}, {vaultKey: 12345678901234567890}, {environment: 'sandbox'}, {path: 'do-not-read'}, {endpoint: '/item/remove'},
    {accessToken: access}, {directory: '/private'}, {ciphertext: 'bad!!!'}, {instanceId: ''}]) {
    await assert.rejects(diagnoseEncryptedSnapshot(fixture(undefined, extra),
      {fetchImpl: provider(calls)}));
  }
  assert.equal(calls.length, 0);
});
test('provider identity mismatch never presents the returned bank data as the selected Item', async () => {
  const result = await diagnoseEncryptedSnapshot(fixture(), {
    fetchImpl: provider([], {id: 'different-item'}),
  });
  assert.deepEqual(result.connections, [{ordinal: 1, status: 'PROVIDER_IDENTITY_MISMATCH'}]);
});
test('provider failures expose only allowlisted status codes, without credentials or financial data', async () => {
  const result = await diagnoseEncryptedSnapshot(fixture(), {
    fetchImpl: provider([], {error: 'INVALID_ACCESS_TOKEN'}),
  });
  assert.equal(result.connections[0].classification, 'DIAGNOSTICS_INCOMPLETE');
  const output = JSON.stringify(result);
  for (const hidden of [secret, clientId, access, 'PRIVATE ACCOUNT NAME']) assert.equal(output.includes(hidden), false);
});
async function runChild(input, args = []) {
  const child = spawn(process.execPath, [fileURLToPath(new URL('../bank-diagnostic-probe.mjs', import.meta.url)), ...args],
    {env: {}, stdio: ['pipe', 'pipe', 'pipe']});
  const stdout = [], stderr = [];
  child.stdout.on('data', chunk => stdout.push(chunk)); child.stderr.on('data', chunk => stderr.push(chunk));
  child.stdin.on('error', () => {});
  child.stdin.end(input);
  const code = await new Promise((resolve, reject) => { child.once('exit', resolve); child.once('error', reject); });
  return {code, stdout: Buffer.concat(stdout).toString(), stderr: Buffer.concat(stderr).toString()};
}
test('one-shot child rejects malformed input and command-line secrets without echoing them', async () => {
  for (const [input, args] of [[secret + access, []], ['{}', [secret]]]) {
    const result = await runChild(input, args);
    assert.equal(result.code, 1);
    assert.equal(JSON.parse(result.stdout).status, 'ERROR');
    assert.equal(result.stderr, '');
    assert.equal(result.stdout.includes(secret), false);
    assert.equal(result.stdout.includes(access), false);
  }
});
test('one-shot child accepts stdin-only encrypted snapshots and exits without requests when target is absent', async () => {
  const result = await runChild(JSON.stringify(fixture({})));
  assert.equal(result.code, 0);
  assert.equal(JSON.parse(result.stdout).status, 'NO_MATCHING_CONNECTION');
  assert.equal(result.stderr, '');
});
test('one-shot child rejects oversized input without echoing its contents', async () => {
  const result = await runChild('x'.repeat(3 * 1024 * 1024 + 1));
  assert.equal(result.code, 1);
  assert.equal(JSON.parse(result.stdout).code, 'INPUT_TOO_LARGE');
  assert.equal(result.stderr, '');
});
