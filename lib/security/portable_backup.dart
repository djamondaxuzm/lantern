import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'encrypted_database.dart';

const portableBackupFormatVersion = 1;
const maxPortableBackupBytes = 512 * 1024 * 1024;
const _applicationId = 1128680535;
const _manifestTable = 'lantern_backup_manifest';
const _workspaceKinds = {'sample', 'sandbox', 'personal'};

class PortableBackupException implements Exception {
  const PortableBackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

class PortableBackupInfo {
  const PortableBackupInfo({
    required this.formatVersion,
    required this.schemaVersion,
    required this.createdAt,
    required this.workspaceKind,
    required this.accountCount,
    required this.transactionCount,
    required this.fileBytes,
  });
  final int formatVersion;
  final int schemaVersion;
  final DateTime createdAt;
  final String workspaceKind;
  final int accountCount;
  final int transactionCount;
  final int fileBytes;
}

const _invalidBackup = PortableBackupException(
  'The backup could not be unlocked or verified. Check its passphrase and use '
  'an intact Lantern backup. No existing database has been changed.',
);
const _unsupportedBackup = PortableBackupException(
  'This backup is not compatible with this version of Lantern. '
  'Keep the backup and update Lantern before trying again.',
);

void validateBackupPassphrase(String value) {
  if (value.runes.length < 12 ||
      utf8.encode(value).length > 1024 ||
      value.contains('\u0000') ||
      value.trim().isEmpty) {
    throw const PortableBackupException(
      'Use a backup passphrase of at least 12 characters and at most 1024 UTF-8 '
      'bytes. Keep it somewhere safe; a forgotten passphrase cannot be recovered.',
    );
  }
}

// This fixed prefix prevents a user passphrase resembling SQLCipher's x'...'
// raw-key notation from bypassing the native password KDF. No custom cipher.
String _password(String passphrase) =>
    'Lantern portable backup v1: $passphrase';
String _quote(String text) => "'${text.replaceAll("'", "''")}'";

void _requireCipher(Database db) {
  if (db.select('PRAGMA cipher_version').isEmpty) {
    throw const PortableBackupException(
      'This build does not include SQLCipher. Use a complete Lantern build.',
    );
  }
}

void _cipher(Database db) {
  _requireCipher(db);
  db.execute('PRAGMA cipher_log_level = NONE');
  db.execute('PRAGMA cipher_memory_security = ON');
  db.execute('PRAGMA temp_store = MEMORY');
  db.execute('PRAGMA trusted_schema = OFF');
}

void _backupCipherSettings(Database db, [String schema = 'main']) {
  // Pin format v1 so later SQLCipher default changes cannot alter old backups.
  db.execute('PRAGMA $schema.cipher_compatibility = 4');
  db.execute('PRAGMA $schema.cipher_page_size = 4096');
  db.execute('PRAGMA $schema.kdf_iter = 256000');
  db.execute('PRAGMA $schema.cipher_kdf_algorithm = PBKDF2_HMAC_SHA512');
  db.execute('PRAGMA $schema.cipher_hmac_algorithm = HMAC_SHA512');
  db.execute('PRAGMA $schema.cipher_use_hmac = ON');
  db.execute('PRAGMA $schema.cipher_plaintext_header_size = 0');
}

void _checkFile(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw _invalidBackup;
  }
  final size = File(path).lengthSync();
  if (size < 4096 || size > maxPortableBackupBytes || size % 4096 != 0) {
    throw _invalidBackup;
  }
  if (hasPlaintextSqliteHeader(path)) throw _invalidBackup;
  // A portable snapshot must be self-contained, not an actively edited DB.
  for (final suffix in ['-wal', '-journal']) {
    final sidecar = File('$path$suffix');
    if (sidecar.existsSync() && sidecar.lengthSync() > 0) throw _invalidBackup;
  }
}

Database _openBackup(String path, String passphrase) {
  _checkFile(path);
  Database? db;
  try {
    db = sqlite3.open(path, mode: OpenMode.readOnly);
    _cipher(db);
    db.execute('PRAGMA key = ${_quote(_password(passphrase))}');
    _backupCipherSettings(db);
    db.execute('PRAGMA query_only = ON');
    db.select('SELECT count(*) FROM sqlite_master');
    return db;
  } catch (_) {
    db?.close();
    throw _invalidBackup;
  }
}

void _verify(Database db, void Function(Database) validateSchema) {
  try {
    if (db.select('PRAGMA application_id').single.values.single !=
            _applicationId ||
        db.userVersion < 1)
      throw _unsupportedBackup;
    if (db.select('PRAGMA cipher_integrity_check').isNotEmpty ||
        db.select('PRAGMA integrity_check').single.values.single != 'ok' ||
        db.select('PRAGMA foreign_key_check').isNotEmpty) {
      throw _invalidBackup;
    }
    validateSchema(db);
  } on PortableBackupException {
    rethrow;
  } on SqliteException {
    throw _invalidBackup;
  } catch (_) {
    throw _unsupportedBackup;
  }
}

PortableBackupInfo _info(Database db, String path) {
  try {
    final rows = db.select('SELECT * FROM $_manifestTable');
    if (rows.length != 1) throw _invalidBackup;
    final row = rows.single;
    if (row['format_version'] != portableBackupFormatVersion)
      throw _unsupportedBackup;
    final version = row['schema_version'];
    final workspace = row['workspace_kind'];
    final accounts = row['account_count'];
    final transactions = row['transaction_count'];
    final created = row['created_at'];
    if (version is! int ||
        version != db.userVersion ||
        workspace is! String ||
        !_workspaceKinds.contains(workspace) ||
        accounts is! int ||
        accounts < 0 ||
        transactions is! int ||
        transactions < 0 ||
        created is! String) {
      throw _invalidBackup;
    }
    final date = DateTime.tryParse(created);
    if (date == null ||
        !date.isUtc ||
        date.year < 2020 ||
        date.isAfter(DateTime.now().toUtc().add(const Duration(days: 1)))) {
      throw _invalidBackup;
    }
    if (db.select('SELECT count(*) FROM accounts').single.values.single !=
            accounts ||
        db.select('SELECT count(*) FROM ledger').single.values.single !=
            transactions) {
      throw _invalidBackup;
    }
    return PortableBackupInfo(
      formatVersion: portableBackupFormatVersion,
      schemaVersion: version,
      createdAt: date,
      workspaceKind: workspace,
      accountCount: accounts,
      transactionCount: transactions,
      fileBytes: File(path).lengthSync(),
    );
  } on PortableBackupException {
    rethrow;
  } catch (_) {
    throw _invalidBackup;
  }
}

PortableBackupInfo inspectPortableBackup(
  String sourcePath,
  String passphrase, {
  required void Function(Database) validateSchema,
}) {
  validateBackupPassphrase(passphrase);
  final db = _openBackup(sourcePath, passphrase);
  try {
    _verify(db, validateSchema);
    return _info(db, sourcePath);
  } finally {
    db.close();
  }
}

class _NewOutput {
  _NewOutput(String destination) : target = File(destination) {
    if (destination.trim().isEmpty || destination == ':memory:') {
      throw const PortableBackupException(
        'Choose a new file for the backup or restored workspace.',
      );
    }
    target.parent.createSync(recursive: true);
    try {
      target.createSync(exclusive: true);
    } on FileSystemException {
      throw const PortableBackupException(
        'The destination already exists or cannot be created. Choose a new file; existing data is never replaced.',
      );
    }
    final random = Random.secure();
    final suffix = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    stage = File('${target.path}.lantern-partial-$suffix');
    try {
      stage.createSync(exclusive: true);
    } catch (_) {
      if (target.existsSync() && target.lengthSync() == 0) target.deleteSync();
      rethrow;
    }
  }
  final File target;
  late final File stage;
  var published = false;

  void publish() {
    if (FileSystemEntity.typeSync(target.path, followLinks: false) !=
            FileSystemEntityType.file ||
        target.lengthSync() != 0 ||
        stage.lengthSync() > maxPortableBackupBytes) {
      throw const PortableBackupException(
        'The destination changed or the snapshot exceeds the 512 MiB limit. Existing data was preserved.',
      );
    }
    stage.renameSync(target.path); // Replaces only our reserved empty file.
    published = true;
  }

  void cleanup() {
    if (stage.existsSync()) stage.deleteSync();
    for (final suffix in ['-wal', '-shm', '-journal', '.encryption.lock']) {
      final file = File('${stage.path}$suffix');
      if (file.existsSync()) file.deleteSync();
    }
    if (!published && target.existsSync() && target.lengthSync() == 0)
      target.deleteSync();
  }
}

PortableBackupInfo exportPortableBackup(
  Database source,
  String destination,
  String passphrase, {
  required String workspaceKind,
  required void Function(Database) validateSchema,
}) {
  validateBackupPassphrase(passphrase);
  if (!_workspaceKinds.contains(workspaceKind))
    throw const PortableBackupException('Unknown workspace type.');
  // Do not change settings on the worker's live connection while backing up.
  _requireCipher(source);
  validateSchema(source);
  if (source.select("SELECT name FROM sqlite_master WHERE name=?", [
    _manifestTable,
  ]).isNotEmpty) {
    throw const PortableBackupException(
      'This workspace contains an unexpected backup manifest.',
    );
  }
  final output = _NewOutput(destination);
  var attached = false;
  var transaction = false;
  try {
    source.execute('ATTACH DATABASE ? AS portable KEY ?', [
      output.stage.path,
      _password(passphrase),
    ]);
    attached = true;
    _backupCipherSettings(source, 'portable');
    source.execute('BEGIN');
    transaction = true;
    final version = source.userVersion;
    // SQLCipher returns page_size as text, while stock SQLite returns an int.
    final pageCount = int.parse(
      '${source.select('PRAGMA page_count').single.values.single}',
    );
    final pageSize = int.parse(
      '${source.select('PRAGMA page_size').single.values.single}',
    );
    if (pageCount * pageSize > maxPortableBackupBytes)
      throw const PortableBackupException(
        'This workspace exceeds the 512 MiB portable-backup limit.',
      );
    final accounts = source
        .select('SELECT count(*) FROM accounts')
        .single
        .values
        .single;
    final transactions = source
        .select('SELECT count(*) FROM ledger')
        .single
        .values
        .single;
    source.select("SELECT sqlcipher_export('portable')");
    source.execute('PRAGMA portable.user_version = $version');
    source.execute('PRAGMA portable.application_id = $_applicationId');
    source.execute('''CREATE TABLE portable.$_manifestTable(
      format_version INTEGER NOT NULL, schema_version INTEGER NOT NULL,
      created_at TEXT NOT NULL, workspace_kind TEXT NOT NULL,
      account_count INTEGER NOT NULL, transaction_count INTEGER NOT NULL)''');
    source.execute('INSERT INTO portable.$_manifestTable VALUES(?,?,?,?,?,?)', [
      portableBackupFormatVersion,
      version,
      DateTime.now().toUtc().toIso8601String(),
      workspaceKind,
      accounts,
      transactions,
    ]);
    source.execute('COMMIT');
    transaction = false;
    source.execute('DETACH DATABASE portable');
    attached = false;
    final info = inspectPortableBackup(
      output.stage.path,
      passphrase,
      validateSchema: validateSchema,
    );
    output.publish();
    return info;
  } on PortableBackupException {
    rethrow;
  } catch (_) {
    throw const PortableBackupException(
      'The encrypted backup could not be completed. No existing file was replaced.',
    );
  } finally {
    try {
      if (transaction) source.execute('ROLLBACK');
    } finally {
      try {
        if (attached) source.execute('DETACH DATABASE portable');
      } finally {
        output.cleanup();
      }
    }
  }
}

PortableBackupInfo restorePortableBackup(
  String sourcePath,
  String passphrase,
  String destination,
  Uint8List newDeviceKey, {
  required void Function(Database) validateSchema,
}) {
  if (newDeviceKey.length != 32)
    throw const PortableBackupException(
      'A new device encryption key is required.',
    );
  final info = inspectPortableBackup(
    sourcePath,
    passphrase,
    validateSchema: validateSchema,
  );
  final output = _NewOutput(destination);
  Database? restored;
  var transaction = false;
  var attached = false;
  try {
    restored = sqlite3.open(output.stage.path, uri: true);
    _cipher(restored);
    final hex = newDeviceKey
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    restored.execute('PRAGMA key = "x\'$hex\'"');
    final readOnlyUri = Uri.file(
      File(sourcePath).absolute.path,
      windows: Platform.isWindows,
    ).replace(queryParameters: {'mode': 'ro'}).toString();
    restored.execute('ATTACH DATABASE ? AS backup_source KEY ?', [
      readOnlyUri,
      _password(passphrase),
    ]);
    attached = true;
    _backupCipherSettings(restored, 'backup_source');
    restored.execute('BEGIN');
    transaction = true;
    restored.select("SELECT sqlcipher_export('main','backup_source')");
    restored.execute('PRAGMA user_version = ${info.schemaVersion}');
    restored.execute('PRAGMA application_id = $_applicationId');
    restored.execute('COMMIT');
    transaction = false;
    restored.execute('DETACH DATABASE backup_source');
    attached = false;
    restored.close();
    restored = null;
    // Reload the exported schema before resolving copied triggers. Export
    // writes schema definitions directly; the attached source must also be
    // detached before any restore-only mutations are performed.
    restored = openEncryptedDatabase(
      output.stage.path,
      newDeviceKey,
      validateLegacy: validateSchema,
    );
    restored.execute('BEGIN');
    transaction = true;
    final copiedInfo = _info(restored, output.stage.path);
    if (copiedInfo.createdAt != info.createdAt ||
        copiedInfo.workspaceKind != info.workspaceKind ||
        copiedInfo.accountCount != info.accountCount ||
        copiedInfo.transactionCount != info.transactionCount)
      throw _invalidBackup;
    restored.execute('DROP TABLE main.$_manifestTable');
    if (info.schemaVersion >= 2) {
      // Restore is not a banking event. Preserve custom triggers without firing
      // their side effects when disabling credential-free restored links.
      final triggers = restored.select(
        "SELECT name,sql FROM main.sqlite_master WHERE type='trigger' AND tbl_name='bank_connections'",
      );
      for (final trigger in triggers) {
        final name = (trigger['name'] as String).replaceAll('"', '""');
        restored.execute('DROP TRIGGER main."$name"');
      }
      restored.execute(
        '''UPDATE main.bank_connections SET enabled=0, cursor=NULL,
        last_attempt_at=NULL,last_success_at=NULL,last_error=NULL''',
      );
      for (final trigger in triggers) {
        restored.execute(trigger['sql'] as String);
      }
    }
    restored.execute('COMMIT');
    transaction = false;
    _verify(restored, validateSchema);
    restored.close();
    restored = null;
    _checkFile(output.stage.path);
    // Reopen with the new device key through the actual production path.
    final reopened = openEncryptedDatabase(
      output.stage.path,
      newDeviceKey,
      validateLegacy: validateSchema,
    );
    try {
      _verify(reopened, validateSchema);
    } finally {
      reopened.close();
    }
    File('${output.stage.path}.encryption.lock').deleteSync();
    output.publish();
    return info;
  } on PortableBackupException {
    rethrow;
  } catch (_) {
    throw const PortableBackupException(
      'The backup could not be restored. The original workspace and backup were kept.',
    );
  } finally {
    try {
      if (restored != null) {
        try {
          if (transaction) restored.execute('ROLLBACK');
        } finally {
          try {
            if (attached) restored.execute('DETACH DATABASE backup_source');
          } finally {
            restored.close();
          }
        }
      }
    } finally {
      output.cleanup();
    }
  }
}
