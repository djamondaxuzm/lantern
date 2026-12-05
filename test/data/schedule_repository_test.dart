import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late String path, account;
  late FinanceRepository repository;
  ScheduledItem plan({
    String id = '',
    String? accountId,
    FlowKind kind = FlowKind.expense,
    bool enabled = true,
    List<DateTime> skips = const [],
  }) => ScheduledItem(
    id: id,
    name: 'Synthetic rent',
    accountId: accountId ?? account,
    kind: kind,
    amountMinor: 20000,
    frequency: ScheduleFrequency.monthly,
    firstDueOn: DateTime(2025, 1, 31),
    endsOn: DateTime(2025, 4, 30),
    enabled: enabled,
    note: 'Planning only',
    skippedOn: skips,
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-schedule-repo-');
    path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    await repository.addAccount(
      name: 'Checking',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 100000,
    );
    account = (await repository.getAccounts()).single.id;
  });
  tearDown(() async {
    await repository.close();
    await directory.delete(recursive: true);
  });

  test('planning CRUD and skips persist independently of posted balances and report math', () async {
    final id = await repository.saveScheduledItem(plan());
    expect(id, isNotEmpty);
    await repository.skipScheduledOccurrence(id, DateTime(2025, 2, 28));
    await repository.skipScheduledOccurrence(id, DateTime(2025, 2, 28));
    await expectLater(
      repository.skipScheduledOccurrence(id, DateTime(2025, 2, 27)),
      throwsStateError,
    );
    expect((await repository.listScheduledItems()).single.skippedOn, [
      DateTime(2025, 2, 28),
    ]);
    await repository.saveScheduledItem(plan(id: id, enabled: false));
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    var item = (await repository.listScheduledItems()).single;
    expect(item.id, id);
    expect(item.enabled, isFalse);
    expect(item.skippedOn, [DateTime(2025, 2, 28)]);
    await repository.restoreSkippedOccurrence(id, DateTime(2025, 2, 28));
    item = (await repository.listScheduledItems()).single;
    expect(item.skippedOn, isEmpty);
    expect((await repository.getAccounts()).single.balanceMinor, 100000);
    expect((await repository.report(DateRange())).netMinor, 0);
    expect((await repository.transactions(DateRange())).entries, isEmpty);
    await repository.skipScheduledOccurrence(id, DateTime(2025, 3, 31));
    await repository.deleteScheduledItem(id);
    expect(await repository.listScheduledItems(), isEmpty);
    final raw = sqlite3.open(path);
    expect(
      raw
          .select('SELECT COUNT(*) AS count FROM skipped_occurrences')
          .single['count'],
      0,
    );
    raw.close();
  });

  test('planning rejects nonliquid accounts, transfers, missing updates and invalid skip writes', () async {
    await repository.addAccount(
      name: 'Card',
      institution: '',
      kind: AccountKind.creditCard,
      openingBalanceMinor: -10000,
    );
    final card = (await repository.getAccounts())
        .singleWhere((a) => a.kind == AccountKind.creditCard)
        .id;
    await expectLater(
      repository.saveScheduledItem(plan(accountId: card)),
      throwsStateError,
    );
    await expectLater(
      repository.saveScheduledItem(plan(kind: FlowKind.transfer)),
      throwsStateError,
    );
    await expectLater(
      repository.saveScheduledItem(plan(id: 'deleted')),
      throwsStateError,
    );
    await expectLater(
      repository.skipScheduledOccurrence('missing', DateTime(2025, 1, 31)),
      throwsStateError,
    );
    expect(await repository.listScheduledItems(), isEmpty);
    expect(
      NetWorthSummary.fromAccounts(await repository.getAccounts()).netMinor,
      90000,
    );
    final id = await repository.saveScheduledItem(plan());
    final raw = sqlite3.open(path);
    raw.execute("UPDATE accounts SET kind='creditCard' WHERE id=?", [account]);
    raw.close();
    await repository.saveScheduledItem(plan(id: id, enabled: false));
    await expectLater(
      repository.saveScheduledItem(plan(id: id)),
      throwsStateError,
    );
    expect((await repository.listScheduledItems()).single.enabled, isFalse);
  });
}
