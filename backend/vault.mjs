import {createCipheriv, createDecipheriv, randomBytes, randomUUID} from 'node:crypto';
import {mkdir, readFile, writeFile, rename, open, unlink} from 'node:fs/promises';
import path from 'node:path';
import {acquireVaultLock} from './vault-lock.mjs';

const aad = Buffer.from('cashflow-private-bank-vault:v1');
const maximumBytes = 2 * 1024 * 1024;
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = (value, max = 2048) => typeof value === 'string' && value.length > 0 && value.length <= max && !/[\x00-\x1f]/.test(value);
function validateState(value) {
  if (!record(value) || value.version !== 1 || !text(value.userId, 256) || !record(value.connections) || !record(value.sessions)) throw new Error('Invalid vault');
  for (const [id, connection] of Object.entries(value.connections)) {
    if (!text(id, 256) || !record(connection) || !text(connection.accessToken) || !text(connection.createdAt, 100) || !Number.isFinite(Date.parse(connection.createdAt))) throw new Error('Invalid vault connection');
  }
  // Optional additive metadata: old vaults reopen without being rewritten.
  // Receipts contain only Item/session identifiers, never authorization tokens.
  if (value.removals !== undefined) {
    if (!record(value.removals) || Object.keys(value.removals).length > 32 ||
        Buffer.byteLength(JSON.stringify(value.removals)) > 256 * 1024) throw new Error('Invalid removal receipts');
    for (const [id, receipt] of Object.entries(value.removals)) {
      if (!text(id, 256) || !record(receipt) ||
          Object.keys(receipt).some(key => !['removedAt', 'sessionIds'].includes(key)) ||
          !text(receipt.removedAt, 40) || !Number.isFinite(Date.parse(receipt.removedAt)) ||
          !Array.isArray(receipt.sessionIds) || receipt.sessionIds.length > 512 ||
          receipt.sessionIds.some(id => !text(id, 256)) ||
          new Set(receipt.sessionIds).size !== receipt.sessionIds.length) throw new Error('Invalid removal receipt');
    }
  }
  for (const [id, session] of Object.entries(value.sessions)) {
    if (!text(id, 256) || !record(session) || !text(session.expiresAt, 100) || !Number.isFinite(Date.parse(session.expiresAt))) throw new Error('Invalid vault session');
    if (![session.linkToken, session.publicToken, session.connectionId].some(v => text(v))) throw new Error('Invalid vault session');
    for (const key of ['linkToken', 'publicToken', 'connectionId', 'reconnectId']) if (session[key] !== undefined && !text(session[key])) throw new Error('Invalid vault session');
  }
}

/** Small credential vault, never a transaction cache. The key is supplied by
 * the deployment's secret store and is not written next to this file. */
export class CredentialVault {
  constructor(file, key) {
    if (!Buffer.isBuffer(key) || key.length !== 32) throw new Error('Vault key must contain 32 random bytes.');
    this.file = file;
    this.key = Buffer.from(key);
    this.state = null;
    this.lock = null;
    this.saveTail = Promise.resolve();
    this.closing = false;
    this.loading = false;
  }

  async load() {
    if (this.lock || this.loading) throw new Error('Credential vault is already open.');
    this.loading = true;
    this.closing = false;
    try {
      await mkdir(path.dirname(this.file), {recursive: true, mode: 0o700});
      this.lock = await acquireVaultLock(this.file, this.key);
      this.file = this.lock.file;
    }
    catch { this.loading = false; throw new Error('Credential vault is in use or its existing lock needs review. Close the other connector; saved credentials were not reset.'); }
    try {
      let bytes;
      try { bytes = await readFile(this.file); }
      catch (error) { if (error.code !== 'ENOENT') throw error; }
      if (bytes) {
        if (bytes.length < 29 || bytes.length > maximumBytes || bytes[0] !== 1) throw new Error('Invalid vault');
        const decipher = createDecipheriv('aes-256-gcm', this.key, bytes.subarray(1, 13));
        decipher.setAAD(aad);
        decipher.setAuthTag(bytes.subarray(13, 29));
        this.state = JSON.parse(Buffer.concat([decipher.update(bytes.subarray(29)), decipher.final()]).toString('utf8'));
        validateState(this.state);
      } else {
        this.state = {version: 1, userId: randomUUID(), connections: {}, sessions: {}};
        await this.save();
      }
      return this;
    } catch {
      await this.close();
      throw new Error('The bank credential vault cannot be opened. Check its encryption key; existing data was not reset.');
    } finally { this.loading = false; }
  }

  async save() {
    if (!this.lock || this.closing) throw new Error('Credential vault is not open for writing.');
    this.lock.assertHeld();
    validateState(this.state);
    // Capture each call's state before queuing. Writes finish in call order,
    // and close waits for the final atomic rename before releasing the lock.
    const plaintext = Buffer.from(JSON.stringify(this.state));
    if (plaintext.length + 29 > maximumBytes) throw new Error('Credential vault capacity exceeded; existing data was not reset.');
    const result = this.saveTail.then(() => this.writeSnapshot(plaintext));
    this.saveTail = result.catch(() => {});
    return result;
  }

  async writeSnapshot(plaintext) {
    this.lock.assertHeld();
    const nonce = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', this.key, nonce);
    cipher.setAAD(aad);
    const encrypted = Buffer.concat([cipher.update(plaintext), cipher.final()]);
    const bytes = Buffer.concat([Buffer.from([1]), nonce, cipher.getAuthTag(), encrypted]);
    const temporary = `${this.file}.${randomUUID()}.tmp`;
    try {
      await writeFile(temporary, bytes, {mode: 0o600, flag: 'wx'});
      const handle = await open(temporary, 'r+');
      try { await handle.sync(); } finally { await handle.close(); }
      await rename(temporary, this.file);
    } finally { await unlink(temporary).catch(() => {}); }
  }

  async close() {
    this.closing = true;
    await this.saveTail;
    if (this.lock) {
      const lock = this.lock;
      this.lock = null;
      await lock.close();
    }
  }
}
