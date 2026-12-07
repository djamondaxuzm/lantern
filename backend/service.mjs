import {createServer} from 'node:http';
import {createHash, timingSafeEqual, randomUUID} from 'node:crypto';
import {BankError, downloadDelta, normalizedAccounts} from './plaid.mjs';
import {accountIdentity, matchingAccounts, duplicateIds} from './connection-identity.mjs';
import {diagnoseConnection} from './connection-diagnostics.mjs';

const hash = value => createHash('sha256').update(value).digest();
const safeString = (value, max = 256) => typeof value === 'string' && value.length > 0 && value.length <= max && !/[\x00-\x1f]/.test(value);
function fields(body, allowed) {
  if (Object.keys(body).some(key => !allowed.includes(key))) throw new BankError('INVALID_REQUEST', 'Unexpected request field.', 400);
}
function linkSuccessResults(sessions) {
  return sessions.flatMap(value => [
    ...(Array.isArray(value?.results?.item_add_results) ? value.results.item_add_results : []),
    ...(value?.on_success ? [{public_token: value.on_success.public_token, institution: value.on_success.metadata?.institution, accounts: value.on_success.metadata?.accounts}] : []),
  ]).filter(value => typeof value?.public_token === 'string' && value.public_token.length <= 2048);
}

export function createBackend({vault, plaid, pairingKey, clock = () => new Date()}) {
  if (!/^[A-Za-z0-9_-]{43,128}$/.test(pairingKey || '')) throw new Error('Pairing key must be at least 32 random bytes, base64url encoded.');
  const expected = hash(pairingKey);
  let queue = Promise.resolve(); let waiting = 0;
  let rateWindow = 0; let rateCount = 0; let draining = false;

  async function exclusive(operation) {
    if (draining) throw new BankError('STOPPING', 'The local bank connector is finishing its current work.', 503);
    if (waiting >= 5) throw new BankError('BUSY', 'Another bank operation is running. Try again shortly.', 429);
    waiting++;
    const previous = queue;
    let release; queue = new Promise(resolve => { release = resolve; });
    try { await previous; return await operation(); }
    finally { waiting--; release(); }
  }
  async function mutate(operation) {
    const prior = structuredClone(vault.state);
    try { const result = await operation(); await vault.save(); return result; }
    catch (error) { vault.state = prior; throw error; }
  }
  function connection(id) {
    if (!safeString(id) || !Object.hasOwn(vault.state.connections, id)) throw new BankError('NOT_FOUND', 'This bank is not connected to this backend.', 404);
    return vault.state.connections[id];
  }
  async function rememberIdentity(item, data, id) {
    // A failed save replaces state with its prior clone. Resolve by ID again
    // so the next bank in a review batch cannot mutate an abandoned object.
    const current = id ? connection(id) : item;
    const identity = accountIdentity(data.accounts, data.item, current.institution);
    if (JSON.stringify(identity) !== JSON.stringify(current.identity)) {
      await mutate(() => { (id ? connection(id) : current).identity = identity; });
    }
    return identity;
  }
  async function populateRelatedIdentities(identity, exceptId = null) {
    for (const [id, other] of Object.entries(vault.state.connections)) {
      if (id === exceptId || other.identity?.accounts?.length) continue;
      const name = (other.institution || '').trim().toLowerCase();
      if (!name || name === 'connected bank' || name !== identity.institution.toLowerCase()) continue;
      const data = await plaid.call('/accounts/get', {access_token: other.accessToken});
      await rememberIdentity(other, data, id);
    }
  }
  async function accountsFor(item, selectedIds = null) {
    const data = await plaid.call('/accounts/get', {access_token: item.accessToken});
    const institution = data.item?.institution_name || item.institution || 'Connected bank';
    const id = Object.entries(vault.state.connections).find(([, value]) => value === item)?.[0];
    const identity = await rememberIdentity(item, data, id);
    const normalized = normalizedAccounts(data.accounts, institution, clock().toISOString(), selectedIds);
    if (!selectedIds) {
      try { await populateRelatedIdentities(identity, id); }
      catch { normalized.warnings.push('An existing connection to this bank could not be checked for duplicates. Review bank connections before importing another copy.'); }
    }
    return {...normalized, duplicateConnectionIds: id ? duplicateIds(vault.state.connections, id) : []};
  }
  async function reviewConnections() {
    const connections = [];
    const entries = Object.entries(vault.state.connections);
    // Read institutions concurrently in small batches; commit metadata serially.
    for (let offset = 0; offset < entries.length; offset += 4) {
      const batch = entries.slice(offset, offset + 4);
      const responses = await Promise.allSettled(batch.map(([, item]) =>
        plaid.call('/accounts/get', {access_token: item.accessToken})));
      for (let index = 0; index < batch.length; index++) {
        const [id, item] = batch[index], response = responses[index];
        let accounts = [], warnings = [], error;
        if (response.status === 'fulfilled') {
          try {
            await rememberIdentity(item, response.value, id);
            ({accounts, warnings} = normalizedAccounts(response.value.accounts,
              response.value.item?.institution_name || item.institution, clock().toISOString()));
          } catch { error = 'Account details could not be verified. Saved records are preserved.'; }
        } else {
          error = response.reason instanceof BankError ? response.reason.message
            : 'This bank is unavailable. Saved records are preserved.';
        }
        connections.push({id, institution: item.institution || item.identity?.institution || 'Connected bank',
          accounts, warnings, ...(error ? {error} : {})});
      }
    }
    for (const item of connections) item.duplicateConnectionIds = duplicateIds(vault.state.connections, item.id);
    return {connections};
  }
  async function recoverSession(session) {
    if (session.connectionId) return session.connectionId;
    let result; let updateSucceeded = false;
    if (!session.publicToken) {
      const response = await plaid.call('/link/token/get', {link_token: session.linkToken});
      const sessions = Array.isArray(response.link_sessions) ? response.link_sessions : [];
      const successes = linkSuccessResults(sessions);
      updateSucceeded = successes.length > 0;
      result = successes.find(value => safeString(value.public_token, 2048));
    }
    // finished_at also occurs after cancellation. A documented success result
    // is required; update mode never exchanges or revokes the existing Item.
    if (session.reconnectId && updateSucceeded) {
      await mutate(() => { session.connectionId = session.reconnectId; delete session.linkToken; });
      return session.connectionId;
    }
    if (!result && !session.publicToken) return null;
    if (!session.publicToken) {
      const identity = accountIdentity(result.accounts, result.institution);
      await mutate(() => {
        session.publicToken = result.public_token;
        session.identity = identity;
        session.institution = typeof result.institution?.name === 'string' ? result.institution.name.slice(0, 100) : 'Connected bank';
      });
    }
    // Recheck persisted public-token retries too: another recovered session
    // may have connected these accounts after the original exchange failed.
    const identity = session.identity;
    if (Array.isArray(identity?.accounts) && identity.accounts.length) {
      try { await populateRelatedIdentities(identity); }
      catch { throw new BankError('DUPLICATE_REVIEW_REQUIRED',
        'An existing connection to this bank needs attention. Use Manage bank connections to repair it before adding another copy.', 409); }
      const existing = Object.entries(vault.state.connections);
      const certain = existing.filter(([, item]) =>
        matchingAccounts(identity, item.identity, {authoritativeOnly: true}).length);
      if (certain.length === 1) {
        await mutate(() => {
          session.connectionId = certain[0][0];
          session.notice = 'This bank account was already connected. Its existing connection was reused. Use Repair access / add accounts to share additional accounts without linking the bank again.';
          delete session.publicToken; delete session.linkToken;
        });
        return certain[0][0];
      }
      // A shared mask/name is useful for review, but cannot silently choose
      // one Item over another or discard an unfinished authorization.
      if (certain.length > 1 || existing.some(([, item]) =>
        matchingAccounts(identity, item.identity).length)) {
        throw new BankError('DUPLICATE_REVIEW_REQUIRED',
          'This may duplicate an existing bank connection. Use Manage bank connections to review the accounts and choose which connection to keep.', 409);
      }
    }
    const exchanged = await plaid.call('/item/public_token/exchange', {public_token: session.publicToken});
    if (!safeString(exchanged.item_id) || !safeString(exchanged.access_token, 2048)) throw new BankError('INVALID_BANK_DATA', 'Plaid returned incomplete bank credentials.');
    await mutate(() => {
      Object.defineProperty(vault.state.connections, exchanged.item_id, {value: {accessToken: exchanged.access_token, institution: session.institution || 'Connected bank', identity: session.identity, createdAt: clock().toISOString()}, enumerable: true, writable: true, configurable: true});
      session.connectionId = exchanged.item_id;
      delete session.publicToken; delete session.linkToken;
    });
    return session.connectionId;
  }
  async function recoveredConnections() {
    const warnings = [];
    for (const id of Object.keys(vault.state.sessions)) {
      const session = vault.state.sessions[id];
      if (session.connectionId) continue;
      if (Date.parse(session.expiresAt) + 6 * 3600_000 < clock().getTime()) {
        warnings.push('An older unfinished bank authorization may no longer be recoverable. Review your Plaid dashboard before creating a replacement connection.');
        continue;
      }
      try { await recoverSession(session); }
      catch { warnings.push('An unfinished bank authorization could not be recovered yet. Its encrypted recovery details were kept; retry before creating a replacement connection.'); }
    }
    return {connections: Object.entries(vault.state.connections).map(([id, value]) => ({id, institution: value.institution || 'Connected bank', createdAt: value.createdAt,
      duplicateConnectionIds: duplicateIds(vault.state.connections, id)})), warnings: [...new Set(warnings)]};
  }
  async function dispatch(method, pathname, body) {
    if (method === 'GET' || method === 'DELETE') fields(body, []);
    if (method === 'GET' && pathname === '/v1/status') return {version: 1, provider: 'plaid', environment: plaid.environment, instanceId: vault.state.userId, connections: Object.keys(vault.state.connections).length};
    if (method === 'GET' && pathname === '/v1/connections') return recoveredConnections();
    if (method === 'GET' && pathname === '/v1/connections/review') return reviewConnections();
    if (method === 'POST' && pathname === '/v1/link') {
      fields(body, ['reconnectId']);
      const reconnectId = body.reconnectId;
      if (reconnectId !== undefined && !safeString(reconnectId)) throw new BankError('INVALID_REQUEST', 'Invalid connection.', 400);
      const reconnect = reconnectId ? connection(reconnectId) : null;
      const current = clock();
      const sessions = Object.values(vault.state.sessions).filter(s => Date.parse(s.expiresAt) > current.getTime() && !s.connectionId && !s.cancelledAt);
      if (sessions.length >= 3) throw new BankError('LINK_LIMIT', 'Finish or cancel the current bank authorization before starting another.', 409);
      const request = {
        user: {client_user_id: vault.state.userId}, client_name: 'Lantern', country_codes: ['US'], language: 'en',
        hosted_link: {url_lifetime_seconds: 1800},
        ...(reconnect ? {access_token: reconnect.accessToken, update: {account_selection_enabled: true}} : {
          products: ['transactions'], transactions: {days_requested: 365},
        }),
        account_filters: {depository: {account_subtypes: ['checking', 'savings']},
          credit: {account_subtypes: ['credit card']}, loan: {account_subtypes: ['all']}},
      };
      const linked = await plaid.call('/link/token/create', request);
      let uri;
      try { uri = new URL(linked.hosted_link_url); } catch { throw new BankError('INVALID_BANK_DATA', 'Plaid did not provide an authorization page.'); }
      if (uri.protocol !== 'https:' || !uri.hostname.endsWith('.plaid.com') || uri.port || uri.username || uri.password || !safeString(linked.link_token, 2048)) throw new BankError('INVALID_BANK_DATA', 'Plaid returned an invalid authorization link.');
      const id = randomUUID();
      const expiresAt = new Date(current.getTime() + 30 * 60_000).toISOString();
      await mutate(() => {
        // Completed Items remain discoverable in /connections. Unfinished
        // sessions retain recovery evidence even after their Link URL expires.
        for (const [key, session] of Object.entries(vault.state.sessions)) if (session.connectionId && Date.parse(session.expiresAt) < current.getTime() - 86400_000) delete vault.state.sessions[key];
        vault.state.sessions[id] = {linkToken: linked.link_token, expiresAt, reconnectId};
      });
      return {sessionId: id, url: uri.href, expiresAt};
    }
    const sessionMatch = /^\/v1\/link\/([a-f0-9-]{36})$/.exec(pathname);
    if (sessionMatch && method === 'GET') {
      const session = vault.state.sessions[sessionMatch[1]];
      if (!session && Object.values(vault.state.removals || {}).some(receipt =>
          receipt.sessionIds.includes(sessionMatch[1]))) {
        throw new BankError('BANK_CONNECTION_REMOVED',
          'This bank was already disconnected. Its unfinished setup can be cleared without changing any other bank.', 410);
      }
      if (!session) throw new BankError('NOT_FOUND', 'This authorization session was not found.', 404);
      if (session.connectionId) {
        const normalized = await accountsFor(connection(session.connectionId));
        return {status: 'ready', connectionId: session.connectionId, ...normalized,
          warnings: [...normalized.warnings, ...(session.notice ? [session.notice] : [])]};
      }
      if (Date.parse(session.expiresAt) < clock().getTime()) throw new BankError('LINK_EXPIRED', 'Bank authorization expired. Start a new connection.', 410);
      const id = await recoverSession(session);
      if (!id) return {status: 'pending'};
      const normalized = await accountsFor(connection(id));
      return {status: 'ready', connectionId: id, ...normalized,
        warnings: [...normalized.warnings, ...(session.notice ? [session.notice] : [])]};
    }
    if (sessionMatch && method === 'DELETE') {
      const session = vault.state.sessions[sessionMatch[1]];
      if (!session) return {cancelled: true, recoveryPending: false};
      // Closing account selection cannot undo completed bank authorization.
      // Retain the Link token first, including when a network request fails or
      // authorization completes in the still-open browser just after this call.
      await mutate(() => { session.cancelledAt = clock().toISOString(); });
      let id = session.connectionId;
      try { id = await recoverSession(session); } catch { /* /connections retries. */ }
      return {cancelled: true, ...(id ? {connectionId: id} : {}), recoveryPending: !id};
    }
    const accountMatch = /^\/v1\/connections\/([^/]+)\/accounts$/.exec(pathname);
    if (method === 'GET' && accountMatch) return {connectionId: decodeURIComponent(accountMatch[1]), ...await accountsFor(connection(decodeURIComponent(accountMatch[1])))};
    if (method === 'POST' && pathname === '/v1/sync') {
      fields(body, ['connectionId', 'cursor', 'selectedAccountIds']);
      const item = connection(body.connectionId);
      if (body.cursor !== null && body.cursor !== undefined && (typeof body.cursor !== 'string' || body.cursor.length > 4096)) throw new BankError('INVALID_REQUEST', 'Invalid sync cursor.', 400);
      if (!Array.isArray(body.selectedAccountIds) || body.selectedAccountIds.length < 1 || body.selectedAccountIds.length > 100 || body.selectedAccountIds.some(id => !safeString(id)) || new Set(body.selectedAccountIds).size !== body.selectedAccountIds.length) throw new BankError('INVALID_REQUEST', 'Select one or more distinct bank accounts.', 400);
      const selectedIds = new Set(body.selectedAccountIds);
      // Confirm selection before downloading the item-wide delta. Keep the
      // item cursor (not per-account cursors), filtering only after retrieval.
      const normalized = await accountsFor(item, selectedIds);
      const transactionIds = new Set(normalized.accounts.filter(a => a.supportsTransactions !== false).map(a => a.id));
      let delta;
      if (!transactionIds.size) {
        normalized.warnings.push('Loan balances are included in debt and net worth. Loan transaction history is not imported.');
        return {connectionId: body.connectionId, ...normalized, nextCursor: body.cursor ?? null,
          transactionsSynced: false, fetchedAt: clock().toISOString(), historyStatus: 'BALANCES_ONLY'};
      }
      try {
        delta = await downloadDelta(plaid, item.accessToken, body.cursor, transactionIds);
      } catch (error) {
        // Current account balances are independently usable. Never advance the
        // ledger cursor or replace history after an incomplete transaction fetch.
        if (!(error instanceof BankError)) throw error;
        normalized.warnings.push('Balances updated; transaction history could not refresh. Saved history and its sync position were kept. ' + error.message);
        return {connectionId: body.connectionId, ...normalized, nextCursor: body.cursor ?? null,
          transactionsSynced: false, fetchedAt: clock().toISOString(), historyStatus: 'TRANSACTIONS_UNAVAILABLE'};
      }
      const byId = new Map(normalized.accounts.map(a => [a.id, a]));
      for (const row of delta.changes) {
        const account = byId.get(row.accountId);
        if (account) { const {accountId, ...entry} = row; account.transactions.push(entry); }
      }
      for (const row of delta.removals) byId.get(row.accountId)?.removedTransactionIds.push(row.id);
      // Never advance the cursor over changes for an account that disappeared
      // from the provider response: that would silently lose corrections.
      const missing = [...delta.changes, ...delta.removals].some(row => !byId.has(row.accountId));
      if (missing) throw new BankError('ACCOUNT_CHANGED', 'An account in this update is unavailable or unsupported. Saved data and the sync cursor are unchanged.');
      if (delta.status === 'NOT_READY') normalized.warnings.push('Plaid is still preparing transaction history. Sync again in a few minutes.');
      if (delta.status === 'INITIAL_UPDATE_COMPLETE') normalized.warnings.push('Recent transactions are ready; older history is still downloading at Plaid.');
      return {connectionId: body.connectionId, ...normalized, nextCursor: delta.nextCursor, transactionsSynced: true, fetchedAt: clock().toISOString(), historyStatus: delta.status};
    }
    const diagnosticMatch = /^\/v1\/connections\/([^/]+)\/diagnostics$/.exec(pathname);
    if (method === 'GET' && diagnosticMatch) {
      const id = decodeURIComponent(diagnosticMatch[1]);
      return {connectionId: id, ...await diagnoseConnection(plaid, connection(id))};
    }
    const deleteMatch = /^\/v1\/connections\/([^/]+)$/.exec(pathname);
    if (method === 'DELETE' && deleteMatch) {
      let id;
      try { id = decodeURIComponent(deleteMatch[1]); } catch {
        throw new BankError('INVALID_REQUEST', 'Invalid bank connection identifier.', 400);
      }
      if (!safeString(id) || /[\x00-\x1f\x7f]/.test(id)) {
        throw new BankError('INVALID_REQUEST', 'Invalid bank connection identifier.', 400);
      }
      const item = Object.hasOwn(vault.state.connections, id) ? vault.state.connections[id] : null;
      if (item) {
        try {
          const result = await plaid.call('/item/remove', {access_token: item.accessToken});
          // Modern Plaid returns request_id; only old API versions return removed.
          if (!result || result.removed === false ||
              (!safeString(result.request_id, 256) && result.removed !== true)) {
            throw new BankError('DISCONNECT_NOT_CONFIRMED',
              'The bank provider did not confirm removal. The saved connection was kept; retry disconnecting this bank.');
          }
        } catch (error) {
          // INVALID_ACCESS_TOKEN can also mean a different environment or
          // developer account. It is not proof that an Item was revoked.
          if (error instanceof BankError && error.code === 'INVALID_ACCESS_TOKEN') {
            throw new BankError('DISCONNECT_NOT_CONFIRMED',
              'Plaid could not confirm this bank was removed. Its saved connection was kept. Check the bank connection settings and retry.');
          }
          if (!(error instanceof BankError) || error.code !== 'ITEM_NOT_FOUND') throw error;
        }
      }
      const matchingSessions = Object.entries(vault.state.sessions)
        .filter(([, session]) => session.connectionId === id || session.reconnectId === id)
        .sort((a, b) => Date.parse(a[1].expiresAt) - Date.parse(b[1].expiresAt));
      const previousReceipt = Object.hasOwn(vault.state.removals || {}, id)
        ? vault.state.removals[id] : null;
      const removedSessionIds = [...new Set([
        ...(!item ? previousReceipt?.sessionIds || [] : []),
        ...matchingSessions.map(([key]) => key),
      ])];
      if (item || matchingSessions.length) {
        try {
          await mutate(() => {
            delete vault.state.connections[id];
            for (const [key] of matchingSessions) delete vault.state.sessions[key];
            // Commit acknowledgment metadata with removal. If the HTTP reply is
            // lost, retries and a restarted app can finish their local cleanup.
            // Keep recent receipts bounded; pruned ancient setup can still be
            // explicitly cancelled through the idempotent session DELETE route.
            const receipts = vault.state.removals ||= {};
            delete receipts[id];
            Object.defineProperty(receipts, id, {value: {
              removedAt: clock().toISOString(), sessionIds: removedSessionIds.slice(-512),
            }, enumerable: true, writable: true, configurable: true});
            while (Object.keys(receipts).length > 32 ||
                Buffer.byteLength(JSON.stringify(receipts)) > 256 * 1024) {
              delete receipts[Object.keys(receipts)[0]];
            }
          });
        } catch {
          throw new BankError('DISCONNECT_SAVE_FAILED',
            'Bank access removal was confirmed, but the connector could not save it. Retry disconnecting this bank. Saved financial records and other bank links were kept.', 503);
        }
      }
      return {disconnected: true, connectionId: id, removedSessionIds};
    }
    throw new BankError('NOT_FOUND', 'Unknown bank service endpoint.', 404);
  }

  const server = createServer(async (request, response) => {
    const headers = {'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer'};
    const send = (status, body) => { if (!response.destroyed) { response.writeHead(status, headers); response.end(JSON.stringify(body)); } };
    try {
      // This is a native-app API, not a browser API. No permissive CORS, no
      // query-string credentials, and no unauthenticated health/data endpoints.
      if (request.headers.origin || request.headers['sec-fetch-site']) throw new BankError('FORBIDDEN', 'Browser access to this private API is not permitted.', 403);
      const token = request.headers.authorization?.replace(/^Bearer /, '') || '';
      if (!request.headers.authorization?.startsWith('Bearer ') || !timingSafeEqual(expected, hash(token))) throw new BankError('UNAUTHORIZED', 'The backend pairing key was rejected.', 401);
      const now = clock().getTime();
      if (now - rateWindow > 60_000) { rateWindow = now; rateCount = 0; }
      if (++rateCount > 90) throw new BankError('RATE_LIMIT', 'Too many requests. Wait a minute before trying again.', 429);
      const url = new URL(request.url, 'http://private.invalid');
      if (url.search || url.hash) throw new BankError('INVALID_REQUEST', 'Query parameters are not accepted.', 400);
      const chunks = []; let length = 0;
      for await (const chunk of request.iterator({destroyOnReturn: false})) {
        length += chunk.length;
        if (length > 8192) { request.resume(); throw new BankError('INVALID_REQUEST', 'Request body is too large.', 413); }
        chunks.push(chunk);
      }
      let raw;
      try { raw = new TextDecoder('utf-8', {fatal: true}).decode(Buffer.concat(chunks)); }
      catch { throw new BankError('INVALID_REQUEST', 'Invalid UTF-8 JSON.', 400); }
      let body = {};
      if (raw) {
        if (!request.headers['content-type']?.startsWith('application/json')) throw new BankError('INVALID_REQUEST', 'JSON is required.', 415);
        try { body = JSON.parse(raw); } catch { throw new BankError('INVALID_REQUEST', 'Invalid JSON.', 400); }
        if (!body || Array.isArray(body) || typeof body !== 'object') throw new BankError('INVALID_REQUEST', 'A JSON object is required.', 400);
      }
      send(200, await exclusive(() => dispatch(request.method, url.pathname, body)));
    } catch (error) {
      if (error instanceof BankError) send(error.status, {error: {code: /^[A-Z0-9_]{1,80}$/.test(error.code) ? error.code : 'BANK_ERROR', message: error.message}});
      else send(500, {error: {code: 'BACKEND_ERROR', message: 'The private backend could not complete this operation. Your saved app data was not reset.'}});
    }
  });
  server.drainBankOperations = async () => { draining = true; await queue; };
  server.requestTimeout = 15_000;
  server.headersTimeout = 10_000;
  server.keepAliveTimeout = 5_000;
  server.maxHeadersCount = 30;
  return server;
}
