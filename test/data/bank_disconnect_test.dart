import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late String path;
  late FinanceRepository repo;
  final now = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
  BankAccountSnapshot account(String id, int balance) => BankAccountSnapshot(
    id: id,
    name: id,
    institution: 'Synthetic bank',
    currency: 'USD',
    kind: AccountKind.savings,
    balanceMinor: balance,
    balanceAt: now,
    transactionsComplete: false,
    transactions: [
      BankTransactionSnapshot(
        id: 'purchase',
        occurredOn: calendarDate(now),
        amountMinor: -100,
        description: 'Synthetic groceries',
        kindHint: FlowKind.expense,
        categoryHint: 'Groceries',
      ),
    ],
  );
  BankSyncBatch batch(
    String id,
    int balance, {
    String? expected,
    String? next,
  }) => BankSyncBatch(
    connectionId: id,
    accounts: [account(id, balance)],
    requestedFrom: DateTime(2020),
    requestedTo: now.add(const Duration(days: 1)),
    fetchedAt: now,
    expectedCursor: expected,
    nextCursor: next ?? '$id-cursor',
  );
  Future<void> seed(String id, int balance) async {
    await repo.saveBankConnectionSelection(
      id,
      accountKeys: {account(id, balance).accountKey},
    );
    await repo.importBankSnapshot(batch(id, balance));
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-disconnect-history-',
    );
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    await seed('selected', 2500);
    await seed('other', 10000);
  });
  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  test('pausing selected bank preserves history and totals and rejects late in-flight snapshots', () async {
    final accounts = await repo.getAccounts();
    final entries = (await repo.transactions(DateRange())).entries;
    final state = await repo.getBankSyncState('selected');
    await repo.disconnectBank('selected');
    expect(
      (await repo.getAccounts()).map((a) => (a.id, a.balanceMinor)),
      accounts.map((a) => (a.id, a.balanceMinor)),
    );
    expect(
      (await repo.transactions(DateRange())).entries.map((e) => e.id),
      entries.map((e) => e.id),
    );
    expect((await repo.report(DateRange())).expenseMinor, 200);
    final paused = await repo.getBankSyncState('selected');
    expect(paused.enabled, isFalse);
    expect(paused.cursor, state.cursor);
    expect(paused.selectedAccountKeys, state.selectedAccountKeys);
    expect(paused.excluded, isFalse);
    expect((await repo.getBankSyncState('other')).enabled, isTrue);
    await expectLater(
      repo.importBankSnapshot(
        batch(
          'selected',
          999999,
          expected: 'selected-cursor',
          next: 'late-cursor',
        ),
      ),
      throwsStateError,
    );
    expect(
      (await repo.getAccounts()).map((a) => (a.id, a.balanceMinor)),
      accounts.map((a) => (a.id, a.balanceMinor)),
    );
    await repo.importBankSnapshot(
      batch('other', 11000, expected: 'other-cursor', next: 'other-updated'),
    );
    expect((await repo.getBankSyncState('other')).cursor, 'other-updated');
    await repo.close();
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    expect((await repo.getBankSyncState('selected')).enabled, isFalse);
    expect((await repo.getBankSyncState('selected')).cursor, 'selected-cursor');
    expect(
      (await repo.getStoredBankConnections())
          .singleWhere((row) => row.id == 'selected')
          .institution,
      'Synthetic bank',
    );
    expect((await repo.transactions(DateRange())).entries.length, 2);
  });

  test('restoring excluded offline history does not resume authorization or change its cursor', () async {
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'selected',
      keepId: 'other',
    );
    await repo.disconnectBank('selected');
    expect((await repo.getBankSyncState('selected')).excluded, isTrue);
    await repo.restoreExcludedBankConnection('selected', resumeSync: false);
    final restored = await repo.getBankSyncState('selected');
    expect(restored.excluded, isFalse);
    expect(restored.enabled, isFalse);
    expect(restored.cursor, 'selected-cursor');
    expect((await repo.getAccounts()).length, 2);
    expect((await repo.report(DateRange())).expenseMinor, 200);
    // A stale repeated Restore action must not turn a disconnected row on.
    await repo.restoreExcludedBankConnection('selected');
    expect((await repo.getBankSyncState('selected')).enabled, isFalse);
  });

  test(
    'failed local pause preserves selected bank state and all unrelated data',
    () async {
      final db = sqlite3.open(path);
      db.execute(
        """CREATE TRIGGER synthetic_pause_failure BEFORE UPDATE OF enabled
      ON bank_connections WHEN OLD.id='selected'
      BEGIN SELECT RAISE(ABORT,'synthetic storage failure'); END""",
      );
      db.close();
      final accounts = await repo.getAccounts();
      await expectLater(repo.disconnectBank('selected'), throwsStateError);
      expect((await repo.getBankSyncState('selected')).enabled, isTrue);
      expect(
        (await repo.getBankSyncState('selected')).cursor,
        'selected-cursor',
      );
      expect((await repo.getBankSyncState('other')).enabled, isTrue);
      expect(
        (await repo.getAccounts()).map((a) => (a.id, a.balanceMinor)),
        accounts.map((a) => (a.id, a.balanceMinor)),
      );
      expect((await repo.transactions(DateRange())).entries.length, 2);
    },
  );
}
