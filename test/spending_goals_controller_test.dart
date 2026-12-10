import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_vault.dart';

void main() {
  late Directory directory;
  late AppController controller;
  late TestVault vault;
  final today = DateTime(2025, 6, 15);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-goals-controller-',
    );
    vault = TestVault();
    controller = await AppController.open(
      directory: directory.path,
      now: today,
      demo: false,
      vault: vault,
    );
  });

  tearDown(() async {
    await controller.close();
    controller.dispose();
    await directory.delete(recursive: true);
  });

  test('goals refresh after financial edits and stay independent of report filters', () async {
    expect(controller.spendingGoals, isNotNull);
    await controller.addAccount(
      name: 'Checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
    final checking = controller.accounts.single.id;
    await controller.addAccount(
      name: 'Card',
      institution: '',
      kind: AccountKind.creditCard,
      openingBalanceMinor: 0,
    );
    final card = controller.accounts.singleWhere((a) => a.name == 'Card').id;
    await controller.saveSpendingGoal('Groceries', 50000);
    await controller.addEntry(
      accountId: checking,
      occurredOn: today,
      payee: 'Market',
      category: 'Groceries',
      kind: FlowKind.expense,
      amountMinor: -12345,
    );
    final id = controller.entries.single.id;
    expect(controller.spendingGoals!.goals.single.spentMinor, 12345);
    final cached = controller.spendingGoals;
    await controller.setPeriod(ReportPeriod.thisYear);
    await controller.setAccount(card);
    await controller.setSearch('No matching record');
    expect(controller.entries, isEmpty);
    expect(controller.report.expenseMinor, 0);
    expect(controller.spendingGoals, same(cached));
    expect(controller.spendingGoals!.monthStart, DateTime(2025, 6));
    await controller.setTransactionSplits(id, const [
      TransactionSplit(category: 'Groceries', amountMinor: -10000),
      TransactionSplit(category: 'Dining', amountMinor: -2345),
    ]);
    expect(controller.spendingGoals!.goals.single.spentMinor, 10000);
    await controller.saveSpendingGoal('Groceries', 25000);
    expect(controller.spendingGoals!.goals.single.limitMinor, 25000);
    await controller.deleteSpendingGoal('Groceries');
    expect(controller.spendingGoals!.goals, isEmpty);
    expect(controller.spendingGoalsLoading, isFalse);
    expect(controller.spendingGoalsError, isNull);
  });

  test('workspace switches and in-flight goal reads never mix sample and personal limits', () async {
    await controller.saveSpendingGoal('Groceries', 54321);
    final priorRead = controller.loadSpendingGoals();
    await controller.switchDataMode(true);
    await priorRead;
    expect(controller.spendingGoals!.goals, isEmpty);
    await controller.saveSpendingGoal('Dining', 10000);
    await controller.switchDataMode(false);
    expect(controller.spendingGoals!.goals.single.category, 'Groceries');
    expect(controller.spendingGoals!.goals.single.limitMinor, 54321);
    await controller.close();
    controller.dispose();
    controller = await AppController.open(
      directory: directory.path,
      now: today,
      vault: vault,
    );
    expect(controller.isDemo, isFalse);
    expect(controller.spendingGoals!.goals.single.category, 'Groceries');
    expect(controller.spendingGoals!.goals.single.limitMinor, 54321);
  });
}
