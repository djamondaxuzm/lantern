// App-owned subprocess: secrets arrive over stdin, never command arguments.
// Closing the parent pipe closes the server and releases its vault lock.
import path from 'node:path';
import {CredentialVault} from './vault.mjs';
import {PlaidClient} from './plaid.mjs';
import {createBackend} from './service.mjs';

let parentClosed = false;
let initializing = true;
let server;
let vault;
let stopping;
const output = value => process.stdout.write(JSON.stringify(value) + '\n');

async function stop() {
  if (stopping) return stopping;
  stopping = (async () => {
    if (server?.listening) {
      const drained = server.drainBankOperations();
      const closed = new Promise(resolve => server.close(resolve));
      server.closeIdleConnections();
      await drained;
      server.closeAllConnections();
      await closed;
    }
    await vault?.close();
  })();
  return stopping;
}

process.stdin.once('end', () => { parentClosed = true; if (!initializing) void stop(); });
process.once('SIGTERM', () => { parentClosed = true; if (!initializing) void stop(); });
process.once('SIGINT', () => { parentClosed = true; if (!initializing) void stop(); });

async function configuration() {
  return new Promise((resolve, reject) => {
    let bytes = Buffer.alloc(0);
    const timer = setTimeout(() => done(new Error('START_TIMEOUT')), 15000);
    function done(error, value) {
      clearTimeout(timer);
      process.stdin.off('data', data);
      process.stdin.off('error', failed);
      process.stdin.off('end', ended);
      bytes.fill(0);
      if (error) reject(error); else resolve(value);
    }
    const failed = () => done(new Error('INPUT_FAILED'));
    const ended = () => done(new Error('INPUT_ENDED'));
    function data(chunk) {
      if (bytes.length + chunk.length > 16384) return done(new Error('INPUT_TOO_LARGE'));
      bytes = Buffer.concat([bytes, chunk]);
      const newline = bytes.indexOf(10);
      if (newline < 0) return;
      try {
        if (bytes.subarray(newline + 1).toString('utf8').trim()) throw new Error();
        const value = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(bytes.subarray(0, newline)));
        const allowed = ['version', 'directory', 'clientId', 'secret', 'environment', 'pairingKey', 'vaultKey'];
        if (!value || Array.isArray(value) || Object.keys(value).some(key => !allowed.includes(key)) ||
            value.version !== 1 || !path.isAbsolute(value.directory || '') ||
            !['production', 'sandbox'].includes(value.environment) ||
            !/^[A-Za-z0-9_-]{10,256}$/.test(value.clientId || '') ||
            !/^[A-Za-z0-9_-]{20,256}$/.test(value.secret || '') ||
            !/^[A-Za-z0-9_-]{43}$/.test(value.pairingKey || '') ||
            !/^[A-Za-z0-9_-]{43}$/.test(value.vaultKey || '')) throw new Error();
        done(null, value);
      } catch { done(new Error('CONFIGURATION_INVALID')); }
    }
    process.stdin.on('data', data);
    process.stdin.once('error', failed);
    process.stdin.once('end', ended);
    process.stdin.resume();
  });
}

try {
  const config = await configuration();
  if (parentClosed) throw new Error('PARENT_CLOSED');
  const plaid = new PlaidClient({
    clientId: config.clientId, secret: config.secret, environment: config.environment,
  });
  vault = await new CredentialVault(
    path.join(config.directory, 'bank-credentials.enc'),
    Buffer.from(config.vaultKey, 'base64url'),
  ).load();
  if (parentClosed) {
    initializing = false;
    await vault.close();
  } else {
    server = createBackend({vault, plaid, pairingKey: config.pairingKey});
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(0, '127.0.0.1', resolve);
    });
    initializing = false;
    if (parentClosed) await stop();
    else output({version: 1, status: 'ready', port: server.address().port, instanceId: vault.state.userId, environment: plaid.environment});
  }
  delete config.secret;
  delete config.vaultKey;
  delete config.pairingKey;
} catch {
  initializing = false;
  await stop().catch(() => {});
  // Neither exception details nor provider credentials are written to a pipe.
  output({version: 1, status: 'error', code: 'LOCAL_CONNECTOR_START_FAILED'});
  process.exitCode = 1;
  process.stdin.destroy();
}
