import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/insight_models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late FinanceRepository repo;
  late String path, checking, card;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-insights-');
    path = '${directory.path}${Platform.pathSeparator}fixture.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    await repo.addAccount(
      name: 'Checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
    await repo.addAccount(
      name: 'Card',
      institution: '',
      kind: AccountKind.creditCard,
      openingBalanceMinor: -25000,
    );
    final accounts = await repo.getAccounts();
    checking = accounts.singleWhere((a) => a.kind == AccountKind.checking).id;
    card = accounts.singleWhere((a) => a.kind == AccountKind.creditCard).id;
  });
  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });
  Future<void> add(
    DateTime date,
    int amount, {
    String payee = 'Shop',
    String category = 'Shopping',
    FlowKind kind = FlowKind.expense,
    bool pending = false,
  }) => repo.addEntry(
    accountId: checking,
    occurredOn: date,
    payee: payee,
    category: category,
    kind: kind,
    amountMinor: amount,
    isPending: pending,
  );

  test('actual daily snapshots preserve previous values and gaps independently of filters', () async {
    await repo.captureNetWorthSnapshot(DateTime(2026, 6, 1, 9));
    await repo.updateAccountBalance(checking, 80000);
    await repo.captureNetWorthSnapshot(DateTime(2026, 6, 1, 12));
    await repo.captureNetWorthSnapshot(
      DateTime(2026, 6, 1, 10),
    ); // older caller cannot replace latest
    await repo.updateAccountBalance(card, -30000);
    await repo.captureNetWorthSnapshot(DateTime(2026, 6, 4, 9));
    final insights = await repo.loadInsights(
      DateRange(
        start: DateTime(2026, 6, 4),
        endExclusive: DateTime(2026, 6, 5),
      ),
      now: DateTime(2026, 6, 4, 10),
      accountId: card,
    );
    expect(insights.snapshots.map((s) => s.day), [
      DateTime(2026, 6, 1),
      DateTime(2026, 6, 4),
    ]);
    expect(insights.snapshots.map((s) => s.netMinor), [55000, 50000]);
    expect(
      insights.snapshots.first.capturedAt,
      DateTime(2026, 6, 1, 12).toUtc(),
    );
    expect(insights.snapshots.every((s) => s.accountCount == 2), isTrue);
    expect(
      insights.comparison.current.netMinor,
      0,
      reason: 'Valuation is not income or spending',
    );
    final raw = sqlite3.open(path);
    expect(
      raw
          .select('SELECT COUNT(*) AS n FROM insight_snapshot_accounts')
          .single['n'],
      4,
    );
    raw.close();
  });

  test('comparison and groups reconcile refunds, reversals, exclusions, and exact drilldown', () async {
    await add(
      DateTime(2026, 5, 1),
      50000,
      kind: FlowKind.income,
      payee: 'Employer',
      category: 'Salary',
    );
    await add(DateTime(2026, 5, 2), -10000);
    await add(DateTime(2026, 5, 3), 2000, payee: ' shop ');
    await add(
      DateTime(2026, 5, 3),
      -5000,
      kind: FlowKind.income,
      payee: 'Employer',
      category: 'Salary',
    );
    await add(DateTime(2026, 5, 3), -999999, pending: true);
    await add(DateTime(2026, 4, 28), -3000);
    await repo.addTransfer(
      fromAccountId: checking,
      toAccountId: card,
      occurredOn: DateTime(2026, 5, 2),
      amountMinor: 7000,
    );
    final range = DateRange(
      start: DateTime(2026, 5, 1),
      endExclusive: DateTime(2026, 5, 4),
    );
    final result = await repo.loadInsights(
      range,
      now: DateTime(2026, 5, 3, 12),
    );
    expect(result.comparison.current.incomeMinor, 45000);
    expect(result.comparison.current.expenseMinor, 8000);
    expect(result.comparison.current.pendingCount, 1);
    expect(result.comparison.previous!.expenseMinor, 3000);
    expect(result.categories.fold<int>(0, (s, g) => s + g.netMinor), 37000);
    expect(result.merchants.fold<int>(0, (s, g) => s + g.netMinor), 37000);
    final shop = result.merchants.singleWhere((g) => g.value == 'shop');
    expect(shop.count, 2);
    final details = await repo.insightTransactions(
      range,
      dimension: InsightDimension.merchant,
      value: shop.value,
      limit: 1,
    );
    expect(details.rows.single.includedAmountMinor, 2000);
    expect(details.hasMore, isTrue);
    final next = await repo.insightTransactions(
      range,
      dimension: InsightDimension.merchant,
      value: shop.value,
      limit: 1,
      offset: 1,
    );
    expect(next.rows.single.includedAmountMinor, -10000);
    expect(next.hasMore, isFalse);
    expect(
      (await repo.insightTransactions(
        range,
        dimension: InsightDimension.merchant,
        value: "' OR 1=1 --",
      )).rows,
      isEmpty,
    );
  });

  test(
    'bank snapshot uses authoritative balance and records stale retrieval',
    () async {
      final retrieved = DateTime(2026, 6, 1, 12).toUtc();
      final bank = BankAccountSnapshot(
        id: 'synthetic',
        name: 'Linked savings',
        institution: 'Fixture bank',
        currency: 'USD',
        kind: AccountKind.savings,
        balanceMinor: 70000,
        balanceAt: retrieved,
        transactions: [
          BankTransactionSnapshot(
            id: 'partial-history',
            occurredOn: DateTime(2026, 6, 1),
            amountMinor: 1000,
            description: 'Deposit',
          ),
        ],
      );
      await repo.saveBankConnectionSelection(
        'fixture-item',
        accountKeys: {bank.accountKey},
      );
      await repo.importBankSnapshot(
        BankSyncBatch(
          connectionId: 'fixture-item',
          accounts: [bank],
          requestedFrom: DateTime(2026, 1, 1),
          requestedTo: DateTime(2026, 6, 2),
          fetchedAt: retrieved,
        ),
      );
      await repo.updateAccountBalance(checking, -1000);
      await repo.updateAccountBalance(card, 5000);
      await repo.captureNetWorthSnapshot(DateTime(2026, 6, 5));
      final result = await repo.loadInsights(
        DateRange(),
        now: DateTime(2026, 6, 5),
      );
      expect(result.snapshots.single.assetsMinor, 75000);
      expect(result.snapshots.single.debtsMinor, 1000);
      expect(result.snapshots.single.netMinor, 74000);
      expect(result.snapshots.single.staleBankCount, 1);
      expect(result.snapshots.single.oldestBankBalanceAt, retrieved);
      expect(result.comparison.previous, isNull);
    },
  );

  test('category drilldown includes split allocation only while merchant keeps whole purchase', () async {
    await add(DateTime(2026, 6, 1), -10000, payee: 'Department store');
    final parent = (await repo.transactions(DateRange())).entries.single;
    await repo.setTransactionSplits(parent.id, const [
      TransactionSplit(category: 'Groceries', amountMinor: -3000),
      TransactionSplit(category: 'Household', amountMinor: -2000),
      TransactionSplit(category: 'Groceries', amountMinor: -5000),
    ]);
    final result = await repo.loadInsights(
      DateRange(),
      now: DateTime(2026, 6, 2),
    );
    expect(result.comparison.current.expenseMinor, 10000);
    expect(
      result.categories.singleWhere((g) => g.value == 'Groceries').expenseMinor,
      8000,
    );
    expect(
      result.categories.singleWhere((g) => g.value == 'Groceries').count,
      1,
    );
    expect(result.merchants.single.expenseMinor, 10000);
    final detail = await repo.insightTransactions(
      DateRange(),
      dimension: InsightDimension.category,
      value: 'Groceries',
    );
    expect(detail.rows.single.includedAmountMinor, -8000);
    expect(detail.rows.single.entry.amountMinor, -10000);
    expect(detail.rows.single.entry.splitCount, 3);
    expect(
      (await repo.getAccounts())
          .singleWhere((a) => a.id == checking)
          .balanceMinor,
      90000,
    );
  });
}
