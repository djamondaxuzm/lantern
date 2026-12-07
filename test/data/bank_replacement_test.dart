import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late FinanceRepository repo;
  late String path;
  final now = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
  BankAccountSnapshot account(String id, int amount) => BankAccountSnapshot(
    id: id,
    name: id,
    institution: 'Synthetic bank',
    currency: 'USD',
    kind: AccountKind.savings,
    balanceMinor: amount,
    balanceAt: now,
    transactionsComplete: false,
    transactions: [
      BankTransactionSnapshot(
        id: 'purchase',
        occurredOn: calendarDate(now),
        amountMinor: -100,
        description: 'Synthetic purchase',
        isPending: false,
        kindHint: FlowKind.expense,
        categoryHint: 'Groceries',
      ),
    ],
  );
  BankSyncBatch batch(String id, List<BankAccountSnapshot> rows) =>
      BankSyncBatch(
        connectionId: id,
        accounts: rows,
        requestedFrom: DateTime(2020),
        requestedTo: now.add(const Duration(days: 1)),
        fetchedAt: now,
        nextCursor: '$id-cursor',
      );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-bank-replacement-',
    );
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    final old = account('old-account', 2500);
    await repo.saveBankConnectionSelection(
      'old',
      accountKeys: {old.accountKey},
    );
    await repo.importBankSnapshot(batch('old', [old]));
  });
  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  for (final disconnected in [false, true]) {
    test(
      'late exclusion failure rolls back replacement with disconnected=$disconnected',
      () async {
        if (disconnected) await repo.disconnectBank('old');
        final oldAccounts = await repo.getAccounts();
        final oldEntries = (await repo.transactions(DateRange())).entries;
        final db = sqlite3.open(path);
        db.execute("""CREATE TRIGGER synthetic_replacement_failure BEFORE INSERT
      ON bank_connection_exclusions BEGIN
      SELECT RAISE(ABORT,'synthetic exclusion failure'); END""");
        db.close();
        final replacement = account('new-account', 3000);
        await expectLater(
          repo.replaceBankConnection(
            previousId: 'old',
            batch: batch('new', [replacement]),
            accountKeys: {replacement.accountKey},
          ),
          throwsStateError,
        );
        expect(
          (await repo.getAccounts()).map((row) => row.id),
          oldAccounts.map((row) => row.id),
        );
        expect(
          (await repo.transactions(DateRange())).entries.map((row) => row.id),
          oldEntries.map((row) => row.id),
        );
        expect((await repo.getBankSyncState('old')).enabled, !disconnected);
        expect((await repo.getBankSyncState('old')).excluded, isFalse);
        expect((await repo.getBankSyncState('old')).cursor, 'old-cursor');
        expect(
          (await repo.getBankSyncStates()).map((row) => row.connectionId),
          ['old'],
        );

        final verified = sqlite3.open(path);
        expect(
          verified.select('SELECT COUNT(*) AS n FROM accounts').single['n'],
          1,
        );
        expect(
          verified.select('SELECT COUNT(*) AS n FROM ledger').single['n'],
          1,
        );
        verified.execute('DROP TRIGGER synthetic_replacement_failure');
        verified.close();
        await repo.replaceBankConnection(
          previousId: 'old',
          batch: batch('new', [replacement]),
          accountKeys: {replacement.accountKey},
        );
        expect((await repo.getAccounts()).single.balanceMinor, 3000);
        expect((await repo.getBankSyncState('old')).excluded, isTrue);
        expect((await repo.getBankSyncState('new')).cursor, 'new-cursor');
      },
    );
  }

  test('replacement rejects balance-only fallback for accounts that need transaction history', () async {
    final replacement = BankAccountSnapshot(
      id: 'new-account',
      name: 'Savings',
      institution: 'Synthetic bank',
      currency: 'USD',
      kind: AccountKind.savings,
      balanceMinor: 3000,
      balanceAt: now,
      transactionsComplete: false,
      transactions: const [],
    );
    await expectLater(
      repo.replaceBankConnection(
        previousId: 'old',
        batch: BankSyncBatch(
          connectionId: 'new',
          accounts: [replacement],
          requestedFrom: DateTime(2020),
          requestedTo: now.add(const Duration(days: 1)),
          fetchedAt: now,
          balanceOnly: true,
        ),
        accountKeys: {replacement.accountKey},
      ),
      throwsStateError,
    );
    expect((await repo.getBankSyncState('old')).excluded, isFalse);
    expect((await repo.getAccounts()).single.balanceMinor, 2500);
    expect((await repo.getBankSyncStates()).length, 1);
  });
}
