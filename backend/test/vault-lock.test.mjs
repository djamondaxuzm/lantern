import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {readFile, writeFile, unlink, symlink, readdir} from 'node:fs/promises';
import path from 'node:path';
import {CredentialVault} from '../vault.mjs';
import {temporary, cleanTemporary, now} from './helpers.mjs';

const supportsRecovery = ['win32', 'linux'].includes(process.platform);
const childProgram = [
  "import {CredentialVault} from " + JSON.stringify(new URL('../vault.mjs', import.meta.url).href) + ';',
  "import {once} from 'node:events';",
  "import {createInterface} from 'node:readline';",
  'const lines = createInterface({input: process.stdin});',
  "const [line] = await once(lines, 'line');",
  'lines.close();',
  'const config = JSON.parse(line);',
  'const vault = await new CredentialVault(config.file, Buffer.from(config.keyHex, "hex")).load();',
  'let stopping = false;',
  'async function stop() { if (stopping) return; stopping = true; await vault.close(); }',
  "process.stdin.once('end', () => { void stop(); });",
  'process.stdin.resume();',
  "process.stdout.write(JSON.stringify({ready: true, identity: vault.state.userId}) + '\\n');",
].join('\n');

async function fixture(t) {
  const directory = await temporary();
  const file = path.join(directory, 'credentials.enc');
  const marker = file + '.lock';
  const key = randomBytes(32);
  const children = [];
  const vaults = [];
  const openVault = async (chosenKey = key, chosenFile = file) => {
    const vault = new CredentialVault(chosenFile, chosenKey);
    vaults.push(vault);
    return vault.load();
  };
  async function startChild() {
    const child = spawn(process.execPath, ['--input-type=module', '-e', childProgram], {
      env: {...process.env, NODE_OPTIONS: ''}, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true,
    });
    const exited = once(child, 'exit');
    const lines = createInterface({input: child.stdout});
    let diagnostics = '';
    child.stderr.on('data', chunk => { diagnostics += chunk; });
    const owned = {child, exited, lines, diagnostics: () => diagnostics};
    children.push(owned);
    const ready = Promise.race([
      once(lines, 'line').then(([line]) => JSON.parse(line)),
      exited.then(([code]) => { throw new Error('Synthetic lock owner exited early: ' + code); }),
    ]);
    child.stdin.write(JSON.stringify({file, keyHex: key.toString('hex')}) + '\n');
    assert.equal((await ready).ready, true);
    return owned;
  }
  async function crash(child) {
    assert.equal(child.child.kill('SIGKILL'), true);
    await child.exited;
    child.lines.close();
  }
  t.after(async () => {
    for (const owned of children) {
      if (owned.child.exitCode === null && owned.child.signalCode === null) owned.child.kill('SIGKILL');
      await owned.exited.catch(() => {});
      owned.lines.close();
    }
    for (const vault of vaults) await vault.close();
    await cleanTemporary(directory);
  });
  const seeded = await openVault();
  seeded.state.connections['synthetic-item'] = {
    accessToken: 'synthetic-private-access-token', institution: 'Synthetic bank', createdAt: now,
  };
  seeded.state.sessions['pending-authorization'] = {
    linkToken: 'synthetic-pending-link-token', expiresAt: '2026-12-08T12:00:00.000Z',
  };
  await seeded.save();
  const originalState = structuredClone(seeded.state);
  await seeded.close();
  return {directory, file, marker, key, openVault, startChild, crash, originalState};
}

test('crashed v2 owner is recovered without changing credentials or pending authorization', {
  skip: !supportsRecovery, timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const encrypted = await readFile(f.file);
  const child = await f.startChild();
  const abandoned = await readFile(f.marker);
  const originalMarker = JSON.parse(abandoned);
  assert.equal(originalMarker.version, 2);
  assert(!abandoned.includes(Buffer.from(f.directory)));
  assert(!abandoned.includes(Buffer.from(f.key.toString('hex'))));
  await f.crash(child);
  assert.deepEqual(await readFile(f.marker), abandoned);
  const recovered = await f.openVault();
  assert.deepEqual(recovered.state, f.originalState);
  assert.deepEqual(await readFile(f.file), encrypted);
  const replacement = JSON.parse(await readFile(f.marker));
  assert.notEqual(replacement.nonce, originalMarker.nonce);
  assert.equal(replacement.identity, originalMarker.identity);
  await recovered.close();
  await assert.rejects(readFile(f.marker), {code: 'ENOENT'});
  assert.equal((await readdir(f.directory)).filter(name => name.endsWith('.pending')).length, 0);
});

test('a live owner in another process cannot be replaced or have its marker removed', {
  timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const child = await f.startChild();
  const before = await readFile(f.marker);
  const encrypted = await readFile(f.file);
  await assert.rejects(f.openVault(), /in use/);
  assert.deepEqual(await readFile(f.marker), before);
  assert.deepEqual(await readFile(f.file), encrypted);
  assert.equal(child.child.exitCode, null);
  assert.equal(child.child.signalCode, null);
  child.child.stdin.end();
  assert.equal((await child.exited)[0], 0);
  assert.equal(child.diagnostics(), '');
  assert.deepEqual((await f.openVault()).state, f.originalState);
});

test('empty legacy and unknown locks are preserved and never guessed stale', async t => {
  const f = await fixture(t);
  const encrypted = await readFile(f.file);
  for (const marker of ['', '{"version":1}', '{"protocol":"other-owner","version":2}']) {
    await writeFile(f.marker, marker, {flag: 'wx'});
    await assert.rejects(f.openVault(), /in use/);
    assert.equal(await readFile(f.marker, 'utf8'), marker);
    assert.deepEqual(await readFile(f.file), encrypted);
    // Only the fixture removes its own deliberately manufactured legacy lock.
    await unlink(f.marker);
    const reopened = await f.openVault();
    assert.deepEqual(reopened.state, f.originalState);
    await reopened.close();
  }
});

test('tampered v2 ownership records fail closed and release the transient OS guard', {
  skip: !supportsRecovery, timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const child = await f.startChild();
  const validBytes = await readFile(f.marker);
  const valid = JSON.parse(validBytes);
  await f.crash(child);
  const encrypted = await readFile(f.file);
  const altered = [
    {...valid, version: 3},
    {...valid, identity: '0'.repeat(64)},
    {...valid, guard: 'unsupported-guard'},
    {...valid, nonce: '0'.repeat(32)},
    {...valid, authentication: '0'.repeat(64)},
    {...valid, unexpected: true},
  ].map(value => Buffer.from(JSON.stringify(value)));
  altered.push(Buffer.alloc(1025, 32), Buffer.from([0xff, 0xfe]));
  for (const bytes of altered) {
    await writeFile(f.marker, bytes);
    await assert.rejects(f.openVault(), /in use/);
    assert.deepEqual(await readFile(f.marker), bytes);
    assert.deepEqual(await readFile(f.file), encrypted);
  }
  await writeFile(f.marker, validBytes);
  assert.deepEqual((await f.openVault()).state, f.originalState);
});

test('wrong key cannot recover an abandoned marker or change its encrypted vault', {
  skip: !supportsRecovery, timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const child = await f.startChild();
  const marker = await readFile(f.marker);
  const encrypted = await readFile(f.file);
  await f.crash(child);
  await assert.rejects(f.openVault(randomBytes(32)), /in use/);
  assert.deepEqual(await readFile(f.marker), marker);
  assert.deepEqual(await readFile(f.file), encrypted);
  assert.deepEqual((await f.openVault()).state, f.originalState);
});

test('closing never removes a replaced ownership marker', async t => {
  const f = await fixture(t);
  const vault = await f.openVault();
  const encrypted = await readFile(f.file);
  await unlink(f.marker);
  const unrelated = 'external owner record';
  await writeFile(f.marker, unrelated, {flag: 'wx'});
  await assert.rejects(vault.close(), /ownership changed|in use/);
  assert.equal(await readFile(f.marker, 'utf8'), unrelated);
  assert.deepEqual(await readFile(f.file), encrypted);
  await assert.rejects(f.openVault(), /in use/);
  await unlink(f.marker);
  assert.deepEqual((await f.openVault()).state, f.originalState);
});

test('canonical directory aliases share the same process guard', {
  skip: !supportsRecovery,
}, async t => {
  const f = await fixture(t);
  const alias = path.join(f.directory, 'profile-alias');
  await symlink(f.directory, alias, process.platform === 'win32' ? 'junction' : 'dir');
  const owner = await f.openVault();
  const marker = await readFile(f.marker);
  await assert.rejects(f.openVault(f.key, path.join(alias, 'credentials.enc')), /in use/);
  assert.deepEqual(await readFile(f.marker), marker);
  await owner.close();
  const reopened = await f.openVault(f.key, path.join(alias, 'credentials.enc'));
  assert.deepEqual(reopened.state, f.originalState);
});

test('shutdown keeps process ownership until the final credential write finishes', async t => {
  const f = await fixture(t);
  const vault = await f.openVault();
  const entered = Promise.withResolvers();
  const release = Promise.withResolvers();
  const persist = vault.writeSnapshot.bind(vault);
  vault.writeSnapshot = async bytes => {
    entered.resolve();
    await release.promise;
    await persist(bytes);
  };
  vault.state.connections['synthetic-item'].institution = 'Updated synthetic bank';
  const saving = vault.save();
  await entered.promise;
  const closing = vault.close();
  try {
    await assert.rejects(f.openVault(), /in use/);
  } finally {
    release.resolve();
  }
  await saving;
  await closing;
  const reopened = await f.openVault();
  assert.equal(reopened.state.connections['synthetic-item'].institution, 'Updated synthetic bank');
});

test('simultaneous recovery contenders produce exactly one owner', {
  skip: !supportsRecovery, timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const child = await f.startChild();
  await f.crash(child);
  const attempts = await Promise.allSettled([f.openVault(), f.openVault()]);
  assert.equal(attempts.filter(result => result.status === 'fulfilled').length, 1);
  assert.equal(attempts.filter(result => result.status === 'rejected').length, 1);
  const owner = attempts.find(result => result.status === 'fulfilled').value;
  assert.deepEqual(owner.state, f.originalState);
  await owner.close();
  assert.deepEqual((await f.openVault()).state, f.originalState);
});

test('an authenticated marker from a different vault path cannot be reclaimed', {
  skip: !supportsRecovery, timeout: 15000,
}, async t => {
  const f = await fixture(t);
  const child = await f.startChild();
  const marker = await readFile(f.marker);
  const encrypted = await readFile(f.file);
  await f.crash(child);
  const otherFile = path.join(f.directory, 'other-credentials.enc');
  await writeFile(otherFile, encrypted);
  await writeFile(otherFile + '.lock', marker);
  await assert.rejects(f.openVault(f.key, otherFile), /in use/);
  assert.deepEqual(await readFile(otherFile + '.lock'), marker);
  assert.deepEqual(await readFile(otherFile), encrypted);
  assert.deepEqual((await f.openVault()).state, f.originalState);
});
