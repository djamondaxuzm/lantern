import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/csv_profile.dart';
import 'package:cashflow/domain/insight_models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_vault.dart';

void main() {
  late Directory dir;
  late AppController c;
  late TestVault vault;
  final today = DateTime(2026, 12, 5);
  const password = 'a synthetic lantern backup passphrase';
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lantern-integrated-v6-');
    vault = TestVault();
    c = await AppController.open(
      directory: dir.path,
      demo: false,
      now: today,
      vault: vault,
    );
    await c.addAccount(
      name: 'Checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
  });
  tearDown(() async {
    await c.close();
    c.dispose();
    await dir.delete(recursive: true);
  });

  test('reviewed transfers, splits, statement verification and undo preserve balances', () async {
    final checking = c.accounts.single.id;
    await c.addAccount(
      name: 'Savings',
      institution: '',
      kind: AccountKind.savings,
      openingBalanceMinor: 0,
    );
    final savings = c.accounts.singleWhere((a) => a.name == 'Savings').id;
    await c.addEntry(
      accountId: checking,
      occurredOn: today,
      payee: 'Move to savings',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -20000,
    );
    await c.addEntry(
      accountId: savings,
      occurredOn: today,
      payee: 'From checking',
      category: 'Other',
      kind: FlowKind.income,
      amountMinor: 20000,
    );
    final outgoing = c.entries.singleWhere((e) => e.amountMinor == -20000);
    final incoming = c.entries.singleWhere((e) => e.amountMinor == 20000);
    expect(
      (await c.transferCandidates(outgoing.id)).single.entry.id,
      incoming.id,
    );
    final preview = await c.previewTransferMatch(outgoing.id, incoming.id);
    expect(
      c.report.incomeMinor,
      20000,
      reason: 'A preview cannot change classifications.',
    );
    await c.confirmTransferMatch(preview.id);
    expect(c.report.incomeMinor, 0);
    expect(c.report.expenseMinor, 0);
    expect(c.netWorth.netMinor, 100000);
    final match = (await c.listTransferMatches()).single;
    expect(match.isCurrent, isTrue);
    await c.unmatchTransfer(match.id);
    expect(c.report.incomeMinor, 20000);
    expect(c.report.expenseMinor, 20000);
    expect(c.netWorth.netMinor, 100000);

    await c.addEntry(
      accountId: checking,
      occurredOn: today,
      payee: 'Warehouse purchase',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -12000,
    );
    final purchase = c.entries.singleWhere(
      (e) => e.payee == 'Warehouse purchase',
    );
    await c.setTransactionSplits(purchase.id, const [
      TransactionSplit(category: 'Groceries', amountMinor: -7000),
      TransactionSplit(category: 'Household', amountMinor: -5000),
    ]);
    expect(c.netWorth.netMinor, 88000);
    await c.loadInsights();
    expect(c.insightsError, isNull);
    expect(
      c.insights!.categories
          .singleWhere((g) => g.label == 'Groceries')
          .expenseMinor,
      7000,
    );
    final details = await c.insightTransactions(
      dimension: InsightDimension.category,
      value: 'Groceries',
      range: DateRange(),
      accountId: null,
    );
    expect(details.rows.single.entry.amountMinor, -12000);
    expect(details.rows.single.includedAmountMinor, -7000);
    expect(c.insights!.snapshots.last.netMinor, 88000);
    final statement = await c.previewReconciliation(
      accountId: checking,
      startOn: DateTime(2026, 12),
      asOf: today,
      openingBalanceMinor: 100000,
      statementBalanceMinor: 68000,
    );
    expect(statement.differenceMinor, 0);
    await c.saveReconciliation(statement.id);
    expect((await c.listReconciliations()).single.isCurrent, isTrue);
    await c.deleteEntry(purchase.id);
    expect((await c.listReconciliations()).single.isCurrent, isFalse);
    expect(c.netWorth.netMinor, 100000);
    final deletion = (await c.listChangeHistory()).firstWhere(
      (h) => h.action == 'manualDelete',
    );
    expect(await c.undoChange(deletion.id), 1);
    expect(c.netWorth.netMinor, 88000);
    expect((await c.getTransactionSplits(purchase.id)).splits, hasLength(2));
  });

  test('saved mapping, import undo receipts, history and snapshots survive a portable restore', () async {
    const mapping = CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      amountColumn: 2,
      dateFormat: CsvDateFormat.iso,
    );
    await c.saveCsvProfile(
      CsvMappingProfile.capture(
        name: 'My bank',
        delimiter: ',',
        headers: ['Date', 'Description', 'Amount'],
        mapping: mapping,
      ),
    );
    final csv = Uint8List.fromList(
      utf8.encode('Date,Description,Amount\n2026-12-05,Local market,-12.34\n'),
    );
    final document = await c.inspectCsv(csv);
    final preview = await c.previewCsvImport(
      document,
      accountId: c.accounts.single.id,
      mapping: mapping,
    );
    // CSV record numbers include the header; select the actual preview row.
    await c.commitCsvImport(
      preview.id,
      selectedRows: {preview.rows.single.recordNumber},
    );
    final importEvent = (await c.listChangeHistory()).firstWhere(
      (e) => e.action == 'csvImport',
    );
    expect(await c.undoChange(importEvent.id), 1);
    expect(c.netWorth.netMinor, 100000);
    final bytes = await c.exportBackup(password);
    await c.restoreBackup(bytes, password);
    expect(c.isRecoveredWorkspace, isTrue);
    expect((await c.listCsvProfiles()).single.name, 'My bank');
    expect(
      (await c.listChangeHistory())
          .singleWhere((h) => h.id == importEvent.id)
          .undoneAt,
      isNotNull,
    );
    final restored = await c.inspectCsv(csv);
    final replay = await c.previewCsvImport(
      restored,
      accountId: c.accounts.single.id,
      mapping: mapping,
    );
    expect(replay.replayCount, 1);
    await c.loadInsights();
    expect(c.insights!.snapshots.last.netMinor, 100000);
    expect(
      (await c.automaticBackups.status()).enabled,
      isFalse,
      reason: 'Recovered copies cannot inherit another workspace backup credentials.',
    );
  });

  test('automatic backups belong to their workspace and close waits for financial maintenance', () async {
    final output = await Directory('${dir.path}/backups').create();
    final service = c.automaticBackups;
    await service.configure(folder: output.path, passphrase: password, keep: 3);
    await c.addEntry(
      accountId: c.accounts.single.id,
      occurredOn: today,
      payee: 'Verified backup entry',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -123,
    );
    expect(c.automaticBackupError, isNull);
    final backups = await output
        .list()
        .where((e) => e.path.endsWith('.lantern-backup'))
        .toList();
    expect(backups, hasLength(1));
    expect(
      (await FinanceRepository.inspectBackup(
        backups.single.path,
        password,
      )).transactionCount,
      1,
    );
    await c.switchDataMode(true);
    expect(identical(c.automaticBackups, service), isFalse);
    expect((await c.automaticBackups.status()).enabled, isFalse);
    await c.switchDataMode(false);
    expect((await c.automaticBackups.status()).enabled, isTrue);
    expect(c.entries.single.payee, 'Verified backup entry');
    final write = c.addEntry(
      accountId: c.accounts.single.id,
      occurredOn: today,
      payee: 'Closing write',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -100,
    );
    await c.close();
    await write;
    c.dispose();
    c = await AppController.open(
      directory: dir.path,
      demo: false,
      now: today,
      vault: vault,
    );
    expect(c.entries.any((e) => e.payee == 'Closing write'), isTrue);
    expect(c.accounts.single.balanceMinor, 99777);
  });

  test('a superseding search cannot cancel a saved change’s snapshot or due backup', () async {
    final output = await Directory('${dir.path}/backups').create();
    await c.automaticBackups.configure(
      folder: output.path,
      passphrase: password,
    );
    var superseded = false;
    Future<void>? search;
    void listener() {
      if (c.saving && c.loading && !superseded) {
        superseded = true;
        search = c.setSearch('New purchase');
      }
    }

    c.addListener(listener);
    try {
      await c.addEntry(
        accountId: c.accounts.single.id,
        occurredOn: today,
        payee: 'New purchase',
        category: 'Other',
        kind: FlowKind.expense,
        amountMinor: -1000,
      );
      await search;
    } finally {
      c.removeListener(listener);
    }
    expect(superseded, isTrue);
    expect(c.automaticBackupError, isNull);
    final backups = await output
        .list()
        .where((f) => f.path.endsWith('.lantern-backup'))
        .toList();
    expect(backups, hasLength(1));
    expect(
      (await FinanceRepository.inspectBackup(
        backups.single.path,
        password,
      )).transactionCount,
      1,
    );
    await c.loadInsights();
    expect(c.insights!.snapshots.last.netMinor, 99000);
    expect(c.entries.single.payee, 'New purchase');
  });
}
