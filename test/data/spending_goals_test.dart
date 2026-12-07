import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/budget_models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late String path, checking, card;
  late FinanceRepository repo;
  final now = DateTime(2025, 6, 15, 23, 59);
  var sequence = 0;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-goals-test-');
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    for (final kind in [AccountKind.checking, AccountKind.creditCard]) {
      await repo.addAccount(
        name: kind.name,
        institution: '',
        kind: kind,
        openingBalanceMinor: 0,
      );
    }
    final accounts = await repo.getAccounts();
    checking = accounts.singleWhere((a) => a.kind == AccountKind.checking).id;
    card = accounts.singleWhere((a) => a.kind == AccountKind.creditCard).id;
    sequence = 0;
  });

  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  Future<String> add(
    int amount, {
    String category = 'Groceries',
    DateTime? on,
    FlowKind kind = FlowKind.expense,
    bool pending = false,
    String? account,
  }) async {
    final payee = 'Fixture ${sequence++}';
    await repo.addEntry(
      accountId: account ?? checking,
      occurredOn: on ?? DateTime(2025, 6, 15),
      payee: payee,
      category: category,
      kind: kind,
      amountMinor: amount,
      isPending: pending,
    );
    return (await repo.transactions(
      DateRange(),
      limit: 500,
    )).entries.singleWhere((entry) => entry.payee == payee).id;
  }

  test('monthly spending reconciles refunds, splits, accounts and exclusions through today', () async {
    await repo.saveSpendingGoal(category: 'Groceries', limitMinor: 10000);
    await repo.saveSpendingGoal(category: 'Dining', limitMinor: 4000);
    await add(-10000, on: DateTime(2025, 6, 1));
    await add(2000);
    await add(-3000, account: card);
    final split = await add(-5000, category: 'Unsplit parent');
    await repo.setTransactionSplits(split, const [
      TransactionSplit(category: 'Groceries', amountMinor: -1500),
      TransactionSplit(category: 'Dining', amountMinor: -3500),
    ]);
    await add(-5000, on: DateTime(2025, 5, 31));
    await add(-99999, on: DateTime(2025, 6, 16));
    await add(-88888, on: DateTime(2025, 7, 1));
    await add(-123, pending: true);
    final review = await add(-456);
    final raw = sqlite3.open(path);
    raw.execute(
      'INSERT INTO integrity_flags(ledger_id,code,reason) VALUES(?,?,?)',
      [review, 'fixture', 'Synthetic review flag'],
    );
    raw.close();
    await add(70000, kind: FlowKind.income);
    await repo.addTransfer(
      fromAccountId: checking,
      toAccountId: card,
      occurredOn: DateTime(2025, 6, 10),
      amountMinor: 1000,
    );

    final summary = await repo.loadSpendingGoals(now);
    final goals = {for (final goal in summary.goals) goal.category: goal};
    expect(goals['Groceries']!.spentMinor, 12500);
    expect(goals['Dining']!.spentMinor, 3500);
    expect(goals['Groceries']!.overMinor, 2500);
    expect(goals['Groceries']!.progress, 1);
    expect(goals['Dining']!.remainingMinor, 500);
    expect(summary.monthStart, DateTime(2025, 6));
    expect(summary.monthEndExclusive, DateTime(2025, 7));
    expect(summary.throughDate, DateTime(2025, 6, 15));
    expect(summary.pendingCount, 1);
    expect(summary.reviewCount, 1);
    final report = await repo.report(
      DateRange(start: DateTime(2025, 6), endExclusive: DateTime(2025, 6, 16)),
    );
    expect(
      summary.goals.fold<int>(0, (sum, goal) => sum + goal.spentMinor),
      report.expenseMinor,
    );
  });

  test(
    'manual category corrections update goals without changing their amounts',
    () async {
      await repo.saveSpendingGoal(category: 'Groceries', limitMinor: 10000);
      await repo.saveSpendingGoal(category: 'Shopping', limitMinor: 5000);
      final id = await add(-1234);
      await repo.updateEntry(
        id,
        accountId: checking,
        occurredOn: DateTime(2025, 6, 15),
        payee: 'Corrected shop',
        category: 'Shopping',
        kind: FlowKind.expense,
        amountMinor: -1234,
      );
      final summary = await repo.loadSpendingGoals(now);
      expect(
        summary.goals.singleWhere((g) => g.category == 'Groceries').spentMinor,
        0,
      );
      expect(
        summary.goals.singleWhere((g) => g.category == 'Shopping').spentMinor,
        1234,
      );
      expect(
        (await repo.transactions(DateRange())).entries.single.categoryLocked,
        isTrue,
      );
    },
  );

  test('net refunds stay negative and limits repeat into the next month without carryover', () async {
    await repo.saveSpendingGoal(category: 'Groceries', limitMinor: 10000);
    await add(2000);
    final SpendingGoalProgress goal = (await repo.loadSpendingGoals(now))
        .goals
        .single;
    expect(goal.spentMinor, -2000);
    expect(goal.remainingMinor, 12000);
    expect(goal.progress, 0);
    expect(goal.overMinor, 0);
    final next = (await repo.loadSpendingGoals(DateTime(2025, 7, 1)))
        .goals
        .single;
    expect(next.limitMinor, 10000);
    expect(next.spentMinor, 0);
    expect(next.remainingMinor, 10000);
  });

  test(
    'limits persist and edits or removal never modify financial records',
    () async {
      await add(-321, category: 'My existing category');
      final before = (await repo.transactions(DateRange())).entries.single;
      final beforeAccounts = {
        for (final a in await repo.getAccounts()) a.id: a.balanceMinor,
      };
      await repo.saveSpendingGoal(
        category: '  My existing category  ',
        limitMinor: 23456,
      );
      expect(
        (await repo.loadSpendingGoals(now)).availableCategories,
        contains('My existing category'),
      );
      await repo.saveSpendingGoal(
        category: 'My existing category',
        limitMinor: 34567,
      );
      await repo.close();
      repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
      expect(
        (await repo.loadSpendingGoals(now)).goals.single.limitMinor,
        34567,
      );
      await repo.deleteSpendingGoal('My existing category');
      await repo.deleteSpendingGoal('My existing category');
      expect((await repo.loadSpendingGoals(now)).goals, isEmpty);
      final after = (await repo.transactions(DateRange())).entries.single;
      expect(after.id, before.id);
      expect(after.amountMinor, before.amountMinor);
      expect(after.category, before.category);
      expect({
        for (final a in await repo.getAccounts()) a.id: a.balanceMinor,
      }, beforeAccounts);
      for (final value in [0, -1, maxMoneyMinor + 1]) {
        await expectLater(
          repo.saveSpendingGoal(category: 'Groceries', limitMinor: value),
          throwsStateError,
        );
      }
      for (final category in ['', ' ' * 3, 'x' * 81, 'bad\u0000category']) {
        await expectLater(
          repo.saveSpendingGoal(category: category, limitMinor: 1),
          throwsStateError,
        );
      }
      expect((await repo.loadSpendingGoals(now)).goals, isEmpty);
    },
  );

  test(
    'v6 migration adds goals while preserving ledger and custom objects',
    () async {
      await add(-321);
      await repo.close();
      final raw = sqlite3.open(path);
      makeVersion6Fixture(raw);
      raw.execute(
        'CREATE TABLE fixture_custom(value TEXT); INSERT INTO fixture_custom VALUES(\'keep\')',
      );
      raw.close();
      repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
      expect((await repo.loadSpendingGoals(now)).goals, isEmpty);
      expect(
        (await repo.transactions(DateRange())).entries.single.amountMinor,
        -321,
      );
      final verified = sqlite3.open(path);
      expect(
        verified.select('PRAGMA user_version').single['user_version'],
        currentFinanceSchemaVersion,
      );
      expect(
        verified.select('SELECT value FROM fixture_custom').single['value'],
        'keep',
      );
      verified.close();
    },
  );

  test('migration refuses a reserved-name collision without changing the v6 database', () async {
    await add(-321);
    await repo.close();
    final raw = sqlite3.open(path);
    makeVersion6Fixture(raw);
    raw.execute(
      'CREATE VIEW spending_goals AS SELECT category,amount_minor AS limit_minor FROM ledger',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    final verified = sqlite3.open(path);
    expect(verified.select('PRAGMA user_version').single['user_version'], 6);
    expect(
      verified.select('SELECT amount_minor FROM ledger').single['amount_minor'],
      -321,
    );
    expect(
      verified
          .select("SELECT type FROM sqlite_master WHERE name='spending_goals'")
          .single['type'],
      'view',
    );
    verified.close();
  });

  test('altered goal constraints are rejected instead of adopted', () async {
    await add(-321);
    await repo.close();
    final raw = sqlite3.open(path);
    raw.execute(
      'DROP TABLE spending_goals; CREATE TABLE spending_goals(category TEXT PRIMARY KEY,limit_minor INTEGER)',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    final verified = sqlite3.open(path);
    expect(
      verified.select('SELECT amount_minor FROM ledger').single['amount_minor'],
      -321,
    );
    verified.close();
  });
}
