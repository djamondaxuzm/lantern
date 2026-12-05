import path from 'node:path';
import {CredentialVault} from './vault.mjs';
import {PlaidClient} from './plaid.mjs';
import {createBackend} from './service.mjs';

const keyText = process.env.CASHFLOW_VAULT_KEY || '';
if (!/^[A-Za-z0-9_-]{43}$/.test(keyText)) throw new Error('Set CASHFLOW_VAULT_KEY to 32 random bytes encoded as base64url.');
const directory = process.env.CASHFLOW_BACKEND_DATA;
if (!directory || !path.isAbsolute(directory)) throw new Error('CASHFLOW_BACKEND_DATA must name an absolute private data directory.');
const plaid = new PlaidClient({clientId: process.env.PLAID_CLIENT_ID, secret: process.env.PLAID_SECRET, environment: process.env.PLAID_ENV || 'sandbox'});
const vault = await new CredentialVault(path.join(directory, 'bank-credentials.enc'), Buffer.from(keyText, 'base64url')).load();
let server;
try { server = createBackend({vault, plaid, pairingKey: process.env.CASHFLOW_PAIRING_KEY}); }
catch (error) { await vault.close(); throw error; }
const host = process.env.CASHFLOW_BIND || '127.0.0.1';
if (!['127.0.0.1', '::1'].includes(host) && process.env.CASHFLOW_TLS_PROXY !== 'true') {
  await vault.close(); throw new Error('Non-loopback binding requires CASHFLOW_TLS_PROXY=true and an HTTPS reverse proxy.');
}
const port = Number(process.env.PORT || 8787);
if (!Number.isInteger(port) || port < 1 || port > 65535) { await vault.close(); throw new Error('Invalid PORT.'); }
server.once('error', async () => { await vault.close(); console.error('The private backend could not start. Check its bind address and port.'); process.exitCode = 1; });
server.listen(port, host, () => console.log(`Lantern private backend started (${plaid.environment}); bank payload logging is disabled.`));
let stopping = false;
async function stop() {
  if (stopping) return; stopping = true;
  const closed = new Promise(resolve => server.once('close', resolve));
  server.close(); server.closeIdleConnections();
  await closed;
  await vault.close();
}
process.once('SIGINT', stop); process.once('SIGTERM', stop);
