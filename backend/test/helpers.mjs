import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {mkdtemp, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {CredentialVault} from '../vault.mjs';
import {createBackend} from '../service.mjs';

export const now = '2026-12-04T12:00:00.000Z';
export const account = (id = 'checking', overrides = {}) => ({account_id: id, name: id, type: 'depository', subtype: 'checking', balances: {current: 1000.25, available: 980.25, iso_currency_code: 'USD'}, ...overrides});
export const transaction = (id, overrides = {}) => ({transaction_id: id, account_id: 'checking', amount: 12.34, date: '2026-12-03', iso_currency_code: 'USD', name: 'Synthetic store', pending: false, ...overrides});
export const page = (overrides = {}) => ({added: [], modified: [], removed: [], has_more: false, next_cursor: 'cursor-1', transactions_update_status: 'HISTORICAL_UPDATE_COMPLETE', ...overrides});

export async function temporary() {
  return mkdtemp(path.join(tmpdir(), 'cashflow-backend-test-'));
}
export async function cleanTemporary(directory) {
  const resolved = path.resolve(directory);
  assert.equal(path.dirname(resolved), path.resolve(tmpdir()));
  assert.ok(path.basename(resolved).startsWith('cashflow-backend-test-'));
  await rm(resolved, {recursive: true, force: true});
}

export async function fixture(t, {connected = true, handlers = {}} = {}) {
  const directory = await temporary();
  const vault = await new CredentialVault(path.join(directory, 'credentials.enc'), randomBytes(32)).load();
  if (connected) {
    vault.state.connections['item-test'] = {accessToken: 'synthetic-access-secret', institution: 'Synthetic bank', createdAt: now};
    await vault.save();
  }
  const calls = [];
  const plaid = {environment: 'sandbox', async call(endpoint, payload) {
    calls.push({endpoint, payload: structuredClone(payload)});
    if (handlers[endpoint]) return handlers[endpoint](payload, calls);
    if (endpoint === '/accounts/get') return {accounts: [account()], item: {institution_name: 'Synthetic bank'}};
    if (endpoint === '/transactions/sync') return page();
    if (endpoint === '/link/token/create') return {link_token: 'synthetic-link-secret', hosted_link_url: 'https://secure.plaid.com/link/synthetic'};
    if (endpoint === '/link/token/get') return {link_sessions: []};
    if (endpoint === '/item/remove') return {removed: true};
    throw new Error(`Unexpected fake endpoint ${endpoint}`);
  }};
  const pairingKey = randomBytes(32).toString('base64url');
  const server = createBackend({vault, plaid, pairingKey, clock: () => new Date(now)});
  await new Promise((resolve, reject) => {server.once('error', reject); server.listen(0, '127.0.0.1', resolve);});
  t.after(async () => {
    await new Promise(resolve => {server.close(resolve); server.closeAllConnections();});
    await vault.close();
    await cleanTemporary(directory);
  });
  const base = `http://127.0.0.1:${server.address().port}`;
  const request = async (route, {method = 'GET', body, headers = {}, raw} = {}) => {
    const response = await fetch(base + route, {method, headers: {Authorization: `Bearer ${pairingKey}`, ...(body === undefined && raw === undefined ? {} : {'Content-Type': 'application/json'}), ...headers}, body: raw ?? (body === undefined ? undefined : JSON.stringify(body))});
    const text = await response.text();
    return {status: response.status, body: JSON.parse(text), headers: response.headers, text};
  };
  const sync = (body = {}) => request('/v1/sync', {method: 'POST', body: {connectionId: 'item-test', cursor: null, selectedAccountIds: ['checking'], ...body}});
  return {vault, calls, handlers, server, base, request, sync};
}
