import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdtemp, readFile, access, rm} from 'node:fs/promises';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const script = fileURLToPath(new URL('../managed-server.mjs', import.meta.url));
const pairingKey = Buffer.alloc(32, 7).toString('base64url');
const config = directory => ({
  version: 1, directory, clientId: 'synthetic-client-id',
  secret: 'synthetic-secret-never-real', environment: 'sandbox',
  pairingKey, vaultKey: Buffer.alloc(32, 8).toString('base64url'),
});

async function start(configuration) {
  const child = spawn(process.execPath, [script], {
    stdio: ['pipe', 'pipe', 'pipe'], env: {...process.env, NODE_OPTIONS: ''},
  });
  const exited = once(child, 'exit');
  let diagnostics = '';
  child.stderr.on('data', chunk => diagnostics += chunk);
  const lines = createInterface({input: child.stdout});
  const message = once(lines, 'line');
  child.stdin.write(JSON.stringify(configuration) + '\n');
  return {child, exited, lines, message, diagnostics: () => diagnostics};
}

test('managed connector binds locally, authenticates, and releases vault on parent exit', {timeout: 15000}, async () => {
  const directory = await mkdtemp(path.join(tmpdir(), 'lantern-managed-test-'));
  let running;
  try {
    running = await start(config(directory));
    const [line] = await running.message;
    const ready = JSON.parse(line);
    assert.equal(ready.status, 'ready');
    assert.equal(ready.environment, 'sandbox');
    assert(!line.includes(pairingKey));
    const base = 'http://127.0.0.1:' + ready.port;
    assert.equal((await fetch(base + '/v1/status')).status, 401);
    const response = await fetch(base + '/v1/status', {headers: {authorization: 'Bearer ' + pairingKey}});
    const status = await response.json();
    assert.equal(status.instanceId, ready.instanceId);
    const encrypted = await readFile(path.join(directory, 'bank-credentials.enc'));
    assert(!encrypted.includes(Buffer.from('synthetic')));
    assert.equal(running.diagnostics(), '');
    running.child.stdin.end();
    const [code] = await running.exited;
    assert.equal(code, 0);
    await assert.rejects(access(path.join(directory, 'bank-credentials.enc.lock')));
    const reopened = await start(config(directory));
    running = reopened;
    const [next] = await reopened.message;
    assert.equal(JSON.parse(next).instanceId, ready.instanceId);
    reopened.child.stdin.end();
    assert.equal((await reopened.exited)[0], 0);
  } finally {
    running?.child.kill();
    running?.lines.close();
    await rm(directory, {recursive: true, force: true});
  }
});

test('invalid managed startup fails without logging supplied secrets', {timeout: 15000}, async () => {
  const running = await start({...config('/tmp/unused'), secret: 'invalid'});
  try {
    const [line] = await running.message;
    assert.deepEqual(JSON.parse(line), {version: 1, status: 'error', code: 'LOCAL_CONNECTOR_START_FAILED'});
    assert.equal((await running.exited)[0], 1);
    assert.equal(running.diagnostics(), '');
    assert(!line.includes('invalid'));
  } finally {
    running.child.kill();
    running.lines.close();
  }
});
