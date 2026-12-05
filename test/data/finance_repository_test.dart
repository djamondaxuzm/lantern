import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory folder;
  late String path;
  late FinanceRepository repository;
  late DateTime today;
  late DateRange range;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('cashflow-test-');
    path = '${folder.path}${Platform.pathSeparator}test.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    today = calendarDate(DateTime.now());
    range = DateRange.forPeriod(ReportPeriod.allTime, today);
  });

  tearDown(() async {
    await repository.close();
    await folder.delete(recursive: true);
  });

  Future<String> account(
    String name, {
    int opening = 0,
    AccountKind kind = AccountKind.checking,
  }) async {
    await repository.addAccount(
      name: name,
      institution: 'Test institution',
      kind: kind,
      openingBalanceMinor: opening,
    );
    return (await repository.getAccounts())
        .singleWhere((a) => a.name == name)
        .id;
  }

  Future<void> entry(
    String accountId,
    int amount, {
    String payee = 'Test payee',
    String category = 'Groceries',
    FlowKind kind = FlowKind.expense,
    DateTime? date,
    bool pending = false,
  }) => repository.addEntry(
    accountId: accountId,
    occurredOn: date ?? today,
    payee: payee,
    category: category,
    kind: kind,
    amountMinor: amount,
    isPending: pending,
  );

  test('reports reconcile refunds, income reversals, pending charges and transfers', () async {
    final checking = await account('Checking', opening: 100000);
    final card = await account(
      'Card',
      opening: -20000,
      kind: AccountKind.creditCard,
    );
    await entry(checking, 100000, kind: FlowKind.income, category: 'Salary');
    await entry(checking, -10000, kind: FlowKind.income, category: 'Salary');
    await entry(checking, -30000);
    await entry(checking, 5000);
    await entry(checking, -7000, pending: true);
    await repository.addTransfer(
      fromAccountId: checking,
      toAccountId: card,
      occurredOn: today,
      amountMinor: 20000,
    );

    final report = await repository.report(range);
    expect(report.incomeMinor, 90000);
    expect(report.expenseMinor, 25000);
    expect(report.netMinor, 65000);
    expect(report.pendingCount, 1);
    expect(report.transferCount, 1);
    expect(report.daily.single.netMinor, report.netMinor);
    expect(report.categories.single.amountMinor, report.expenseMinor);
    final accounts = await repository.getAccounts();
    expect(accounts.singleWhere((a) => a.id == checking).balanceMinor, 145000);
    expect(accounts.singleWhere((a) => a.id == card).balanceMinor, 0);
    final cardReport = await repository.report(range, accountId: card);
    expect(cardReport.netMinor, 0);
    expect(cardReport.transferCount, 1);

    final transfer = (await repository.transactions(
      range,
      accountId: card,
    )).entries.single;
    await repository.deleteEntry(transfer.id);
    expect((await repository.report(range)).transferCount, 0);
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.id == card)
          .balanceMinor,
      -20000,
    );
    expect((await repository.transactions(range)).entries.length, 5);
  });

  test(
    'last 30 days includes today and its boundary, excludes older transactions',
    () async {
      final checking = await account('Checking');
      final cutoff = DateTime(today.year, today.month, today.day - 29);
      await entry(
        checking,
        -100,
        date: DateTime(cutoff.year, cutoff.month, cutoff.day - 1),
      );
      await entry(checking, -200, date: cutoff);
      await entry(
        checking,
        -300,
        date: DateTime(today.year, today.month, today.day, 23, 59),
      );
      final report = await repository.report(
        DateRange.forPeriod(ReportPeriod.last30Days, today),
      );
      expect(report.expenseMinor, 500);
      expect(report.daily.last.date, today);
      final beforeToday = await repository.report(
        DateRange(endExclusive: today),
      );
      expect(beforeToday.expenseMinor, 300);
      expect((await repository.getAccounts()).single.balanceMinor, -600);
    },
  );

  test('pagination has no missing rows; search treats SQL and wildcard characters as text', () async {
    final checking = await account('Checking');
    for (var i = 0; i < 5; i++) {
      await entry(
        checking,
        -100 - i,
        payee: i == 2 ? "Shop 50%_off 'quoted'" : 'Other $i',
      );
    }
    final first = await repository.transactions(range, limit: 2);
    final second = await repository.transactions(range, limit: 2, offset: 2);
    final third = await repository.transactions(range, limit: 2, offset: 4);
    expect(first.hasMore, isTrue);
    expect(second.hasMore, isTrue);
    expect(third.hasMore, isFalse);
    expect(
      {
        ...first.entries.map((e) => e.id),
        ...second.entries.map((e) => e.id),
        ...third.entries.map((e) => e.id),
      }.length,
      5,
    );
    expect(
      (await repository.transactions(range, search: '%_')).entries.length,
      1,
    );
    expect(
      (await repository.transactions(range, search: "' OR 1=1 --")).entries,
      isEmpty,
    );
    expect(
      (await repository.transactions(range, search: "'quoted'")).entries.length,
      1,
    );
    await expectLater(
      repository.transactions(range, limit: 0),
      throwsStateError,
    );
  });

  test('transfer write rolls back completely if second row fails', () async {
    final checking = await account('Checking', opening: 50000);
    final savings = await account('Savings');
    final external = sqlite3.open(path);
    external.execute('''
      CREATE TRIGGER reject_second_leg BEFORE INSERT ON ledger
      WHEN NEW.account_id = '$savings'
      BEGIN SELECT RAISE(ABORT, 'simulated second-leg failure'); END;
    ''');
    external.close();
    await expectLater(
      repository.addTransfer(
        fromAccountId: checking,
        toAccountId: savings,
        occurredOn: today,
        amountMinor: 1000,
      ),
      throwsStateError,
    );
    expect((await repository.transactions(range)).entries, isEmpty);
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.id == checking)
          .balanceMinor,
      50000,
    );
  });

  test('editing and posting pending entries persists across restart and preserves identity', () async {
    final checking = await account('Checking');
    final savings = await account('Savings');
    await entry(checking, -1234, pending: true);
    final id = (await repository.transactions(range)).entries.single.id;
    await repository.updateEntry(
      id,
      accountId: savings,
      occurredOn: today,
      payee: 'Updated store',
      category: 'Shopping',
      kind: FlowKind.expense,
      amountMinor: -1325,
      note: 'Final posted amount',
    );
    await Future.wait([repository.close(), repository.close()]);
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    final saved = (await repository.transactions(range)).entries.single;
    expect(saved.id, id);
    expect(saved.accountId, savings);
    expect(saved.amountMinor, -1325);
    expect(saved.note, 'Final posted amount');
    expect(saved.isPending, isFalse);
    expect((await repository.report(range)).expenseMinor, 1325);
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.id == checking)
          .balanceMinor,
      0,
    );
  });

  test('invalid updates leave original data intact and transfers cannot be edited singly', () async {
    final checking = await account('Checking');
    final savings = await account('Savings');
    await entry(checking, -1234);
    final id = (await repository.transactions(range)).entries.single.id;
    await expectLater(
      repository.updateEntry(
        id,
        accountId: 'missing',
        occurredOn: today,
        payee: 'Changed',
        category: 'Bad',
        kind: FlowKind.expense,
        amountMinor: -100,
      ),
      throwsStateError,
    );
    expect(
      (await repository.transactions(range)).entries.single.amountMinor,
      -1234,
    );
    await repository.addTransfer(
      fromAccountId: checking,
      toAccountId: savings,
      occurredOn: today,
      amountMinor: 100,
    );
    final transfer = (await repository.transactions(
      range,
      accountId: savings,
    )).entries.single;
    await expectLater(
      repository.updateEntry(
        transfer.id,
        accountId: savings,
        occurredOn: today,
        payee: 'Changed',
        category: 'Bad',
        kind: FlowKind.income,
        amountMinor: 100,
      ),
      throwsStateError,
    );
    expect((await repository.report(range)).transferCount, 1);
  });

  test('reject invalid amounts, missing accounts, future dates and one-sided transfers', () async {
    final checking = await account('Checking');
    await expectLater(entry(checking, 0), throwsStateError);
    await expectLater(entry(checking, maxMoneyMinor + 1), throwsStateError);
    await expectLater(entry('missing', -100), throwsStateError);
    await expectLater(
      entry(
        checking,
        -100,
        date: DateTime(today.year, today.month, today.day + 1),
      ),
      throwsStateError,
    );
    await expectLater(
      entry(checking, -100, kind: FlowKind.transfer),
      throwsStateError,
    );
    await expectLater(
      repository.addTransfer(
        fromAccountId: checking,
        toAccountId: checking,
        occurredOn: today,
        amountMinor: 100,
      ),
      throwsStateError,
    );
    expect((await repository.transactions(range)).entries, isEmpty);
  });

  test(
    'demo is repeatable and never adds sample data to a personal database',
    () async {
      await repository.seedDemo(today);
      final first = await repository.transactions(range, limit: 100);
      expect(first.entries, isNotEmpty);
      await repository.seedDemo(today);
      expect(
        (await repository.transactions(range, limit: 100)).entries.length,
        first.entries.length,
      );
      final demoReport = await repository.report(range);
      expect(
        demoReport.daily.fold<int>(0, (sum, day) => sum + day.netMinor),
        demoReport.netMinor,
      );
      expect(
        demoReport.categories.fold<int>(
          0,
          (sum, category) => sum + category.amountMinor,
        ),
        demoReport.expenseMinor,
      );
      await repository.close();
      repository = await FinanceRepository.open(
        '${folder.path}${Platform.pathSeparator}personal.sqlite',
        allowPlaintextForTesting: true,
      );
      await account('My account');
      await repository.seedDemo(today);
      expect((await repository.getAccounts()).length, 1);
      expect((await repository.transactions(range)).entries, isEmpty);
    },
  );

  test('newer database version is refused without changing it', () async {
    await repository.close();
    final external = sqlite3.open(path);
    external.execute('PRAGMA user_version = 999');
    external.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    final unchanged = sqlite3.open(path);
    expect(unchanged.select('PRAGMA user_version').first['user_version'], 999);
    unchanged.close();
  });

  test(
    'foreign SQLite files are refused without resetting their data',
    () async {
      final foreignPath =
          '${folder.path}${Platform.pathSeparator}foreign.sqlite';
      final foreign = sqlite3.open(foreignPath);
      foreign.execute(
        "CREATE TABLE important_data (value TEXT); INSERT INTO important_data VALUES ('keep me')",
      );
      foreign.close();
      await expectLater(
        FinanceRepository.open(foreignPath, allowPlaintextForTesting: true),
        throwsStateError,
      );
      final unchanged = sqlite3.open(foreignPath);
      expect(
        unchanged.select('SELECT value FROM important_data').single['value'],
        'keep me',
      );
      expect(unchanged.select('PRAGMA user_version').first['user_version'], 0);
      unchanged.close();
    },
  );

  test(
    'a refund-only period retains negative spending instead of being dropped',
    () async {
      final checking = await account('Checking');
      await entry(checking, 2500, category: 'Shopping');
      final report = await repository.report(range);
      expect(report.expenseMinor, -2500);
      expect(report.netMinor, 2500);
      expect(report.categories.single.amountMinor, -2500);
      expect(report.daily.single.expenseMinor, -2500);
    },
  );
}
