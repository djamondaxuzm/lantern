import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:cashflow/security/portable_backup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const password = "a long 'quoted' passphrase 🔒";

void main() {
  late Directory folder;
  late String sourcePath;
  late String backupPath;
  late String restoredPath;
  late Uint8List oldKey;
  late Uint8List newKey;
  FinanceRepository? source;
  final all = DateRange.forPeriod(ReportPeriod.allTime, DateTime(2026, 12, 5));

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('lantern-backup-fixture-');
    sourcePath = '${folder.path}/source.sqlite';
    backupPath = '${folder.path}/portable.lantern';
    restoredPath = '${folder.path}/new-device.sqlite';
    oldKey = Uint8List.fromList(List.generate(32, (i) => i + 1));
    newKey = Uint8List.fromList(List.generate(32, (i) => 255 - i));
    source = await FinanceRepository.open(sourcePath, encryptionKey: oldKey);
    await source!.saveCategoryRule(
      const CategoryRule(
        name: 'Fixture rule',
        merchantText: 'Future fixture',
        category: 'Fixtures',
      ),
    );
    await source!.addAccount(
      name: 'Private fixture',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 10000,
    );
    final manual = (await source!.getAccounts()).single.id;
    await source!.addEntry(
      accountId: manual,
      occurredOn: DateTime(2026, 12, 1),
      payee: 'Fixture income',
      category: 'Salary',
      kind: FlowKind.income,
      amountMinor: 20000,
      note: 'A private synthetic note',
    );
    final bank = BankAccountSnapshot(
      id: 'bank-account',
      providerConnectionId: 'item',
      name: 'Fixture bank',
      institution: 'Fake institution',
      currency: 'USD',
      kind: AccountKind.checking,
      balanceMinor: 77777,
      balanceAt: DateTime.utc(2026, 12, 4),
      transactions: [
        BankTransactionSnapshot(
          id: 'bank-entry',
          occurredOn: DateTime(2026, 12, 2),
          amountMinor: -1234,
          description: 'Fixture purchase',
          kindHint: FlowKind.expense,
        ),
      ],
    );
    await source!.saveBankConnectionSelection(
      'fixture-connection',
      accountKeys: {bank.accountKey},
    );
    await source!.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'fixture-connection',
        accounts: [bank],
        requestedFrom: DateTime(2026),
        requestedTo: DateTime(2026, 12, 5),
        fetchedAt: DateTime.utc(2026, 12, 4),
        nextCursor: 'synthetic-cursor',
      ),
    );
    await source!.close();
    source = null;
    final db = openEncryptedDatabase(
      sourcePath,
      oldKey,
      validateLegacy: (_) {},
    );
    try {
      db.execute('CREATE INDEX custom_payee_index ON ledger(payee)');
      db.execute('CREATE TABLE custom_audit(message TEXT)');
      db.execute("INSERT INTO custom_audit VALUES('preserved')");
      db.execute(
        "CREATE TRIGGER bank_update_audit AFTER UPDATE ON bank_connections BEGIN INSERT INTO custom_audit VALUES('must not fire on restore'); END",
      );
      db.execute(
        'CREATE VIEW custom_account_names AS SELECT name FROM accounts',
      );
      db.execute(
        "INSERT INTO scheduled_items VALUES('schedule','Rent',?,'expense',2000,'monthly','2026-12-01',NULL,1,'Fixture schedule')",
        [manual],
      );
      db.execute(
        "INSERT INTO skipped_occurrences VALUES('schedule','2026-12-01')",
      );
      final entry = db
          .select("SELECT id FROM ledger WHERE payee='Fixture income'")
          .single['id'];
      db.execute('INSERT INTO csv_import_rows VALUES(?,?,?,?,?)', [
        manual,
        'a' * 64,
        2,
        entry,
        '2026-12-04T00:00:00Z',
      ]);
    } finally {
      db.close();
    }
    source = await FinanceRepository.open(sourcePath, encryptionKey: oldKey);
  });

  tearDown(() async {
    await source?.close();
    folder.deleteSync(recursive: true);
  });

  Future<PortableBackupInfo> export([String secret = password]) => source!
      .exportPortableBackup(backupPath, secret, workspaceKind: 'personal');

  test('encrypted v5 worker snapshot restores all finance data under a new device key', () async {
    final originalAccounts = await source!.getAccounts();
    final originalReport = await source!.report(all);
    final originalEntries = (await source!.transactions(all)).entries;
    final exported = await export();
    expect(exported.schemaVersion, currentFinanceSchemaVersion);
    expect(exported.accountCount, 2);
    expect(exported.transactionCount, 2);
    expect(exported.workspaceKind, 'personal');
    expect(exported.fileBytes, greaterThan(4096));
    expect(hasPlaintextSqliteHeader(backupPath), isFalse);
    expect(
      latin1.decode(File(backupPath).readAsBytesSync()),
      isNot(contains('Private fixture')),
    );
    final inspected = await FinanceRepository.inspectBackup(
      backupPath,
      password,
    );
    expect(inspected.createdAt, exported.createdAt);
    final backupBytes = File(backupPath).readAsBytesSync();
    await FinanceRepository.restoreToNewDatabase(
      backupPath,
      password,
      restoredPath,
      newKey,
    );
    expect(
      newKey,
      List.generate(32, (i) => 255 - i),
      reason: 'Caller-owned key must not be zeroed',
    );
    expect(File(backupPath).readAsBytesSync(), backupBytes);
    expect(hasPlaintextSqliteHeader(restoredPath), isFalse);
    expect(
      () => openEncryptedDatabase(restoredPath, oldKey, validateLegacy: (_) {}),
      throwsA(isA<EncryptedDatabaseException>()),
    );
    final restored = await FinanceRepository.open(
      restoredPath,
      encryptionKey: newKey,
    );
    try {
      final accounts = await restored.getAccounts();
      expect(
        {for (final a in accounts) a.id: a.balanceMinor},
        {for (final a in originalAccounts) a.id: a.balanceMinor},
      );
      final report = await restored.report(all);
      expect(report.incomeMinor, originalReport.incomeMinor);
      expect(report.expenseMinor, originalReport.expenseMinor);
      expect(report.netMinor, originalReport.netMinor);
      expect(
        (await restored.transactions(all)).entries.map((e) => e.id),
        originalEntries.map((e) => e.id),
      );
      final state = (await restored.getBankSyncStates()).single;
      final rule = (await restored.listCategoryRules()).single;
      expect(rule.name, 'Fixture rule');
      expect(rule.merchantText, 'Future fixture');
      expect(rule.category, 'Fixtures');
      expect(state.enabled, isFalse);
      expect(state.cursor, isNull);
      expect(state.lastSuccessAt, isNull);
      expect((await source!.getBankSyncStates()).single.enabled, isTrue);
      expect(
        (await source!.getBankSyncStates()).single.cursor,
        'synthetic-cursor',
      );
    } finally {
      await restored.close();
    }
    final db = openEncryptedDatabase(
      restoredPath,
      newKey,
      validateLegacy: (_) {},
    );
    try {
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
      expect(
        db.select('SELECT * FROM custom_audit').single['message'],
        'preserved',
      );
      expect(db.select('SELECT * FROM custom_account_names'), hasLength(2));
      for (final table in [
        'scheduled_items',
        'skipped_occurrences',
        'csv_import_rows',
        'category_rules',
      ]) {
        expect(db.select('SELECT count(*) AS n FROM $table').single['n'], 1);
      }
      expect(
        db
            .select('SELECT count(*) AS n FROM ledger_category_state')
            .single['n'],
        2,
      );
      for (final name in ['custom_payee_index', 'bank_update_audit']) {
        expect(
          db.select('SELECT name FROM sqlite_master WHERE name=?', [name]),
          hasLength(1),
        );
      }
      expect(
        db.select(
          "SELECT name FROM sqlite_master WHERE name='lantern_backup_manifest'",
        ),
        isEmpty,
      );
    } finally {
      db.close();
    }
    expect(
      folder.listSync().where((e) => e.path.contains('lantern-partial')),
      isEmpty,
    );
  });

  test('wrong password and modified encrypted bytes cannot create a restored database', () async {
    await export();
    await expectLater(
      FinanceRepository.restoreToNewDatabase(
        backupPath,
        'wrong but long enough password',
        restoredPath,
        newKey,
      ),
      throwsA(isA<PortableBackupException>()),
    );
    expect(File(restoredPath).existsSync(), isFalse);
    final bytes = File(backupPath).readAsBytesSync();
    bytes[5000] ^= 0x80;
    File(backupPath).writeAsBytesSync(bytes, flush: true);
    await expectLater(
      FinanceRepository.inspectBackup(backupPath, password),
      throwsA(isA<PortableBackupException>()),
    );
    expect((await source!.getAccounts()).length, 2);
  });

  test('export and restore refuse existing destination files without modifying them', () async {
    await export();
    final backupBytes = File(backupPath).readAsBytesSync();
    await expectLater(export(), throwsA(isA<StateError>()));
    expect(File(backupPath).readAsBytesSync(), backupBytes);
    File(restoredPath).writeAsStringSync('Existing data must survive');
    await expectLater(
      FinanceRepository.restoreToNewDatabase(
        backupPath,
        password,
        restoredPath,
        newKey,
      ),
      throwsA(isA<PortableBackupException>()),
    );
    expect(File(restoredPath).readAsStringSync(), 'Existing data must survive');
    expect(
      folder.listSync().where((e) => e.path.contains('lantern-partial')),
      isEmpty,
    );
  });

  test('unsupported manifest and incorrect counts fail verification', () async {
    await export();
    final db = sqlite3.open(backupPath);
    db.execute(
      "PRAGMA key = 'Lantern portable backup v1: ${password.replaceAll("'", "''")}'",
    );
    db.execute('UPDATE lantern_backup_manifest SET format_version=99');
    db.close();
    await expectLater(
      FinanceRepository.inspectBackup(backupPath, password),
      throwsA(isA<PortableBackupException>()),
    );
    final corrected = sqlite3.open(backupPath);
    corrected.execute(
      "PRAGMA key = 'Lantern portable backup v1: ${password.replaceAll("'", "''")}'",
    );
    corrected.execute(
      'UPDATE lantern_backup_manifest SET format_version=1,transaction_count=1000',
    );
    corrected.close();
    await expectLater(
      FinanceRepository.restoreToNewDatabase(
        backupPath,
        password,
        restoredPath,
        newKey,
      ),
      throwsA(isA<PortableBackupException>()),
    );
    expect(File(restoredPath).existsSync(), isFalse);
  });

  test(
    'a password resembling a raw SQLCipher key still uses the password KDF',
    () async {
      final rawLike = "x'${'a' * 64}'";
      await export(rawLike);
      expect(
        (await FinanceRepository.inspectBackup(
          backupPath,
          rawLike,
        )).accountCount,
        2,
      );
      final db = sqlite3.open(backupPath, mode: OpenMode.readOnly);
      try {
        db.execute('PRAGMA key = "$rawLike"');
        expect(
          () => db.select('SELECT count(*) FROM sqlite_master'),
          throwsA(isA<SqliteException>()),
        );
      } finally {
        db.close();
      }
    },
  );

  test(
    'invalid passwords, plaintext files and incomplete snapshots are refused',
    () async {
      for (final secret in [
        'short',
        ' ' * 20,
        'valid length\u0000invalid',
        'é' * 600,
      ]) {
        expect(
          () => validateBackupPassphrase(secret),
          throwsA(isA<PortableBackupException>()),
        );
      }
      final plain = sqlite3.open(backupPath);
      plain.execute('CREATE TABLE example(id INTEGER)');
      plain.close();
      await expectLater(
        FinanceRepository.inspectBackup(backupPath, password),
        throwsA(isA<PortableBackupException>()),
      );
      File(backupPath).deleteSync();
      await export();
      File('$backupPath-wal').writeAsBytesSync([1, 2, 3]);
      await expectLater(
        FinanceRepository.inspectBackup(backupPath, password),
        throwsA(isA<PortableBackupException>()),
      );
      expect(File(restoredPath).existsSync(), isFalse);
    },
  );
}
