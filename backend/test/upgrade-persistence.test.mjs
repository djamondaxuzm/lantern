import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdtemp, mkdir, copyFile, writeFile, readFile, access, rm} from 'node:fs/promises';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';
import {CredentialVault} from '../vault.mjs';

const backendSource = fileURLToPath(new URL('../', import.meta.url));
const backendFiles = ['managed-server.mjs', 'service.mjs', 'connection-identity.mjs', 'connection-diagnostics.mjs', 'plaid.mjs', 'vault.mjs', 'vault-lock.mjs'];
const pairingKey = Buffer.alloc(32, 17).toString('base64url');
const vaultKey = Buffer.alloc(32, 18);

async function copyPackage(root, name) {
  const directory = path.join(root, name, 'backend');
  await mkdir(directory, {recursive: true});
  for (const name of backendFiles) {
    await copyFile(path.join(backendSource, name), path.join(directory, name));
  }
  return directory;
}

function startPackage(packageDirectory, profileDirectory, networkGuard) {
  const child = spawn(process.execPath, [
    '--import', pathToFileURL(networkGuard).href,
    path.join(packageDirectory, 'managed-server.mjs'),
  ], {
    cwd: packageDirectory,
    env: {...process.env, NODE_OPTIONS: ''},
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
  });
  const exited = once(child, 'exit');
  let diagnostics = '';
  child.stderr.on('data', bytes => { diagnostics += bytes; });
  const lines = createInterface({input: child.stdout});
  const ready = Promise.race([
    once(lines, 'line').then(([line]) => JSON.parse(line)),
    exited.then(([code]) => { throw new Error('Fixture connector exited before ready: ' + code); }),
  ]);
  child.stdin.write(JSON.stringify({
    version: 1,
    directory: profileDirectory,
    clientId: 'synthetic-upgrade-client',
    secret: 'synthetic-upgrade-secret-never-real',
    environment: 'sandbox',
    pairingKey,
    vaultKey: vaultKey.toString('base64url'),
  }) + '\n');
  return {child, exited, ready, lines, diagnostics: () => diagnostics};
}

test('updating from another application folder retains linked Items and unfinished authorization', {timeout: 20000}, async () => {
  const root = await mkdtemp(path.join(tmpdir(), 'lantern-upgrade-fixture-'));
  const profile = path.join(root, 'stable-user-profile', 'data', 'bank-connector');
  const vaultPath = path.join(profile, 'bank-credentials.enc');
  const networkGuard = path.join(root, 'block-provider-network.mjs');
  // The child uses a real connector and encrypted vault, but is incapable of
  // contacting Plaid. Any attempted provider request also fails the exit check.
  await writeFile(networkGuard, [
    'globalThis.fetch = async () => {',
    '  process.exitCode = 78;',
    "  throw new Error('Provider requests are forbidden in this upgrade fixture.');",
    '};',
  ].join('\n'));
  let running;
  try {
    const packages = [
      await copyPackage(root, 'old-app-package'),
      await copyPackage(root, 'new-app-package'),
    ];
    const seeded = await new CredentialVault(vaultPath, vaultKey).load();
    let originalState;
    try {
      seeded.state.connections = {
        'item-synthetic-one': {
          accessToken: 'synthetic-access-token-one',
          institution: 'Synthetic credit union',
          createdAt: '2026-12-01T12:00:00.000Z',
        },
        'item-synthetic-two': {
          accessToken: 'synthetic-access-token-two',
          institution: 'Synthetic bank',
          createdAt: '2026-12-02T12:00:00.000Z',
        },
      };
      seeded.state.sessions = {
        'completed-session': {
          connectionId: 'item-synthetic-one',
          expiresAt: '2026-12-07T12:00:00.000Z',
        },
        'unfinished-session': {
          linkToken: 'synthetic-link-token-awaiting-authorization',
          expiresAt: '2026-12-07T12:00:00.000Z',
        },
        'exchange-pending-session': {
          publicToken: 'synthetic-public-token-awaiting-exchange',
          institution: 'Synthetic pending bank',
          expiresAt: '2026-12-07T12:00:00.000Z',
        },
      };
      await seeded.save();
      originalState = structuredClone(seeded.state);
    } finally {
      await seeded.close();
    }
    const originalEncrypted = await readFile(vaultPath);
    assert(!originalEncrypted.includes(Buffer.from('synthetic-access-token')));

    for (const packageDirectory of packages) {
      running = startPackage(packageDirectory, profile, networkGuard);
      const ready = await running.ready;
      assert.equal(ready.status, 'ready');
      assert.equal(ready.instanceId, originalState.userId);
      assert.equal(ready.environment, 'sandbox');
      const response = await fetch('http://127.0.0.1:' + ready.port + '/v1/status', {
        headers: {authorization: 'Bearer ' + pairingKey},
      });
      assert.equal(response.status, 200);
      const status = await response.json();
      assert.equal(status.connections, 2);
      assert.equal(status.instanceId, originalState.userId);
      running.child.stdin.end();
      assert.equal((await running.exited)[0], 0, 'No provider request is allowed while reopening an update');
      assert.equal(running.diagnostics(), '');
      running.lines.close();
      running = undefined;
      await assert.rejects(access(vaultPath + '.lock'));
      assert.deepEqual(await readFile(vaultPath), originalEncrypted,
        'An update must not rewrite or reset existing authorization');
      const reopened = await new CredentialVault(vaultPath, vaultKey).load();
      try {
        assert.deepEqual(reopened.state, originalState,
          'All Items, access tokens, identity, and pending/completed sessions must survive');
      } finally {
        await reopened.close();
      }
      await assert.rejects(access(path.join(packageDirectory, 'bank-credentials.enc')));
    }
  } finally {
    if (running) {
      running.child.stdin.end();
      running.child.kill();
      await running.exited.catch(() => {});
      running.lines.close();
    }
    assert.equal(path.dirname(root), path.resolve(tmpdir()));
    assert(path.basename(root).startsWith('lantern-upgrade-fixture-'));
    await rm(root, {recursive: true, force: true});
  }
});
