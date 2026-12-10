import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('plaintext v1 encrypts and upgrades to v5 in the worker without changing reports', () async {
    final folder = Directory.systemTemp.createTempSync(
      'cashflow_encrypt_upgrade_',
    );
    final path = '${folder.path}${Platform.pathSeparator}legacy.db';
    final key = Uint8List.fromList(List.generate(32, (i) => i + 17));
    FinanceRepository? repository;
    try {
      final legacy = sqlite3.open(path);
      legacy.execute('''
        CREATE TABLE accounts(id TEXT PRIMARY KEY,name TEXT,institution TEXT,kind TEXT,currency TEXT,opening_minor INTEGER);
        CREATE TABLE ledger(id TEXT PRIMARY KEY,account_id TEXT REFERENCES accounts(id),occurred_on TEXT,payee TEXT,category TEXT,
          kind TEXT,amount_minor INTEGER,note TEXT,is_pending INTEGER,transfer_group TEXT);
        CREATE INDEX ledger_date ON ledger(occurred_on DESC, id DESC);
        CREATE INDEX ledger_account_date ON ledger(account_id, occurred_on DESC, id DESC);
        CREATE INDEX ledger_transfer ON ledger(transfer_group);
        INSERT INTO accounts VALUES ('manual','Synthetic checking','','checking','USD',10000);
        INSERT INTO ledger VALUES ('expense','manual','2026-01-02','Purchase','Food','expense',-150,'Preserved note',0,NULL);
        INSERT INTO ledger VALUES ('income','manual','2026-01-03','Pay','Salary','income',20000,'',0,NULL);
        INSERT INTO ledger VALUES ('pending','manual','2026-01-04','Pending','Food','expense',-700,'',1,NULL);
        PRAGMA application_id = 1128680535;
        PRAGMA user_version = 1;
      ''');
      legacy.close();
      repository = await FinanceRepository.open(path, encryptionKey: key);
      final all = DateRange.forPeriod(
        ReportPeriod.allTime,
        DateTime(2026, 12, 4),
      );
      expect((await repository.getAccounts()).single.balanceMinor, 29850);
      final report = await repository.report(all);
      expect(report.incomeMinor, 20000);
      expect(report.expenseMinor, 150);
      expect(report.netMinor, 19850);
      expect(report.pendingCount, 1);
      final entries = (await repository.transactions(all)).entries;
      expect(
        entries.singleWhere((e) => e.id == 'expense').note,
        'Preserved note',
      );
      expect(await repository.getBankSyncStates(), isEmpty);
      await repository.close();
      repository = null;
      expect(hasPlaintextSqliteHeader(path), isFalse);
      expect(hasPlaintextSqliteHeader('$path.encrypted-recovery'), isFalse);
      final check = openEncryptedDatabase(path, key, validateLegacy: (_) {});
      expect(check.userVersion, currentFinanceSchemaVersion);
      expect(check.select('PRAGMA foreign_key_check'), isEmpty);
      for (final index in [
        'ledger_date',
        'ledger_account_date',
        'ledger_transfer',
      ]) {
        expect(
          check.select('SELECT name FROM sqlite_master WHERE name=?', [index]),
          hasLength(1),
        );
      }
      check.close();
      // Reopening through the application also exercises the current schema
      // ceiling and both migrations' already-upgraded paths.
      repository = await FinanceRepository.open(path, encryptionKey: key);
      expect((await repository.getAccounts()).single.balanceMinor, 29850);
      expect((await repository.report(all)).netMinor, 19850);
    } finally {
      await repository?.close();
      folder.deleteSync(recursive: true);
    }
  });
}
