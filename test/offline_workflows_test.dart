import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:cashflow/workspace_recovery.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_vault.dart';

const _password = 'a synthetic portable backup passphrase';
final _today = DateTime(2026, 12, 4);
const _mapping = CsvColumnMapping(
  dateColumn: 0,
  payeeColumn: 1,
  amountColumn: 2,
  dateFormat: CsvDateFormat.iso,
);
Uint8List _csv(String rows) =>
    Uint8List.fromList(utf8.encode('Date,Description,Amount\n$rows'));

void main() {
  late Directory directory;
  late TestVault vault;
  late AppController controller;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-offline-flow-');
    vault = TestVault();
    controller = await AppController.open(
      directory: directory.path,
      demo: false,
      now: _today,
      vault: vault,
    );
    await controller.addAccount(
      name: 'Household checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
  });
  tearDown(() async {
    await controller.close();
    controller.dispose();
    await directory.delete(recursive: true);
  });

  test('CSV, rules, plans and backup roundtrip preserve financial facts and separate copies', () async {
    final account = controller.accounts.single.id;
    await controller.saveCategoryRule(
      const CategoryRule(
        name: 'Groceries',
        merchantText: 'grocer',
        category: 'Food',
      ),
    );
    final document = await controller.inspectCsv(
      _csv('2026-12-04,Payroll,1000.00\n2026-12-04,Local grocer,-25.00\n'),
    );
    final preview = await controller.previewCsvImport(
      document,
      accountId: account,
      mapping: _mapping,
    );
    final result = await controller.commitCsvImport(
      preview.id,
      selectedRows: preview.rows.map((r) => r.recordNumber).toSet(),
    );
    expect(result.inserted, 2);
    expect(controller.accounts.single.balanceMinor, 197500);
    expect(controller.report.incomeMinor, 100000);
    expect(controller.report.expenseMinor, 2500);
    expect(
      controller.entries.singleWhere((e) => e.payee == 'Local grocer').category,
      'Food',
    );
    await controller.saveScheduledItem(
      ScheduledItem(
        name: 'Internet',
        accountId: account,
        kind: FlowKind.expense,
        amountMinor: 5000,
        frequency: ScheduleFrequency.monthly,
        firstDueOn: DateTime(2026, 12, 10),
      ),
    );
    final forecast = buildCashForecast(
      accounts: controller.accounts,
      items: controller.scheduledItems,
      today: _today,
    );
    expect(forecast.endingMinor, 192500);
    expect(controller.netWorth.netMinor, 197500);
    final bytes = await controller.exportBackup(_password);
    expect(
      latin1.decode(bytes.take(16).toList()),
      isNot('SQLite format 3\u0000'),
    );
    await controller.addEntry(
      accountId: account,
      occurredOn: _today,
      payee: 'Only in original',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -100,
    );
    final originalPath = controller.databasePath;
    final info = await controller.restoreBackup(bytes, _password);
    expect(info.workspaceKind, 'personal');
    expect(controller.isRecoveredWorkspace, isTrue);
    expect(controller.databasePath, isNot(originalPath));
    expect(controller.accounts.single.balanceMinor, 197500);
    expect(
      controller.entries.any((e) => e.payee == 'Only in original'),
      isFalse,
    );
    expect(controller.scheduledItems.single.name, 'Internet');
    expect(controller.categoryRules.single.name, 'Groceries');
    expect(controller.backendConfigured, isFalse);
    await expectLater(
      controller.configureBankBackend('http://127.0.0.1:8787', 'a' * 43),
      throwsA(isA<Exception>()),
    );
    final copies = await controller.getRecoveredWorkspaces();
    expect(copies, hasLength(1));
    await controller.switchDataMode(false);
    expect(controller.databasePath, originalPath);
    expect(controller.accounts.single.balanceMinor, 197400);
    await controller.openRecoveredWorkspace(copies.single);
    expect(controller.accounts.single.balanceMinor, 197500);
    final restoredPath = controller.databasePath;
    await controller.close();
    controller.dispose();
    controller = await AppController.open(
      directory: directory.path,
      now: _today,
      vault: vault,
    );
    expect(controller.databasePath, restoredPath);
    expect(controller.isRecoveredWorkspace, isTrue);
    final replay = await controller.inspectCsv(
      _csv('2026-12-04,Payroll,1000.00\n2026-12-04,Local grocer,-25.00\n'),
    );
    final replayPreview = await controller.previewCsvImport(
      replay,
      accountId: account,
      mapping: _mapping,
    );
    expect(replayPreview.replayCount, 2);
    bytes.fillRange(0, bytes.length, 0);
  });

  test(
    'recovery works without the original keys or a readable backend setting',
    () async {
      final bytes = await controller.exportBackup(_password);
      final originalPath = controller.databasePath;
      await controller.close();
      controller.dispose();
      final originalHash = sha256.convert(
        await File(originalPath).readAsBytes(),
      );
      final replacementVault = TestVault()
        ..values['cashflow.bank_backend.v1'] =
            'deliberately corrupt old configuration';
      final restored = await withBackupFile(
        bytes,
        (source) => restoreWorkspace(
          directory: directory.path,
          source: source,
          password: _password,
          vault: replacementVault,
        ),
      );
      await selectRecoveredWorkspace(directory.path, restored);
      controller = await AppController.open(
        directory: directory.path,
        now: _today,
        vault: replacementVault,
      );
      expect(controller.accounts.single.name, 'Household checking');
      expect(controller.isRecoveredWorkspace, isTrue);
      expect(controller.backendConfigured, isFalse);
      expect(
        sha256.convert(await File(originalPath).readAsBytes()),
        originalHash,
      );
      expect(
        replacementVault.values.containsKey('cashflow.database.v1.personal'),
        isFalse,
      );
    },
  );

  test(
    'failed return to main keeps a recovered copy offline and selected',
    () async {
      final backup = await controller.exportBackup(_password);
      await controller.restoreBackup(backup, _password);
      final restoredPath = controller.databasePath;
      final preferences = await File('${directory.path}/preferences.json')
          .readAsString();
      vault.values['cashflow.bank_backend.v1'] = jsonEncode({
        'url': 'http://127.0.0.1:8787',
        'pairingKey': 'a' * 43,
        'environment': 'production',
        'instanceId': 'synthetic-backend',
        'pendingSession': 'pending-fixture',
      });
      vault.values.remove('cashflow.database.v1.personal');
      await expectLater(
        controller.switchDataMode(false),
        throwsA(isA<Exception>()),
      );
      expect(controller.databasePath, restoredPath);
      expect(controller.isRecoveredWorkspace, isTrue);
      expect(controller.backendConfigured, isFalse);
      expect(controller.bankEnvironment, isNull);
      expect(controller.hasPendingBankConnection, isFalse);
      expect(
        await File('${directory.path}/preferences.json').readAsString(),
        preferences,
      );
      expect(controller.accounts.single.balanceMinor, 100000);
    },
  );

  test('wrong backup passphrase leaves active preferences, data and key count unchanged', () async {
    await controller.switchDataMode(true);
    await controller.switchDataMode(false);
    final bytes = await controller.exportBackup(_password);
    final path = controller.databasePath;
    final preferences = await File('${directory.path}/preferences.json')
        .readAsString();
    final keyCount = vault.values.length;
    await expectLater(
      controller.restoreBackup(bytes, 'incorrect but long enough'),
      throwsA(isA<Exception>()),
    );
    expect(controller.databasePath, path);
    expect(controller.isRecoveredWorkspace, isFalse);
    expect(controller.accounts.single.balanceMinor, 100000);
    expect(vault.values.length, keyCount);
    expect(
      await File('${directory.path}/preferences.json').readAsString(),
      preferences,
    );
  });

  test(
    'exports honor active search and old CSV previews cannot cross workspaces',
    () async {
      final account = controller.accounts.single.id;
      for (final payee in ['Coffee', 'Grocer']) {
        await controller.addEntry(
          accountId: account,
          occurredOn: _today,
          payee: payee,
          category: 'Food',
          kind: FlowKind.expense,
          amountMinor: -100,
        );
      }
      await controller.setSearch('Coffee');
      final exported = utf8.decode(await controller.exportCsv());
      expect(exported, contains('Coffee'));
      expect(exported, isNot(contains('Grocer')));
      final document = await controller.inspectCsv(
        _csv('2026-12-04,New statement row,-1.00\n'),
      );
      final preview = await controller.previewCsvImport(
        document,
        accountId: account,
        mapping: _mapping,
      );
      await controller.switchDataMode(true);
      final sampleNet = controller.netWorth.netMinor;
      await expectLater(
        controller.commitCsvImport(preview.id, selectedRows: {2}),
        throwsStateError,
      );
      expect(controller.netWorth.netMinor, sampleNet);
      await controller.switchDataMode(false);
      expect(controller.accounts.single.balanceMinor, 99800);
    },
  );

  test(
    'closing during an atomic import waits for its committed data',
    () async {
      final account = controller.accounts.single.id;
      final document = await controller.inspectCsv(
        _csv(List.generate(500, (i) => '2026-12-04,Store $i,-1.01').join('\n')),
      );
      final preview = await controller.previewCsvImport(
        document,
        accountId: account,
        mapping: _mapping,
      );
      final save = controller.commitCsvImport(
        preview.id,
        selectedRows: preview.rows.map((r) => r.recordNumber).toSet(),
      );
      await controller.close();
      expect((await save).inserted, 500);
      controller.dispose();
      controller = await AppController.open(
        directory: directory.path,
        demo: false,
        now: _today,
        vault: vault,
      );
      expect(controller.accounts.single.balanceMinor, 49500);
      expect(controller.report.expenseMinor, 50500);
    },
  );
}
