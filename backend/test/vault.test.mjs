import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {readFile, writeFile, readdir} from 'node:fs/promises';
import path from 'node:path';
import {CredentialVault} from '../vault.mjs';
import {temporary, cleanTemporary, now} from './helpers.mjs';

async function owned(t) {
  const directory = await temporary();
  const file = path.join(directory, 'credentials.enc');
  const key = randomBytes(32);
  const instances = [];
  const openVault = async (chosenKey = key) => {const vault = new CredentialVault(file, chosenKey); instances.push(vault); return vault.load();};
  t.after(async () => {for (const vault of instances) await vault.close(); await cleanTemporary(directory);});
  return {directory, file, key, openVault};
}
const connection = token => ({accessToken: token, institution: 'Synthetic bank', createdAt: now});

test('vault encrypts credentials, copies key material, and persists the last queued save before closing', async t => {
  const f = await owned(t);
  const key = Buffer.from(f.key);
  const vault = await f.openVault(key);
  key.fill(0);
  vault.state.connections.first = connection('plaintext-secret-first');
  const first = vault.save();
  vault.state.connections.second = connection('plaintext-secret-second');
  const second = vault.save();
  await Promise.all([first, second, vault.close()]);
  const bytes = await readFile(f.file);
  assert.equal(bytes[0], 1);
  assert.ok(!bytes.includes(Buffer.from('plaintext-secret')));
  const reopened = await f.openVault();
  assert.equal(reopened.state.connections.second.accessToken, 'plaintext-secret-second');
  assert.equal(reopened.state.connections.first.accessToken, 'plaintext-secret-first');
  await assert.rejects(vault.save(), /not open/);
  assert.equal((await readdir(f.directory)).filter(name => name.endsWith('.tmp')).length, 0);
});

test('wrong key and authenticated ciphertext tampering preserve existing vault bytes', async t => {
  const f = await owned(t);
  const vault = await f.openVault();
  vault.state.connections.bank = connection('synthetic-private-token');
  await vault.save(); await vault.close();
  const original = await readFile(f.file);
  await assert.rejects(f.openVault(randomBytes(32)), /existing data was not reset/);
  assert.deepEqual(await readFile(f.file), original);
  const corrupted = Buffer.from(original); corrupted[corrupted.length - 1] ^= 1;
  await writeFile(f.file, corrupted);
  await assert.rejects(f.openVault(), /existing data was not reset/);
  assert.deepEqual(await readFile(f.file), corrupted);
  await writeFile(f.file, original);
  const recovered = await f.openVault();
  assert.equal(recovered.state.connections.bank.accessToken, 'synthetic-private-token');
});

test('exclusive vault lock rejects a second writer and cannot be removed by its failure', async t => {
  const f = await owned(t);
  const first = await f.openVault();
  await assert.rejects(f.openVault(), /in use/);
  assert.ok((await readdir(f.directory)).includes('credentials.enc.lock'));
  await assert.rejects(first.load(), /already open/);
  await first.close();
  assert.ok(await f.openVault());
});

test('invalid schema or oversized state cannot replace a valid encrypted vault', async t => {
  const f = await owned(t);
  const vault = await f.openVault();
  const original = await readFile(f.file);
  const valid = structuredClone(vault.state);
  vault.state.connections = [];
  await assert.rejects(vault.save(), /Invalid vault/);
  assert.deepEqual(await readFile(f.file), original);
  vault.state = valid;
  vault.state.padding = 'x'.repeat(2 * 1024 * 1024);
  await assert.rejects(vault.save(), /capacity exceeded/);
  assert.deepEqual(await readFile(f.file), original);
  delete vault.state.padding;
  await vault.save();
});
