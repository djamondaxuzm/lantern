// One-shot support probe. No filesystem, vault writer, HTTP server or Link API.
// Secrets and the immutable encrypted snapshot arrive only through stdin.
import {createDecipheriv} from 'node:crypto';
import {pathToFileURL} from 'node:url';
import {PlaidClient} from './plaid.mjs';
import {diagnoseConnection} from './connection-diagnostics.mjs';

const maximumCiphertextBytes = 2 * 1024 * 1024;
const maximumInputBytes = 3 * 1024 * 1024;
const maximumConnections = 4;
const targetInstitution = 'monterey credit union';
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = (value, max = 256) => typeof value === 'string' && value.length > 0 &&
  value.length <= max && !/[\x00-\x1f\x7f]/.test(value);
const institution = value => typeof value === 'string' ? value.trim().toLowerCase().replace(/\s+/g, ' ') : '';
class ProbeError extends Error {
  constructor(code) { super(code); this.code = code; }
}
const fail = code => { throw new ProbeError(code); };

function decodeInput(input) {
  const allowed = ['version', 'environment', 'clientId', 'secret', 'vaultKey', 'instanceId', 'ciphertext'];
  if (!record(input) || Object.keys(input).some(key => !allowed.includes(key)) ||
      input.version !== 1 || input.environment !== 'production' ||
      typeof input.clientId !== 'string' || typeof input.secret !== 'string' ||
      typeof input.vaultKey !== 'string' ||
      !/^[A-Za-z0-9_-]{10,256}$/.test(input.clientId || '') ||
      !/^[A-Za-z0-9_-]{20,256}$/.test(input.secret || '') ||
      !/^[A-Za-z0-9_-]{43}$/.test(input.vaultKey || '') ||
      !text(input.instanceId) || typeof input.ciphertext !== 'string' ||
      input.ciphertext.length > Math.ceil(maximumCiphertextBytes / 3) * 4 ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(input.ciphertext)) {
    fail('INVALID_DIAGNOSTIC_INPUT');
  }
  const key = Buffer.from(input.vaultKey, 'base64url');
  const encrypted = Buffer.from(input.ciphertext, 'base64');
  if (key.length !== 32 || key.toString('base64url') !== input.vaultKey ||
      encrypted.length < 29 || encrypted.length > maximumCiphertextBytes ||
      encrypted[0] !== 1 || encrypted.toString('base64') !== input.ciphertext) {
    key.fill(0); encrypted.fill(0); fail('INVALID_ENCRYPTED_SNAPSHOT');
  }
  return {key, encrypted};
}

function readSnapshot(input, key, encrypted) {
  let plaintext;
  try {
    const decipher = createDecipheriv('aes-256-gcm', key, encrypted.subarray(1, 13));
    decipher.setAAD(Buffer.from('cashflow-private-bank-vault:v1'));
    decipher.setAuthTag(encrypted.subarray(13, 29));
    plaintext = Buffer.concat([decipher.update(encrypted.subarray(29)), decipher.final()]);
    const value = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(plaintext));
    if (!record(value) || value.version !== 1 || value.userId !== input.instanceId ||
        !record(value.connections) || !record(value.sessions) ||
        Object.keys(value.connections).length > 1000) fail('SNAPSHOT_IDENTITY_MISMATCH');
    return value;
  } catch (error) {
    if (error instanceof ProbeError) throw error;
    fail('SNAPSHOT_CANNOT_BE_READ');
  } finally { plaintext?.fill(0); }
}

/** Test injection replaces only the network transport; production always uses Plaid's fixed origin. */
export async function diagnoseEncryptedSnapshot(input, {fetchImpl = fetch} = {}) {
  let key, encrypted, snapshot;
  try {
    ({key, encrypted} = decodeInput(input));
    snapshot = readSnapshot(input, key, encrypted);
    const selected = Object.entries(snapshot.connections).filter(([, item]) =>
      record(item) && [item.institution, item.identity?.institution].some(value =>
        institution(value) === targetInstitution));
    if (!selected.length) return {version: 1, status: 'NO_MATCHING_CONNECTION', connectionCount: 0, connections: []};
    if (selected.length > maximumConnections) fail('TOO_MANY_MATCHING_CONNECTIONS');
    for (const [id, item] of selected) {
      if (!/^[A-Za-z0-9_-]{1,128}$/.test(id) || !text(item.accessToken, 2048) ||
          /^(?:access|public|link|processor)-(?:sandbox|production|development)-/i.test(id) ||
          [item.accessToken, input.clientId, input.secret].some(secret => id.includes(secret))) {
        fail('INVALID_MATCHING_CONNECTION');
      }
      const names = [item.institution, item.identity?.institution].map(institution)
        .filter(name => name && name !== 'connected bank');
      if (names.some(name => name !== targetInstitution)) fail('TARGET_IDENTITY_MISMATCH');
    }
    const transport = new PlaidClient({clientId: input.clientId, secret: input.secret,
      environment: input.environment, fetchImpl});
    const allowedTokens = new Set(selected.map(([, item]) => item.accessToken));
    const readonlyPlaid = {
      clientId: input.clientId, secret: input.secret,
      call(endpoint, body) {
        if (!['/accounts/get', '/item/get'].includes(endpoint) || !record(body) ||
            Object.keys(body).length !== 1 || !allowedTokens.has(body.access_token)) {
          fail('DIAGNOSTIC_OPERATION_REJECTED');
        }
        return transport.call(endpoint, body);
      },
    };
    const connections = [];
    for (let index = 0; index < selected.length; index++) {
      const [id, item] = selected[index];
      const diagnostic = await diagnoseConnection(readonlyPlaid, item);
      if ((diagnostic.item.itemId && diagnostic.item.itemId !== id) ||
          (diagnostic.item.institutionId && text(item.identity?.institutionId) &&
           diagnostic.item.institutionId !== item.identity.institutionId)) {
        connections.push({ordinal: index + 1, status: 'PROVIDER_IDENTITY_MISMATCH'});
      } else connections.push({ordinal: index + 1, status: 'DIAGNOSED', connectionId: id, ...diagnostic});
    }
    return {version: 1, status: 'COMPLETE', connectionCount: selected.length, connections};
  } finally {
    key?.fill(0); encrypted?.fill(0);
    if (snapshot?.connections) {
      for (const item of Object.values(snapshot.connections)) if (record(item)) delete item.accessToken;
    }
    // JS strings cannot be reliably zeroed; the one-shot process exits and never
    // logs them. Only encrypted data or the redacted result may leave its pipes.
  }
}

async function readInput(stream) {
  return new Promise((resolve, reject) => {
    const chunks = []; let length = 0; let settled = false;
    const timer = setTimeout(() => finish(new ProbeError('INPUT_TIMEOUT')), 15000);
    function finish(error, value) {
      if (settled) return;
      settled = true; clearTimeout(timer);
      stream.off('data', data); stream.off('end', ended); stream.off('error', failed);
      for (const chunk of chunks) chunk.fill(0);
      stream.pause();
      if (error) reject(error); else resolve(value);
    }
    function data(chunk) {
      length += chunk.length;
      if (length > maximumInputBytes) return finish(new ProbeError('INPUT_TOO_LARGE'));
      chunks.push(Buffer.from(chunk));
    }
    function ended() {
      let bytes;
      try {
        bytes = Buffer.concat(chunks);
        const value = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(bytes));
        finish(null, value);
      } catch { finish(new ProbeError('INPUT_INVALID')); }
      finally { bytes?.fill(0); }
    }
    const failed = () => finish(new ProbeError('INPUT_FAILED'));
    stream.on('data', data); stream.once('end', ended); stream.once('error', failed);
  });
}

async function main() {
  let input;
  try {
    if (process.argv.length !== 2) fail('ARGUMENTS_REJECTED');
    input = await readInput(process.stdin);
    const result = await diagnoseEncryptedSnapshot(input);
    process.stdout.write(JSON.stringify(result) + '\n');
  } catch (error) {
    process.stdout.write(JSON.stringify({version: 1, status: 'ERROR',
      code: error instanceof ProbeError ? error.code : 'DIAGNOSTIC_FAILED'}) + '\n');
    process.exitCode = 1;
  } finally {
    if (record(input)) for (const key of Object.keys(input)) delete input[key];
    process.stdin.destroy();
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
