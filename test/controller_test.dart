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
  late DateTime currentNow;

  setUp(() async {
    currentNow = today;
    directory = await Directory.systemTemp.createTemp('cashflow-controller-');
    vault = TestVault();
    controller = await AppController.open(
      directory: directory.path,
      clock: () => currentNow,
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

  test('search preserves overview, goals and insights while replacing only entries', () async {
    controller.retainInsights();
    await controller.loadInsights();
    final accounts = controller.accounts;
    final report = controller.report;
    final goals = controller.spendingGoals;
    final insights = controller.insights;
    final wanted = controller.entries.first.payee;
    await controller.setSearch(wanted);
    expect(controller.entries, isNotEmpty);
    expect(
      controller.entries.every(
        (entry) =>
            entry.payee.toLowerCase().contains(wanted.toLowerCase()) ||
            entry.category.toLowerCase().contains(wanted.toLowerCase()) ||
            entry.note.toLowerCase().contains(wanted.toLowerCase()),
      ),
      isTrue,
    );
    expect(identical(controller.accounts, accounts), isTrue);
    expect(identical(controller.report, report), isTrue);
    expect(identical(controller.spendingGoals, goals), isTrue);
    expect(identical(controller.insights, insights), isTrue);
    expect(controller.searching, isFalse);
    expect(controller.loading, isFalse);
    expect(controller.error, isNull);
    controller.releaseInsights();
  });

  test(
    'a slower full refresh cannot replace a newer transaction search',
    () async {
      final wanted = controller.entries.first.payee;
      final total = controller.report.expenseMinor;
      final oldRefresh = controller.refresh(captureSnapshot: true);
      final newerSearch = controller.setSearch(wanted);
      await Future.wait([oldRefresh, newerSearch]);
      expect(controller.search, wanted);
      expect(controller.entries, isNotEmpty);
      expect(
        controller.entries.every(
          (entry) =>
              entry.payee.toLowerCase().contains(wanted.toLowerCase()) ||
              entry.category.toLowerCase().contains(wanted.toLowerCase()) ||
              entry.note.toLowerCase().contains(wanted.toLowerCase()),
        ),
        isTrue,
      );
      expect(controller.report.expenseMinor, total);
      expect(controller.searching, isFalse);
      expect(controller.loading, isFalse);
    },
  );

  test('an old next page cannot append entries after a new search', () async {
    await controller.switchDataMode(false);
    await controller.addAccount(
      name: 'Checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
    final id = controller.accounts.single.id;
    for (var index = 0; index < 55; index++) {
      await controller.addEntry(
        accountId: id,
        occurredOn: index < 50 ? DateTime(2026, 11, 5) : today,
        payee: 'Purchase ' + index.toString(),
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -100,
      );
    }
    expect(controller.entries.length, 50);
    expect(controller.hasMore, isTrue);
    final oldPage = controller.loadMore();
    final search = controller.setSearch('Purchase 54');
    await Future.wait([oldPage, search]);
    expect(controller.entries.single.payee, 'Purchase 54');
    expect(controller.hasMore, isFalse);
    expect(controller.loadingMore, isFalse);
    expect(controller.searching, isFalse);
    expect(controller.report.expenseMinor, 5500);
    await controller.setSearch('');
    expect(controller.entries.length, 50);
    await controller.loadMore();
    expect(controller.entries.length, 55);
    expect(controller.entries.map((entry) => entry.id).toSet().length, 55);
    expect(controller.hasMore, isFalse);
    await controller.setSearch('Purchase');
    expect(controller.entries.length, 50);
    expect(controller.hasMore, isTrue);
    currentNow = DateTime(2026, 12, 5);
    await controller.loadMore();
    expect(controller.entries.length, 5);
    expect(
      controller.entries.every((entry) => entry.occurredOn == today),
      isTrue,
    );
    expect(controller.report.expenseMinor, 500);
    expect(controller.hasMore, isFalse);
  });

  test(
    'switching workspace discards an in-flight transaction search',
    () async {
      final oldSearch = controller.setSearch(controller.entries.first.payee);
      await controller.switchDataMode(false);
      await oldSearch;
      expect(controller.isDemo, isFalse);
      expect(controller.entries, isEmpty);
      expect(controller.accounts, isEmpty);
      expect(controller.searching, isFalse);
      expect(controller.report.expenseMinor, 0);
    },
  );

  test(
    'search after midnight refreshes date-dependent overview and goals',
    () async {
      await controller.switchDataMode(false);
      await controller.addAccount(
        name: 'Cash',
        institution: '',
        kind: AccountKind.cash,
        openingBalanceMinor: 0,
      );
      final id = controller.accounts.single.id;
      await controller.addEntry(
        accountId: id,
        occurredOn: DateTime(2026, 11, 5),
        payee: 'Old boundary',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -200,
      );
      await controller.addEntry(
        accountId: id,
        occurredOn: today,
        payee: 'Recent',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -100,
      );
      expect(controller.report.expenseMinor, 300);
      currentNow = DateTime(2026, 12, 5);
      await controller.setSearch('Recent');
      expect(controller.entries.single.payee, 'Recent');
      expect(controller.report.expenseMinor, 100);
      expect(calendarDate(controller.spendingGoals!.throughDate), currentNow);
      expect(controller.loading, isFalse);
      expect(controller.searching, isFalse);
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
