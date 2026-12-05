import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

class EncryptedDatabaseException implements Exception {
  const EncryptedDatabaseException(this.message);
  final String message;

  @override
  String toString() => message;
}

const _unlockFailure = EncryptedDatabaseException(
  'The encrypted database could not be unlocked or verified. '
  'Keep its files and the original device secure store; nothing has been reset.',
);
const _recoveryFailure = EncryptedDatabaseException(
  'Database encryption was interrupted or another copy of Lantern is using '
  'the database. Close other copies and try again. If this persists, keep all '
  'database and encryption recovery files for recovery; nothing has been reset.',
);

const _sqliteHeader = 'SQLite format 3\u0000';

bool hasPlaintextSqliteHeader(String path) {
  final input = File(path).openSync();
  try {
    return latin1.decode(input.readSync(16)) == _sqliteHeader;
  } finally {
    input.closeSync();
  }
}

/// These files must stay with the database until a pending migration finishes.
List<String> encryptionRecoveryPaths(String path) => [
  '$path.encrypting',
  '$path.pre-encryption',
  '$path.encrypted-recovery',
  '$path.encryption-state.json',
];

/// Called inside the repository worker isolate. The key is supplied by the OS
/// vault on the main isolate; no key is ever stored alongside the database.
Database openEncryptedDatabase(
  String path,
  Uint8List key, {
  required void Function(Database) validateLegacy,
}) {
  if (key.length != 32 || path == ':memory:') throw _unlockFailure;
  _assertCipherAvailable();
  final file = File(path);
  file.parent.createSync(recursive: true);
  final lock = File('$path.encryption.lock').openSync(mode: FileMode.append);
  var locked = false;
  try {
    lock.lockSync(FileLock.exclusive, 0, 1);
    locked = true;
    _recover(path, key, validateLegacy);
    if (file.existsSync() &&
        file.lengthSync() > 0 &&
        hasPlaintextSqliteHeader(path)) {
      _migrate(path, key, validateLegacy);
    }
    return _openKeyed(path, key);
  } on EncryptedDatabaseException {
    rethrow;
  } on FileSystemException {
    throw _recoveryFailure;
  } finally {
    if (locked) lock.unlockSync(0, 1);
    lock.closeSync();
  }
}

void _assertCipherAvailable() {
  final probe = sqlite3.openInMemory();
  try {
    if (probe.select('PRAGMA cipher_version').isEmpty) {
      throw const EncryptedDatabaseException(
        'This build does not include database encryption. No database was '
        'opened. Install a complete Lantern build before connecting accounts.',
      );
    }
  } finally {
    probe.close();
  }
}

String _hex(Uint8List key) =>
    key.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Database _openKeyed(String path, Uint8List key, {bool readOnly = false}) {
  Database? database;
  try {
    database = sqlite3.open(
      path,
      mode: readOnly ? OpenMode.readOnly : OpenMode.readWriteCreate,
    );
    database.execute('PRAGMA cipher_log_level = NONE');
    database.execute('PRAGMA key = "x\'${_hex(key)}\'"');
    database.execute('PRAGMA cipher_memory_security = ON');
    database.execute('PRAGMA temp_store = MEMORY');
    database.select('SELECT count(*) FROM sqlite_master');
    return database;
  } catch (_) {
    database?.close();
    // In particular, never forward a SqliteException containing PRAGMA key.
    throw _unlockFailure;
  }
}

void _verifyEncrypted(
  String path,
  Uint8List key,
  void Function(Database) validate,
) {
  if (hasPlaintextSqliteHeader(path)) throw _unlockFailure;
  final check = _openKeyed(path, key, readOnly: true);
  try {
    validate(check);
    if (check.select('PRAGMA integrity_check').single.values.single != 'ok' ||
        check.select('PRAGMA cipher_integrity_check').isNotEmpty ||
        check.select('PRAGMA foreign_key_check').isNotEmpty) {
      throw _unlockFailure;
    }
  } finally {
    check.close();
  }
}

String _fingerprint(String path) {
  final result = _DigestSink();
  final sink = sha256.startChunkedConversion(result);
  final input = File(path).openSync();
  try {
    while (true) {
      final bytes = input.readSync(65536);
      if (bytes.isEmpty) break;
      sink.add(bytes);
    }
  } finally {
    input.closeSync();
    sink.close();
  }
  return result.value!;
}

class _DigestSink implements Sink<Digest> {
  String? value;
  @override
  void add(Digest data) => value = data.toString();
  @override
  void close() {}
}

void _migrate(String path, Uint8List key, void Function(Database) validate) {
  // Reject a foreign/newer/malformed schema before modifying journal settings.
  final preview = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    validate(preview);
  } finally {
    preview.close();
  }

  final stage = File('$path.encrypting');
  final backup = File('$path.encrypted-recovery');
  final marker = File('$path.encryption-state.json');
  Database? source;
  var createdStage = false;
  var createdBackup = false;
  try {
    // SQLite propagates this connection's CREATE flag to ATTACH. The source
    // already exists and was validated above; export must create its target.
    source = sqlite3.open(path, mode: OpenMode.readWriteCreate);
    source.execute('PRAGMA busy_timeout = 1000');
    source.execute('PRAGMA temp_store = MEMORY');
    // An active older app must close first. DELETE mode also drains plaintext
    // WAL pages before the file swap; no plaintext WAL is carried forward.
    if (source.select('PRAGMA journal_mode = DELETE').single.values.single !=
        'delete') {
      throw _recoveryFailure;
    }
    source.execute('PRAGMA locking_mode = EXCLUSIVE');
    source.execute('ATTACH DATABASE ? AS encrypted KEY ?', [
      stage.path,
      "x'${_hex(key)}'",
    ]);
    createdStage = true;
    source.execute('BEGIN EXCLUSIVE');
    validate(source);
    final version = source.userVersion;
    final applicationId = source
        .select('PRAGMA application_id')
        .single
        .values
        .single;
    source.select("SELECT sqlcipher_export('encrypted')");
    source.execute('PRAGMA encrypted.user_version = $version');
    source.execute('PRAGMA encrypted.application_id = $applicationId');
    source.execute('COMMIT');
    source.execute('DETACH DATABASE encrypted');
    final originalHash = _fingerprint(path);
    source.close();
    source = null;

    _verifyEncrypted(stage.path, key, validate);
    stage.copySync(backup.path);
    createdBackup = true;
    _verifyEncrypted(backup.path, key, validate);
    final encryptedHash = _fingerprint(stage.path);
    if (_fingerprint(backup.path) != encryptedHash ||
        _fingerprint(path) != originalHash) {
      throw _recoveryFailure;
    }
    // The durable marker contains hashes only, never the encryption key. A
    // restart can distinguish a verified export from an incomplete staging DB.
    marker.writeAsStringSync(
      jsonEncode({
        'format': 1,
        'originalSha256': originalHash,
        'encryptedSha256': encryptedHash,
      }),
      flush: true,
    );
    _recover(path, key, validate);
  } on EncryptedDatabaseException {
    rethrow;
  } catch (_, stack) {
    // SQLCipher attach exceptions can contain the raw key. Never expose them.
    Error.throwWithStackTrace(_recoveryFailure, stack);
  } finally {
    source?.close();
    // Before publication, the original remains authoritative. Failed exports
    // created by this attempt are disposable; unknown existing files are not.
    if (!marker.existsSync() &&
        File(path).existsSync() &&
        hasPlaintextSqliteHeader(path)) {
      if (createdStage && stage.existsSync()) stage.deleteSync();
      if (createdBackup && backup.existsSync()) backup.deleteSync();
    }
  }
}

void _recover(String path, Uint8List key, void Function(Database) validate) {
  final primary = File(path);
  final stage = File('$path.encrypting');
  final old = File('$path.pre-encryption');
  final backup = File('$path.encrypted-recovery');
  final marker = File('$path.encryption-state.json');
  if (!marker.existsSync()) {
    if (stage.existsSync() || old.existsSync()) throw _recoveryFailure;
    // A completed migration keeps one encrypted snapshot. A plaintext primary
    // next to that snapshot is ambiguous (e.g. manual restore): do not overwrite.
    if (backup.existsSync() &&
        (!primary.existsSync() ||
            primary.lengthSync() == 0 ||
            hasPlaintextSqliteHeader(path))) {
      throw _recoveryFailure;
    }
    return;
  }
  try {
    final state = jsonDecode(marker.readAsStringSync());
    if (state is! Map || state['format'] != 1) throw _recoveryFailure;
    final originalHash = state['originalSha256'];
    final encryptedHash = state['encryptedSha256'];
    if (originalHash is! String ||
        encryptedHash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(originalHash) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(encryptedHash)) {
      throw _recoveryFailure;
    }
    if (!backup.existsSync() || _fingerprint(backup.path) != encryptedHash) {
      throw _recoveryFailure;
    }
    _verifyEncrypted(backup.path, key, validate);

    if (primary.existsSync() && hasPlaintextSqliteHeader(path)) {
      if (old.existsSync() ||
          _fingerprint(path) != originalHash ||
          !stage.existsSync() ||
          _fingerprint(stage.path) != encryptedHash) {
        throw _recoveryFailure;
      }
      _verifyEncrypted(stage.path, key, validate);
      // Windows refuses this if another process still has the SQLite DB open.
      primary.renameSync(old.path);
    }
    if (!primary.existsSync()) {
      if (!old.existsSync() || _fingerprint(old.path) != originalHash) {
        throw _recoveryFailure;
      }
      if (!stage.existsSync() || _fingerprint(stage.path) != encryptedHash) {
        // Restore access to the original after an interrupted/invalid swap.
        // Keep the marker and encrypted backup for diagnosis; never reset data.
        old.renameSync(path);
        throw _recoveryFailure;
      }
      stage.renameSync(path);
    }
    if (_fingerprint(path) != encryptedHash) throw _recoveryFailure;
    _verifyEncrypted(path, key, validate);
    if (old.existsSync()) {
      if (_fingerprint(old.path) != originalHash) throw _recoveryFailure;
      old.deleteSync();
    }
    if (stage.existsSync()) {
      if (_fingerprint(stage.path) != encryptedHash) throw _recoveryFailure;
      stage.deleteSync();
    }
    marker.deleteSync();
  } on EncryptedDatabaseException {
    rethrow;
  } catch (_) {
    throw _recoveryFailure;
  }
}
