import {createHash, createHmac, randomBytes, timingSafeEqual} from 'node:crypto';
import {createServer} from 'node:net';
import {open, realpath, lstat, link, unlink} from 'node:fs/promises';
import path from 'node:path';

const protocol = 'lantern-bank-vault-lock';
const maximumMarkerBytes = 1024;
const markerFields = ['protocol', 'version', 'guard', 'identity', 'nonce', 'authentication'];
const busyMessage = 'Credential vault is in use or its lock cannot be safely recovered. Close the other connector and keep existing credential files.';

export class VaultLockError extends Error {
  constructor(message = busyMessage) { super(message); this.code = 'VAULT_LOCKED'; }
}

function authenticate(marker, key) {
  const body = JSON.stringify({
    protocol: marker.protocol, version: marker.version, guard: marker.guard,
    identity: marker.identity, nonce: marker.nonce,
  });
  return createHmac('sha256', key).update(protocol + ':v2\0').update(body).digest('hex');
}

function decodeMarker(bytes, {kind, identity}, key) {
  try {
    const value = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(bytes));
    if (!value || typeof value !== 'object' || Array.isArray(value) ||
        Object.keys(value).length !== markerFields.length ||
        !Object.keys(value).every(field => markerFields.includes(field)) ||
        value.protocol !== protocol || value.version !== 2 ||
        value.guard !== kind || value.identity !== identity ||
        typeof value.nonce !== 'string' || !/^[a-f0-9]{32}$/.test(value.nonce) ||
        typeof value.authentication !== 'string' || !/^[a-f0-9]{64}$/.test(value.authentication) ||
        !timingSafeEqual(Buffer.from(value.authentication, 'hex'), Buffer.from(authenticate(value, key), 'hex'))) {
      throw new Error();
    }
    return value;
  } catch {
    // Empty legacy locks and unrecognized/tampered markers are never reclaimed.
    throw new VaultLockError();
  }
}

function sameFile(first, second) {
  return first.dev === second.dev && first.ino === second.ino;
}

async function readMarker(file) {
  const initial = await lstat(file, {bigint: true});
  if (!initial.isFile() || initial.isSymbolicLink() || initial.size < 0n ||
      initial.size > BigInt(maximumMarkerBytes)) throw new VaultLockError();
  const handle = await open(file, 'r');
  try {
    const opened = await handle.stat({bigint: true});
    if (!opened.isFile() || !sameFile(initial, opened)) throw new VaultLockError();
    const buffer = Buffer.alloc(maximumMarkerBytes + 1);
    const {bytesRead} = await handle.read(buffer, 0, buffer.length, 0);
    const after = await handle.stat({bigint: true});
    const current = await lstat(file, {bigint: true});
    if (bytesRead > maximumMarkerBytes || BigInt(bytesRead) !== after.size ||
        !sameFile(opened, current) || !current.isFile() ||
        current.size !== after.size || current.mtimeNs !== after.mtimeNs ||
        current.ctimeNs !== after.ctimeNs ||
        opened.size !== after.size || opened.mtimeNs !== after.mtimeNs ||
        opened.ctimeNs !== after.ctimeNs) throw new VaultLockError();
    return {bytes: buffer.subarray(0, bytesRead), stat: after};
  } finally {
    await handle.close();
  }
}

async function removeOwnedMarker(file, expected) {
  const actual = await readMarker(file);
  if (!sameFile(actual.stat, expected.stat) || !actual.bytes.equals(expected.bytes)) {
    throw new VaultLockError('Bank lock ownership changed. The existing lock and credentials were preserved.');
  }
  await unlink(file);
}

async function publishMarker(file, bytes, nonce) {
  // Atomic no-replace publication prevents a crash from leaving an ambiguous
  // empty v2 marker. Old versions also use exclusive creation of the same name.
  const temporary = file + '.' + nonce + '.pending';
  let created = false;
  let publishedStat;
  try {
    const handle = await open(temporary, 'wx', 0o600);
    created = true;
    try {
      await handle.writeFile(bytes);
      await handle.sync();
      publishedStat = await handle.stat({bigint: true});
    } finally {
      await handle.close();
    }
    await link(temporary, file);
    return {bytes: Buffer.from(bytes), stat: publishedStat};
  } finally {
    if (created) await unlink(temporary).catch(() => {});
  }
}

async function acquireProcessGuard(name) {
  const server = createServer(socket => {
    socket.on('error', () => {});
    socket.destroy();
  });
  let held = false;
  let closing;
  // Windows/libuv uses FILE_FLAG_FIRST_PIPE_INSTANCE for the initial bind.
  // Linux abstract sockets likewise reject a second bind. Both release on crash.
  server.on('error', () => { held = false; });
  server.on('close', () => { held = false; });
  try {
    await new Promise((resolve, reject) => {
      const failed = error => { server.off('listening', ready); reject(error); };
      const ready = () => { server.off('error', failed); resolve(); };
      server.once('error', failed);
      server.once('listening', ready);
      server.listen(name);
    });
    held = true;
  } catch {
    if (server.listening) await new Promise(resolve => server.close(resolve));
    throw new VaultLockError();
  }
  return {
    assertHeld() {
      if (!held || !server.listening) throw new VaultLockError();
    },
    close() {
      if (closing) return closing;
      held = false;
      closing = new Promise((resolve, reject) => {
        server.close(error => error ? reject(new VaultLockError()) : resolve());
      });
      return closing;
    },
  };
}

async function acquireLegacyLock(file) {
  // Other platforms retain the existing fail-closed lock behavior. In
  // particular, a pathname Unix socket is not a crash-released OS guard.
  const marker = file + '.lock';
  let handle;
  try { handle = await open(marker, 'wx', 0o600); }
  catch { throw new VaultLockError(); }
  const expected = {bytes: Buffer.alloc(0), stat: await handle.stat({bigint: true})};
  let closing;
  return {
    file,
    assertHeld() { if (closing) throw new VaultLockError(); },
    close() {
      return closing ??= (async () => {
        try { await removeOwnedMarker(marker, expected); }
        finally { await handle.close(); }
      })();
    },
  };
}

/**
 * The OS guard protects v2 writers even if a process crashes. The authenticated
 * .lock marker protects against older writers that do not know about that guard.
 * Legacy markers are deliberately never inferred to be stale from age or PID.
 */
export async function acquireVaultLock(file, key) {
  const absolute = path.resolve(file);
  const canonical = path.join(await realpath(path.dirname(absolute)), path.basename(absolute));
  if (!['win32', 'linux'].includes(process.platform)) return acquireLegacyLock(canonical);

  const kind = process.platform === 'win32' ? 'windows-pipe' : 'linux-abstract';
  const canonicalIdentity = process.platform === 'win32' ? canonical.toLowerCase() : canonical;
  const identity = createHash('sha256').update(protocol + ':v2\0').update(canonicalIdentity).digest('hex');
  const name = process.platform === 'win32'
    ? '\\\\.\\pipe\\LanternBankVault-v2-' + identity
    : '\0lantern-bank-vault-v2-' + identity;
  const guard = await acquireProcessGuard(name);
  const markerPath = canonical + '.lock';
  let owned;
  try {
    let stale;
    try { stale = await readMarker(markerPath); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    if (stale) {
      decodeMarker(stale.bytes, {kind, identity}, key);
      guard.assertHeld();
      // Only an authenticated v2 owner holds this exact OS guard. Acquiring it
      // proves that owner is gone. An old-version writer cannot claim .lock
      // until removal; if it wins that later race, our no-replace publish fails.
      await removeOwnedMarker(markerPath, stale);
    }
    const marker = {protocol, version: 2, guard: kind, identity, nonce: randomBytes(16).toString('hex')};
    marker.authentication = authenticate(marker, key);
    guard.assertHeld();
    owned = await publishMarker(markerPath, Buffer.from(JSON.stringify(marker)), marker.nonce);
    // Compare against the inode and bytes we created, never against whichever
    // file happens to occupy the path after publication.
    const current = await readMarker(markerPath);
    if (!sameFile(current.stat, owned.stat) || !current.bytes.equals(owned.bytes)) throw new VaultLockError();
    const decoded = decodeMarker(current.bytes, {kind, identity}, key);
    if (decoded.nonce !== marker.nonce) throw new VaultLockError();
    guard.assertHeld();
    let closing;
    return {
      file: canonical,
      assertHeld() {
        if (closing) throw new VaultLockError();
        guard.assertHeld();
      },
      close() {
        return closing ??= (async () => {
          try { await removeOwnedMarker(markerPath, owned); }
          finally { await guard.close(); }
        })();
      },
    };
  } catch (error) {
    try {
      if (owned) await removeOwnedMarker(markerPath, owned);
    } finally {
      await guard.close();
    }
    throw error instanceof VaultLockError ? error : new VaultLockError();
  }
}
