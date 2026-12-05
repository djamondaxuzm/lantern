import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'encrypted_database.dart';
import 'secure_vault.dart';

class DatabaseKeyException implements Exception {
  const DatabaseKeyException();

  @override
  String toString() =>
      'The encryption key for this database is missing or invalid. '
      'Keep the database and its recovery files. Restore the original device '
      'secure store before opening it; no replacement database has been created.';
}

class DatabaseKeyManager {
  DatabaseKeyManager(this.vault);

  final SecureVault vault;
  // Serializes first-use generation across manager instances in this isolate.
  static Future<void> _pending = Future<void>.value();

  Future<Uint8List> keyForDatabase(String path, {required String databaseId}) {
    if (!RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(databaseId)) {
      throw ArgumentError('Invalid database identifier.');
    }
    final result = _pending.then((_) => _resolve(path, databaseId));
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Uint8List> _resolve(String path, String databaseId) async {
    // Two app processes must not mint different first-use keys for one file.
    // The lock contains no secret and remains on disk for stable lock identity.
    final lockFile = File('$path.key.lock');
    await lockFile.parent.create(recursive: true);
    final lock = await lockFile.open(mode: FileMode.append);
    var locked = false;
    try {
      await lock.lock(FileLock.exclusive, 0, 1);
      locked = true;
      return await _resolveLocked(path, databaseId);
    } on FileSystemException {
      throw const SecureStorageException();
    } finally {
      if (locked) await lock.unlock(0, 1);
      await lock.close();
    }
  }

  Future<Uint8List> _resolveLocked(String path, String databaseId) async {
    final name = 'cashflow.database.v1.$databaseId';
    final existing = await vault.read(name);
    if (existing != null) {
      try {
        final decoded = base64Decode(existing);
        if (decoded.length == 32) return decoded;
        decoded.fillRange(0, decoded.length, 0);
      } on FormatException {
        // Never replace a malformed stored key with a newly generated key.
      }
      throw const DatabaseKeyException();
    }

    final file = File(path);
    final nonempty = await file.exists() && await file.length() != 0;
    if ((nonempty && !hasPlaintextSqliteHeader(path)) ||
        encryptionRecoveryPaths(path).any((p) => File(p).existsSync())) {
      throw const DatabaseKeyException();
    }
    final random = Random.secure();
    final key = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final encoded = base64Encode(key);
    try {
      await vault.write(name, encoded);
      if (await vault.read(name) != encoded) {
        throw const SecureStorageException();
      }
      return key;
    } catch (_) {
      key.fillRange(0, key.length, 0);
      rethrow;
    }
  }
}
