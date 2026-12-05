import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_vault.dart';

void main() {
  late Directory directory;
  late AppController controller;
  late TestVault vault;
  final today = DateTime(2026, 12, 4);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cashflow-controller-');
    vault = TestVault();
    controller = await AppController.open(
      directory: directory.path,
      now: today,
      vault: vault,
    );
  });

  tearDown(() async {
    await controller.close();
    controller.dispose();
    await directory.delete(recursive: true);
  });

  test('sample and personal records stay separate and selected mode survives reopen', () async {
    expect(controller.isDemo, isTrue);
    final sampleAccounts = controller.accounts.length;
    expect(sampleAccounts, greaterThan(0));
    await controller.switchDataMode(false);
    expect(controller.accounts, isEmpty);
    await controller.addAccount(
      name: 'My checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 10000,
    );
    await controller.addEntry(
      accountId: controller.accounts.single.id,
      occurredOn: today,
      payee: 'Lunch',
      category: 'Food',
      kind: FlowKind.expense,
      amountMinor: -1250,
    );
    await controller.switchDataMode(true);
    expect(controller.accounts.length, sampleAccounts);
    expect(controller.accounts.any((a) => a.name == 'My checking'), isFalse);
    await controller.switchDataMode(false);
    expect(controller.accounts.single.balanceMinor, 8750);
    await controller.close();
    controller.dispose();
    controller = await AppController.open(
      directory: directory.path,
      now: today,
      vault: vault,
    );
    expect(controller.isDemo, isFalse);
    expect(controller.accounts.single.name, 'My checking');
    expect(controller.report.expenseMinor, 1250);
  });

  test(
    'rapid filter queries cannot overwrite the most recent selection',
    () async {
      await controller.switchDataMode(false);
      await controller.addAccount(
        name: 'Account',
        institution: '',
        kind: AccountKind.cash,
        openingBalanceMinor: 0,
      );
      final id = controller.accounts.single.id;
      await controller.addEntry(
        accountId: id,
        occurredOn: today,
        payee: 'Today',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -100,
      );
      await controller.addEntry(
        accountId: id,
        occurredOn: DateTime(2026, 1, 2),
        payee: 'Earlier',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -200,
      );
      await Future.wait([
        controller.setPeriod(ReportPeriod.thisYear),
        controller.setSearch('Earlier'),
        controller.setPeriod(ReportPeriod.thisMonth),
        controller.setSearch('Today'),
      ]);
      expect(controller.period, ReportPeriod.thisMonth);
      expect(controller.search, 'Today');
      expect(controller.entries.single.payee, 'Today');
      expect(controller.report.expenseMinor, 100);
      expect(controller.loading, isFalse);
    },
  );

  test('closing during a mode switch releases both database workers', () async {
    final switching = controller.switchDataMode(false);
    final checked = expectLater(switching, throwsStateError);
    await controller.close();
    await checked;
    // Windows refuses deleting an open SQLite file: teardown verifies handles
    // were released, in addition to awaiting both asynchronous operations.
  });
}
