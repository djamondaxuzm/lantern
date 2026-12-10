import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late String path;
  late FinanceRepository repo;
  final today = calendarDate(DateTime.now());
  final fetched = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-bank-recovery-');
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
  });
  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  BankAccountSnapshot account(
    String id,
    int balance, {
    AccountKind kind = AccountKind.savings,
    bool entries = false,
    bool pending = false,
  }) => BankAccountSnapshot(
    id: id,
    name: 'Synthetic $id',
    institution: 'Synthetic credit union',
    currency: 'USD',
    kind: kind,
    balanceMinor: balance,
    balanceAt: fetched,
    supportsTransactions: kind != AccountKind.liability,
    transactionsComplete: false,
    transactions: entries
        ? [
            BankTransactionSnapshot(
              id: 'purchase',
              occurredOn: today,
              amountMinor: -1250,
              description: 'Synthetic groceries',
              isPending: pending,
              kindHint: FlowKind.expense,
              categoryHint: 'Groceries',
            ),
          ]
        : [],
  );
  BankSyncBatch batch(
    String id,
    List<BankAccountSnapshot> accounts, {
    String? expected,
    String? next,
    bool balanceOnly = false,
    int tick = 0,
  }) => BankSyncBatch(
    connectionId: id,
    accounts: accounts,
    requestedFrom: DateTime(2020),
    requestedTo: DateTime(today.year, today.month, today.day + 1),
    fetchedAt: fetched.add(Duration(seconds: tick)),
    expectedCursor: expected,
    nextCursor: next,
    balanceOnly: balanceOnly,
  );
  Future<void> seed(String id, {bool pending = false}) async {
    final rows = [
      account('savings', 2500, entries: true, pending: pending),
      account('loan', -1000000, kind: AccountKind.liability),
    ];
    await repo.saveBankConnectionSelection(
      id,
      accountKeys: rows.map((a) => a.accountKey).toSet(),
    );
    await repo.importBankSnapshot(batch(id, rows, next: 'cursor-1'));
  }

  test(
    'savings plus a balance-only loan reconcile exact signed net worth',
    () async {
      final loan = account('loan', -1000000, kind: AccountKind.liability);
      final savings = account('savings', 2500);
      await repo.saveBankConnectionSelection(
        'item',
        accountKeys: {loan.accountKey, savings.accountKey},
      );
      await repo.importBankSnapshot(
        batch('item', [loan, savings], balanceOnly: true),
      );
      final totals = NetWorthSummary.fromAccounts(await repo.getAccounts());
      expect(totals.assetsMinor, 2500);
      expect(totals.debtsMinor, 1000000);
      expect(totals.netMinor, -997500);
      expect((await repo.transactions(DateRange())).entries, isEmpty);
      expect((await repo.getBankSyncState('item')).cursor, isNull);
    },
  );

  test('balance-only refresh keeps pending history, manual classification and cursor', () async {
    await seed('item', pending: true);
    final entry = (await repo.transactions(DateRange())).entries.single;
    await repo.classifyImportedEntry(
      entry.id,
      kind: FlowKind.expense,
      category: 'Food at home',
      note: 'Keep me',
    );
    await repo.importBankSnapshot(
      batch(
        'item',
        [
          account('savings', 3500),
          account('loan', -990000, kind: AccountKind.liability),
        ],
        expected: 'cursor-1',
        next: 'cursor-1',
        balanceOnly: true,
        tick: 1,
      ),
    );
    final after = (await repo.transactions(DateRange())).entries.single;
    expect(after.id, entry.id);
    expect(after.isPending, isTrue);
    expect(after.category, 'Food at home');
    expect(after.note, 'Keep me');
    expect((await repo.getBankSyncState('item')).cursor, 'cursor-1');
    expect(
      NetWorthSummary.fromAccounts(await repo.getAccounts()).netMinor,
      -986500,
    );
    await expectLater(
      repo.importBankSnapshot(
        batch(
          'item',
          [
            account('savings', 1),
            account('loan', -1, kind: AccountKind.liability),
          ],
          expected: 'stale',
          next: 'stale',
          balanceOnly: true,
          tick: 2,
        ),
      ),
      throwsStateError,
    );
    expect(
      NetWorthSummary.fromAccounts(await repo.getAccounts()).netMinor,
      -986500,
    );
    await expectLater(
      repo.importBankSnapshot(
        batch(
          'item',
          [
            account('savings', 1, entries: true),
            account('loan', -1, kind: AccountKind.liability),
          ],
          expected: 'cursor-1',
          next: 'cursor-1',
          balanceOnly: true,
          tick: 2,
        ),
      ),
      throwsStateError,
    );
  });

  test('duplicate exclusion is reversible and removes only included totals and reports', () async {
    await seed('keep');
    await seed('duplicate');
    await repo.saveSpendingGoal(category: 'Groceries', limitMinor: 10000);
    expect((await repo.report(DateRange())).expenseMinor, 2500);
    final raw = sqlite3.open(path);
    final idsBefore = raw
        .select('SELECT id FROM ledger ORDER BY id')
        .map((r) => r['id'])
        .toList();
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'duplicate',
      keepId: 'keep',
    );
    expect((await repo.getAccounts()).length, 2);
    expect(
      NetWorthSummary.fromAccounts(await repo.getAccounts()).netMinor,
      -997500,
    );
    expect((await repo.report(DateRange())).expenseMinor, 1250);
    expect((await repo.loadSpendingGoals(today)).goals.single.spentMinor, 1250);
    expect((await repo.transactions(DateRange())).entries.length, 1);
    final state = await repo.getBankSyncState('duplicate');
    expect(state.excluded, isTrue);
    expect(state.enabled, isFalse);
    expect(state.cursor, 'cursor-1');
    expect(
      (await repo.getStoredBankConnections())
          .singleWhere((c) => c.id == 'duplicate')
          .accounts
          .length,
      2,
    );
    expect(
      raw
          .select('SELECT id FROM ledger ORDER BY id')
          .map((r) => r['id'])
          .toList(),
      idsBefore,
    );
    raw.close();
    await repo.close();
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    expect((await repo.report(DateRange())).expenseMinor, 1250);
    await repo.restoreExcludedBankConnection('duplicate');
    expect((await repo.getBankSyncState('duplicate')).enabled, isTrue);
    expect((await repo.getAccounts()).length, 4);
    expect((await repo.report(DateRange())).expenseMinor, 2500);
  });

  test('duplicate exclusion filters displayed historical snapshots and restores raw observations', () async {
    await seed('keep');
    await seed('duplicate');
    await repo.captureNetWorthSnapshot(today);
    final before = await repo.loadInsights(DateRange(), now: today);
    expect(before.snapshots.single.assetsMinor, 5000);
    expect(before.snapshots.single.debtsMinor, 2000000);
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'duplicate',
      keepId: 'keep',
    );
    final filtered = await repo.loadInsights(DateRange(), now: today);
    expect(filtered.snapshots.single.assetsMinor, 2500);
    expect(filtered.snapshots.single.debtsMinor, 1000000);
    expect(filtered.snapshots.single.accountCount, 2);
    final raw = sqlite3.open(path);
    expect(
      raw
          .select('SELECT assets_minor FROM insight_snapshots')
          .single['assets_minor'],
      5000,
    );
    expect(raw.select('SELECT * FROM insight_snapshot_accounts').length, 4);
    raw.close();
    await repo.restoreExcludedBankConnection('duplicate');
    final restored = await repo.loadInsights(DateRange(), now: today);
    expect(restored.snapshots.single.assetsMinor, 5000);
    expect(restored.snapshots.single.debtsMinor, 2000000);
  });

  test('invalid keeper, excluding a keeper and importing excluded banks fail without deleting data', () async {
    await seed('keep');
    await seed('duplicate');
    await seed('third');
    await expectLater(
      repo.excludeDuplicateBankConnection(duplicateId: 'keep', keepId: 'keep'),
      throwsStateError,
    );
    await expectLater(
      repo.excludeDuplicateBankConnection(
        duplicateId: 'duplicate',
        keepId: 'missing',
      ),
      throwsStateError,
    );
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'duplicate',
      keepId: 'keep',
    );
    await expectLater(
      repo.excludeDuplicateBankConnection(duplicateId: 'keep', keepId: 'third'),
      throwsStateError,
    );
    await expectLater(
      repo.saveBankConnectionSelection(
        'duplicate',
        accountKeys: {account('savings', 0).accountKey},
      ),
      throwsStateError,
    );
    await expectLater(
      repo.importBankSnapshot(batch('duplicate', [], balanceOnly: true)),
      throwsStateError,
    );
    expect((await repo.getStoredBankConnections()).length, 3);
  });

  test('schema6 upgrade preserves balances, cursor, manual category and custom objects', () async {
    await seed('keep');
    final entry = (await repo.transactions(DateRange())).entries.single;
    await repo.classifyImportedEntry(
      entry.id,
      kind: FlowKind.expense,
      category: 'Custom category',
    );
    await repo.close();
    final raw = sqlite3.open(path);
    makeVersion6Fixture(raw);
    raw.execute(
      "CREATE TABLE owner_notes(note TEXT); INSERT INTO owner_notes VALUES('keep');",
    );
    raw.close();
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    expect((await repo.getBankSyncState('keep')).cursor, 'cursor-1');
    expect(
      (await repo.transactions(DateRange())).entries.single.category,
      'Custom category',
    );
    expect(
      NetWorthSummary.fromAccounts(await repo.getAccounts()).netMinor,
      -997500,
    );
    final check = sqlite3.open(path);
    expect(check.userVersion, currentFinanceSchemaVersion);
    expect(check.select('SELECT note FROM owner_notes').single['note'], 'keep');
    check.close();
  });

  test('reserved schema8 collision rolls both new migrations back on schema6 fixture', () async {
    await seed('keep');
    await repo.close();
    final raw = sqlite3.open(path);
    makeVersion6Fixture(raw);
    raw.execute(
      "CREATE TABLE bank_connection_exclusions(note TEXT); INSERT INTO bank_connection_exclusions VALUES('owner data');",
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    final check = sqlite3.open(path);
    expect(check.userVersion, 6);
    expect(
      check.select("SELECT 1 FROM sqlite_master WHERE name='spending_goals'"),
      isEmpty,
    );
    expect(
      check
          .select('SELECT note FROM bank_connection_exclusions')
          .single['note'],
      'owner data',
    );
    check.execute('DROP TABLE bank_connection_exclusions');
    check.close();
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    expect((await repo.getBankSyncState('keep')).cursor, 'cursor-1');
  });
}
