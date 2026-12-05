import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/security/encrypted_database.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const appId = 1128680535;
const privateSentinel = 'SYNTHETIC PRIVATE BANK DATA';
final key = Uint8List.fromList(List.generate(32, (i) => i + 1));

void validate(Database db) {
  if (db.userVersion != 1 ||
      db.select('PRAGMA application_id').single.values.single != appId ||
      db.select("SELECT name FROM sqlite_master WHERE name='ledger'").isEmpty) {
    throw StateError('Incompatible fixture database.');
  }
}

void fixture(String path, {bool wal = false}) {
  final db = sqlite3.open(path);
  if (wal) db.execute('PRAGMA journal_mode = WAL');
  db.execute('''
    CREATE TABLE ledger(id INTEGER PRIMARY KEY, amount_minor INTEGER NOT NULL,
      payee TEXT NOT NULL);
    CREATE INDEX ledger_amount ON ledger(amount_minor);
    CREATE TABLE audit(id INTEGER PRIMARY KEY, entry_id INTEGER NOT NULL
      REFERENCES ledger(id));
    CREATE TRIGGER ledger_audit AFTER INSERT ON ledger BEGIN
      INSERT INTO audit(entry_id) VALUES(new.id);
    END;
    CREATE VIEW total AS SELECT SUM(amount_minor) AS amount FROM ledger;
    PRAGMA user_version = 1;
    PRAGMA application_id = $appId;
  ''');
  db.execute('INSERT INTO ledger(amount_minor,payee) VALUES(?,?)', [
    123456,
    privateSentinel,
  ]);
  db.execute('INSERT INTO ledger(amount_minor,payee) VALUES(?,?)', [
    -9876,
    'Synthetic expense',
  ]);
  db.close();
}

void assertEncrypted(String path) {
  expect(hasPlaintextSqliteHeader(path), isFalse);
  expect(
    latin1.decode(File(path).readAsBytesSync()),
    isNot(contains(privateSentinel)),
  );
  final plain = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    expect(
      () => plain.select('SELECT * FROM ledger'),
      throwsA(isA<SqliteException>()),
    );
  } finally {
    plain.close();
  }
}

void main() {
  late Directory temp;
  late String path;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('cashflow_cipher_test_');
    path = '${temp.path}${Platform.pathSeparator}fixture.db';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('SQLCipher export supports a bound key on a plaintext connection', () {
    fixture(path);
    final db = sqlite3.open(path);
    try {
      db.execute('ATTACH DATABASE ? AS encrypted KEY ?', [
        '$path.diagnostic',
        'synthetic-only-password',
      ]);
      db.select("SELECT sqlcipher_export('encrypted')");
      db.execute('DETACH DATABASE encrypted');
    } on SqliteException catch (error) {
      fail(
        'Synthetic export diagnostic: ${error.resultCode}: ${error.message}',
      );
    } finally {
      db.close();
    }
  });

  test('native build is SQLCipher; database and WAL conceal plaintext', () {
    final db = openEncryptedDatabase(path, key, validateLegacy: validate);
    expect(db.select('PRAGMA cipher_version').single.values.single, isNotEmpty);
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('CREATE TABLE secrets(value TEXT)');
    db.execute('INSERT INTO secrets VALUES(?)', [privateSentinel]);
    expect(hasPlaintextSqliteHeader(path), isFalse);
    expect(
      latin1.decode(File('$path-wal').readAsBytesSync()),
      isNot(contains(privateSentinel)),
    );
    db.close();
    final reopened = openEncryptedDatabase(path, key, validateLegacy: validate);
    expect(
      reopened.select('SELECT value FROM secrets').single['value'],
      privateSentinel,
    );
    reopened.close();
  });

  test(
    'wrong key fails without changing the encrypted file or exposing key',
    () {
      final db = openEncryptedDatabase(path, key, validateLegacy: validate);
      db.execute('CREATE TABLE secrets(value TEXT)');
      db.execute('INSERT INTO secrets VALUES(?)', [privateSentinel]);
      db.close();
      final before = File(path).readAsBytesSync();
      final wrong = Uint8List(32)..fillRange(0, 32, 255);
      expect(
        () => openEncryptedDatabase(path, wrong, validateLegacy: validate),
        throwsA(
          isA<EncryptedDatabaseException>().having(
            (e) => '$e',
            'safe message',
            allOf(isNot(contains('ffff')), isNot(contains('PRAGMA'))),
          ),
        ),
      );
      expect(File(path).readAsBytesSync(), before);
      final reopened = openEncryptedDatabase(
        path,
        key,
        validateLegacy: validate,
      );
      expect(
        reopened.select('SELECT count(*) FROM secrets').single.values.single,
        1,
      );
      reopened.close();
    },
  );

  test('migration preserves totals, identities, indexes, triggers, views and backup', () {
    fixture(path, wal: true);
    final db = openEncryptedDatabase(path, key, validateLegacy: validate);
    validate(db);
    expect(db.select('SELECT amount FROM total').single['amount'], 113580);
    expect(db.select('SELECT count(*) FROM audit').single.values.single, 2);
    expect(
      db.select("SELECT name FROM sqlite_master WHERE name='ledger_amount'"),
      hasLength(1),
    );
    db.execute(
      "INSERT INTO ledger(amount_minor,payee) VALUES(20,'After migration')",
    );
    expect(db.select('SELECT count(*) FROM audit').single.values.single, 3);
    db.close();
    assertEncrypted(path);
    assertEncrypted('$path.encrypted-recovery');
    final backup = openEncryptedDatabase(
      '$path.encrypted-recovery',
      key,
      validateLegacy: validate,
    );
    expect(backup.select('SELECT amount FROM total').single['amount'], 113580);
    backup.close();
    expect(File('$path.pre-encryption').existsSync(), isFalse);
    expect(File('$path.encrypting').existsSync(), isFalse);
    expect(File('$path.encryption-state.json').existsSync(), isFalse);
    expect(File('$path-wal').existsSync(), isFalse);
  });

  test('incompatible plaintext is rejected byte-for-byte before migration', () {
    fixture(path);
    final future = sqlite3.open(path)..userVersion = 999;
    future.close();
    final before = File(path).readAsBytesSync();
    expect(
      () => openEncryptedDatabase(path, key, validateLegacy: validate),
      throwsStateError,
    );
    expect(File(path).readAsBytesSync(), before);
    expect(
      encryptionRecoveryPaths(path).any((p) => File(p).existsSync()),
      isFalse,
    );
  });

  test(
    'empty primary beside an encrypted recovery snapshot is never reset',
    () {
      fixture(path);
      openEncryptedDatabase(path, key, validateLegacy: validate).close();
      final backup = File('$path.encrypted-recovery').readAsBytesSync();
      File(path).writeAsBytesSync([]);
      expect(
        () => openEncryptedDatabase(path, key, validateLegacy: validate),
        throwsA(isA<EncryptedDatabaseException>()),
      );
      expect(File(path).lengthSync(), 0);
      expect(File('$path.encrypted-recovery').readAsBytesSync(), backup);
    },
  );

  test(
    'active old writer prevents migration without losing uncommitted data',
    () {
      fixture(path);
      final old = sqlite3.open(path);
      old.execute('BEGIN IMMEDIATE');
      old.execute(
        "INSERT INTO ledger(amount_minor,payee) VALUES(30,'Active writer')",
      );
      expect(
        () => openEncryptedDatabase(path, key, validateLegacy: validate),
        throwsA(isA<EncryptedDatabaseException>()),
      );
      old.execute('COMMIT');
      old.close();
      final db = openEncryptedDatabase(path, key, validateLegacy: validate);
      expect(db.select('SELECT amount FROM total').single['amount'], 113610);
      db.close();
    },
  );

  test('verified migration resumes safely after crash between two renames', () {
    fixture(path);
    final original = File(path).readAsBytesSync();
    openEncryptedDatabase(path, key, validateLegacy: validate).close();
    final encrypted = File(path).readAsBytesSync();
    File(path).renameSync('$path.encrypting');
    File('$path.pre-encryption').writeAsBytesSync(original, flush: true);
    File('$path.encryption-state.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'originalSha256': sha256.convert(original).toString(),
        'encryptedSha256': sha256.convert(encrypted).toString(),
      }),
      flush: true,
    );
    final db = openEncryptedDatabase(path, key, validateLegacy: validate);
    expect(db.select('SELECT amount FROM total').single['amount'], 113580);
    db.close();
    assertEncrypted(path);
    expect(File('$path.pre-encryption').existsSync(), isFalse);
    expect(File('$path.encryption-state.json').existsSync(), isFalse);
  });

  test(
    'interrupted migration with wrong key preserves every recovery file',
    () {
      fixture(path);
      final original = File(path).readAsBytesSync();
      openEncryptedDatabase(path, key, validateLegacy: validate).close();
      final encrypted = File(path).readAsBytesSync();
      File(path).renameSync('$path.encrypting');
      File('$path.pre-encryption').writeAsBytesSync(original);
      File('$path.encryption-state.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'originalSha256': sha256.convert(original).toString(),
          'encryptedSha256': sha256.convert(encrypted).toString(),
        }),
      );
      expect(
        () => openEncryptedDatabase(
          path,
          Uint8List(32),
          validateLegacy: validate,
        ),
        throwsA(isA<EncryptedDatabaseException>()),
      );
      expect(File(path).existsSync(), isFalse);
      expect(File('$path.pre-encryption').readAsBytesSync(), original);
      expect(File('$path.encrypting').readAsBytesSync(), encrypted);
      expect(File('$path.encrypted-recovery').readAsBytesSync(), encrypted);
      expect(File('$path.encryption-state.json').existsSync(), isTrue);
    },
  );
}
