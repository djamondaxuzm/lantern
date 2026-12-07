# Local storage and recovery

Production databases use SQLCipher. Each database has a random 32-byte key
stored through `flutter_secure_storage`, separately from its SQLite file.
Windows uses the signed-in user's protected credential store; Android uses
Keystore-backed encrypted storage; iOS uses a non-synchronizing, device-bound
Keychain entry available while unlocked. There is no plaintext fallback.
Android's automatic cloud backup and device transfer are excluded because an
encrypted database copied without its device key cannot be opened.

On Windows, both the database and the DPAPI-encrypted secure-storage file keep
the original `%APPDATA%\dev.djamondaxuzm\Cashflow` support directory. Lantern's
display-name change does not move either file or change credential identifiers.
The active Windows secure-storage FFI backend uses that same pinned path-provider
directory; its old ProductName-derived compatibility fallback is disabled.
Windows vault operations hold a stable, shared file lock around the complete
read/write/readback operation, with a five-second contention limit. Waiting is
asynchronous. A local, licensed patch of `flutter_secure_storage_windows` 4.2.2
preserves ciphertext on failed reads/decryption/JSON parsing and writes DPAPI
ciphertext using a flushed staging file and atomic rename. It never interprets
an IO error as an empty store, deletes an unreadable vault, or retries a failed
write indefinitely. Encryption and credential identifiers are unchanged. See
`third_party/flutter_secure_storage_windows/LANTERN_PATCH.md` for provenance and
the limited patch scope. A leftover staging file from an abrupt termination is
never used automatically; the last committed live file remains authoritative.

The currently pinned native package is `sqlite3` 3.9.2 with SQLCipher 4.20.0
Community. Windows/Android/Linux builds link OpenSSL 4.1.0; Apple builds use
their platform cryptography provider. Both Windows debug and release probes
reported the expected SQLCipher/OpenSSL versions. This is not a FIPS-certified
build. License texts and upstream provenance are in `THIRD_PARTY_NOTICES.md`.

Sample, Plaid Sandbox and personal production ledgers use separate files and
separate vault keys. Temporary Dart key buffers are cleared after opening;
SQLCipher manages its native key for the connection lifetime. A failed vault
operation never triggers a key reset or plaintext fallback.

The app checks that the native library is SQLCipher before opening a database.
SQLite data pages and WAL content are encrypted. Credentials belong in the
secure vault, not in SQLite, preferences, URLs in logs, or error messages.
Memory, a compromised operating-system account, and screenshots are outside
what database encryption protects. This does not promise protection from
malware already running as the signed-in user.

## Bank-connection boundary

The app stores the connector address and pairing credential in the OS vault.
For the app-managed Windows connector, the user's own Plaid client ID and API
secret, random pairing key, and credential-vault encryption key are also kept
in that device's protected OS vault. They are passed to the bundled child
process over its private stdin pipe, never command arguments or plaintext
configuration files. The child performs Plaid requests and keeps bank access
tokens in its encrypted credential vault. No shared developer secret ships
with Lantern. Existing remote connectors continue to keep their API secrets
outside the app.
The pairing credential authorizes its holder to the backend's bank connections;
this is a private single-owner service, not a multi-user hosted service.
Remote connections require HTTPS; HTTP is allowed only for local loopback.
See `BANK_SETUP.md` for the backend's separate Windows DPAPI protection and
operational requirements. Local database encryption does not encrypt or secure
an independently deployed backend by itself.

## Connector updates, locks and duplicate review

An ordinary update reuses the same support profile and OS-vault keys. The managed
connector's encrypted credentials live under the profile's
`data/bank-connector` directory, outside the extracted application package.
Closing the old app before starting the new copy avoids competing writers.
Neither an update nor a failed lock/decryption check resets bank tokens,
unfinished authorization sessions, saved account choices or transaction cursors.
A bank or Plaid can independently require authorization again; retaining local
credentials cannot guarantee an external authorization will never expire.

The Node credential vault uses a separate lock from the Windows DPAPI-store
lock described above. On Windows its OS-owned guard is an exclusive named pipe;
on Linux it is an abstract Unix socket. The bundled Node 24 runtime provides the
supported IPC behavior. The guard name is derived from the canonical vault path,
with Windows path case normalized, and is held until queued saves and close
finish. The OS releases this guard when its owning process exits.

The accompanying v2 `.lock` marker contains a strict protocol/version, guard
kind, path-derived identity hash, random nonce and HMAC-SHA256 authentication
using the existing vault key. It contains no API secret, access token or raw
vault path. Publication uses a flushed staging file and no-replacement hard
link. Recovery first acquires the OS guard, then verifies the authenticated
marker and its exact file identity/bytes before removing it. A live writer,
wrong key, changed marker, malformed record, legacy empty lock or unsupported
publication operation causes failure without resetting the credential vault.
Cleanup never blindly removes whichever file now occupies the marker path.
A process crash may leave a staging file; it is not treated as credential data.

Automatic crash-lock recovery is implemented only for Windows and Linux.
Other platforms retain exclusive-file locking and fail closed on an existing
lock; a pathname socket is not treated as an equivalent crash-safe guard.
Do not delete a lock as a routine update or recovery instruction. These locks
coordinate cooperating app versions, not malware already operating as the
same OS user.

Account identity metadata used for duplicate review is bounded and encrypted
alongside the connector's Items: institution/account IDs, persistent IDs where
supplied, names, account masks, types and subtypes. It is not a second balance or
transaction store. The review API requires the existing pairing credential and
returns account details and safe status messages, never access tokens. Stable
account identifiers may reuse one known Item before exchange; heuristic overlaps
or multiple authoritative matches require review instead of an arbitrary choice.

Schema v7 adds local category spending goals; v8 adds explicit duplicate
exclusions and updates the reserved reporting view. Both migrations validate
their own reserved objects and run atomically, preserving existing ledger rows
and keys. Goal amounts remain integer cents and do not change financial facts.
Exclusion is a reporting/sync choice, not deletion: original accounts, history,
classifications, cursors and encrypted bank authorization remain available.
A confirmed restore can make that history count again. Exclusion never invokes
Plaid token revocation, and it does not merge or transfer unique transactions
between Items. An explicit already-authorized replacement is fetched and
validated before one local transaction imports the new selection and excludes
the old connection; failures preserve the old included data. A balance-only
fallback cannot stand in for the first transaction import of checking, savings
or card accounts during replacement. Loan-only replacement remains balance-only.
These local records are included in encrypted database backups;
the live connector credentials are still excluded.

## Upgrading an earlier plaintext database

Close older copies of the app before upgrading. A compatible old database is
validated before changes, copied using `sqlcipher_export`, and checked for
integrity, foreign keys and schema identity. App identity/version, tables,
indexes, triggers and views are preserved. The repository then performs its
normal schema upgrade. An incompatible database is rejected without resetting it.
Encryption export and application-schema migration are separate operations;
changes to either require their own compatibility checks against older fixtures.

A verified encrypted `.encrypted-recovery` snapshot is kept beside the database.
During conversion, `.encrypting`, `.pre-encryption`, and
`.encryption-state.json` allow an interrupted verified swap to resume. The marker
contains only hashes, never a key. Unknown or inconsistent recovery files cause
an error instead of being overwritten. `.encryption.lock` and `.key.lock` files
coordinate concurrent processes and contain no secret.

After successful verification, the temporary plaintext original is deleted.
Normal file deletion does not securely erase old disk blocks, system backups or
copies made before encryption. Existing external plaintext backups remain the
owner's responsibility.

## If the database cannot open

1. Close other app copies, unlock the device, and retry.
2. Keep the database and **all** accompanying recovery/WAL files. Do not delete
   the secure-storage entries, clear app data, or reinstall as a recovery step.
3. A missing/corrupt key is never replaced automatically. Restore access to the
   original device's secure store. The app does not silently create an empty
   replacement database.

The encrypted recovery snapshot is a migration rollback aid, **not a portable
backup**: it requires the same key in the original device/account's secure
store. Losing that key can make both copies unrecoverable. Copying the ordinary
SQLite file to another computer is not sufficient to move the data. A portable
backup must be created separately while the original database can still open.

## Portable encrypted backups

The portable-backup format is a full SQLCipher database snapshot protected by a
separate user passphrase. Format 1 pins SQLCipher compatibility 4, 4096-byte
pages, PBKDF2-HMAC-SHA512 with 256,000 iterations, and per-page HMAC-SHA512.
It uses the native SQLCipher exporter and cipher, not application-written
cryptography. Passphrases require at least 12 characters and at most 1024 UTF-8
bytes. A fixed format prefix prevents raw-key-shaped passwords from bypassing
the password derivation function. Manual-export passphrases are not saved.
Opting into automatic backups stores that workspace's separate backup passphrase
in the OS-protected vault only, never in preferences, the ledger or the backup.
Keep the passphrase separately for recovery on another device.

Exports include ledger entries, account values, import receipts, schedules,
spending goals, duplicate exclusions, indexes, views, and triggers in one
transactionally consistent snapshot. The
encrypted manifest records format/schema versions, UTC creation time, workspace
type and account/entry counts. Device keys and backend pairing credentials are
outside the database and are never exported. Sample, Sandbox and personal
backups retain their workspace identity. The user interface caps picked/saved
documents at 64 MiB; the underlying verifier independently rejects files above
512 MiB. Files with active journal/WAL content or incompatible schemas are
rejected rather than guessed at.

Restore checks the password, page authentication, SQLite integrity, foreign
keys, schema compatibility and manifest counts. It writes a separate database
encrypted under a new device key, reopens it through the production encryption
path, and publishes it only after verification. Existing destination files are
never replaced. The original workspace and backup remain available. Restored
bank history and reported balances are preserved, but bank connections are
disabled and their sync cursors/status are cleared. Live bank connection controls
remain in the main workspace; restored copies cannot currently resume syncing.
Custom bank-update triggers are retained without
being fired by this restore-only state change.

A backup is a point-in-time copy, not automatic cloud synchronization. Keep a
copy outside the source device and keep its passphrase separately. Encryption
does not prevent loss of the only copy, disclosure of an unlocked app, or
recovery of passphrases by malware on the device. Dart strings cannot be reliably
zeroed; the app never logs the passphrase and runs expensive
snapshot work in the database/background isolate.

Automatic backups are explicitly enabled per physical workspace. Their folder,
cadence, retained-file list and passphrase use a workspace-bound OS-vault record.
Only a newly exported and independently verified snapshot advances successful
backup status. Rotation touches only registered files whose names and hashes
match; old files are checked again after no-replacement quarantine and before
deletion. Failures preserve older files and surface a warning without failing a
successful financial save. Changing folder or passphrase starts a new collection
and retains the old collection. Disabling backups leaves existing backup files.
Restored workspaces do not inherit the source's backup policy or credentials.
The app checks on open and after successful changes while running; it installs
no background service. Desktop local folders are supported, not persistent
Android/iOS document-provider URI permissions.

OFX/QFX imports use a bounded local banking/card parser rather than an XML engine
with entity or network resolution. DTDs, external entities, unsupported encodings,
non-USD data, foreign-currency/correction records and malformed monetary values
are rejected. Imported facts remain immutable; reviewed classifications and
categories are separate. Stable bank/account/FITID receipts survive deletions
and import undo. Review previews and selected-row commits remain atomic.

A missing individual database key can be recovered through a portable backup
and a newly generated key. If the entire operating-system vault is unavailable
or corrupt, Lantern cannot safely store that replacement key. Restore on a
working device/account or repair the original protected store; the app will not
delete damaged vault data to force a reset.

Desktop exports choose a folder and generate a fresh dated filename. They never
open an existing destination for writing. A complete staged file is flushed
before native no-replacement publication; collisions and partial source failures
preserve existing files. App database, vault and preferences filenames are not
accepted as export names. Document-picker exports are capped at 64 MiB. Mobile
exports use the system document provider outside the app's private data directory
and propagate provider write failures.

Each restored copy has a separate `recovered-<random ID>.sqlite` file and a new
device-vault key. A small metadata file under `recovered-workspaces` records its
ID, source workspace type and local restore time so it remains selectable after
returning to the main workspace. These files contain no balances or credentials.
The list is read only when requested; unrelated damaged list metadata cannot
prevent the currently selected database from opening. Changing workspaces writes
preferences through a flushed temporary file and rename. Neither switching nor
restoring deletes the original financial database.

The SQLCipher/migration regression suite uses synthetic temporary databases via
the official Dart/Flutter MCP. A separate Windows native probe uses a uniquely
named synthetic vault entry in its own temporary DPAPI storage directory and a
temporary database, then deletes only its own fixtures.
It never starts normal app initialization or opens personal databases.

For a release-mode native check, `scripts/Build-Windows-Probe.ps1` builds the
separate `tool/security_native_probe.dart` entry point into an explicitly marked
synthetic artifact. Set `CASHFLOW_PORTABLE_DIR` to that folder and run
`node tool/dart_mcp_client.mjs --packaging`. The check refuses unmarked normal
app artifacts, checks bundled C++ runtime paths and encrypted vault/database
round trips, and stops only the process it launched. Build the normal main
entry point again before producing a consumer release; never distribute the
synthetic probe folder.

### Bank removal and review metadata

A targeted disconnect retains a bounded receipt in the existing encrypted
connector vault so a lost HTTP response or app restart can safely finish local
setup cleanup. At most 32 recent receipts and 256 KiB of receipt metadata are
kept, with at most 512 session identifiers per receipt. They contain only
connection/session identifiers and a removal timestamp, not access tokens,
balances, account numbers or transactions. Existing vaults need no reset or
version migration. A removed bank's saved financial history stays in the
encrypted database until an explicit, supported data action changes it.

Possible duplicate names never cause an automatic merge or exclusion. A
separate-account confirmation is held only in memory and bound to the reviewed
preview, selected accounts and matching saved identities; stale or fabricated
acknowledgments are rejected before import.
