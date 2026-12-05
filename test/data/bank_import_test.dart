import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late String path;
  late FinanceRepository repository;
  late DateTime today;
  late DateTime fetched;
  late DateRange all;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'cashflow-bank-import-test-',
    );
    path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    today = calendarDate(DateTime.now());
    fetched = DateTime.now().toUtc().subtract(const Duration(hours: 1));
    all = DateRange.forPeriod(ReportPeriod.allTime, today);
  });
  tearDown(() async {
    await repository.close();
    await directory.delete(recursive: true);
  });

  BankTransactionSnapshot tx(
    String id,
    int amount, {
    bool pending = false,
    String description = 'Neighborhood store',
    String? replaces,
    FlowKind? hint,
    DateTime? date,
  }) => BankTransactionSnapshot(
    id: id,
    occurredOn: date ?? today,
    amountMinor: amount,
    description: description,
    isPending: pending,
    replacesPendingId: replaces,
    kindHint: hint,
  );

  BankAccountSnapshot account({
    String id = 'account-1',
    String organization = 'org-1',
    List<BankTransactionSnapshot> entries = const [],
    List<String> removed = const [],
    int balance = 123456,
    String currency = 'USD',
    AccountKind? kind = AccountKind.checking,
    bool complete = false,
    DateTime? balanceAt,
  }) => BankAccountSnapshot(
    id: id,
    providerConnectionId: organization,
    name: 'Synthetic $id',
    institution: 'Synthetic institution',
    currency: currency,
    kind: kind,
    balanceMinor: balance,
    availableBalanceMinor: balance - 100,
    balanceAt: balanceAt ?? fetched,
    transactions: entries,
    transactionsComplete: complete,
    removedTransactionIds: removed,
  );

  Future<void> select(
    List<BankAccountSnapshot> accounts, {
    String connection = 'item-1',
  }) => repository.saveBankConnectionSelection(
    connection,
    accountKeys: accounts.map((a) => a.accountKey).toSet(),
  );

  BankSyncBatch batch(
    List<BankAccountSnapshot> accounts, {
    String connection = 'item-1',
    String? next,
    String? expected,
    int tick = 0,
    DateTime? start,
    bool pending = true,
  }) => BankSyncBatch(
    connectionId: connection,
    accounts: accounts,
    requestedFrom: start ?? DateTime(1900),
    requestedTo: DateTime(today.year, today.month, today.day + 1),
    fetchedAt: fetched.add(Duration(seconds: tick)),
    nextCursor: next,
    expectedCursor: expected,
    includesPending: pending,
  );

  test('stable IDs, cursor replay, corrections and classification survive refresh/reopen', () async {
    final first = account(
      entries: [
        tx('salary', 100000, description: 'Employer'),
        tx('purchase', -1000),
        tx('pending', -200, pending: true),
      ],
    );
    await select([first]);
    await repository.recordBankSyncAttempt('item-1', fetched);
    final inserted = await repository.importBankSnapshot(
      batch([first], next: 'cursor-1'),
    );
    expect(inserted.insertedEntries, 3);
    var linked = (await repository.getAccounts()).single;
    expect(linked.isLinked, isTrue);
    expect(linked.balanceMinor, 123456);
    expect(linked.ledgerBalanceMinor, 99000);
    expect(linked.openingBalanceMinor, 0);
    expect(linked.availableBalanceMinor, 123356);
    var entries = (await repository.transactions(all)).entries;
    final pendingId = entries.singleWhere((e) => e.isPending).id;
    await repository.classifyImportedEntry(
      pendingId,
      kind: FlowKind.expense,
      category: 'Transport',
      note: 'Keep my note',
    );
    final repeated = await repository.importBankSnapshot(
      batch([first], next: 'cursor-1'),
    );
    expect(repeated.insertedEntries, 0);
    expect(repeated.updatedEntries, 0);
    await repository.importBankSnapshot(
      batch(
        [
          account(entries: [tx('pending', -250), tx('purchase', -1200)]),
        ],
        next: 'cursor-2',
        expected: 'cursor-1',
        tick: 1,
      ),
    );
    entries = (await repository.transactions(all)).entries;
    expect(entries.length, 3); // Salary absent in delta is retained.
    final posted = entries.singleWhere((e) => e.id == pendingId);
    expect(posted.isPending, isFalse);
    expect(posted.category, 'Transport');
    expect(posted.note, 'Keep my note');
    expect(posted.amountMinor, -250);
    expect((await repository.report(all)).expenseMinor, 1450);
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    final state = await repository.getBankSyncState('item-1');
    expect(state.cursor, 'cursor-2');
    expect(state.lastAttemptAt, fetched);
    expect(state.lastSuccessAt, fetched.add(const Duration(seconds: 1)));
    linked = (await repository.getAccounts()).single;
    expect(linked.ledgerBalanceMinor, 98550);
    expect(linked.reportedBalanceMinor, 123456);
  });

  test('institution dates can be ahead of the device without moving their calendar day', () async {
    final utc = DateTime.now().toUtc();
    final bankDay = DateTime.utc(utc.year, utc.month, utc.day + 1);
    await select([account()]);
    await repository.importBankSnapshot(
      batch([
        account(entries: [tx('ahead', -1234, date: bankDay)]),
      ], next: 'c1'),
    );
    final visible = DateRange(
      endExclusive: DateTime(utc.year, utc.month, utc.day + 2),
    );
    final imported = (await repository.transactions(visible)).entries.single;
    expect(imported.occurredOn, calendarDate(bankDay));
    expect((await repository.report(visible)).expenseMinor, 1234);
    expect((await repository.getBankSyncState('item-1')).cursor, 'c1');

    for (final invalid in [
      DateTime.utc(1899, 12, 31),
      DateTime.utc(utc.year, utc.month, utc.day + 2),
    ]) {
      await expectLater(
        repository.importBankSnapshot(
          batch(
            [
              account(
                balance: 999999,
                entries: [
                  tx('a-would-write', -100),
                  tx('z-invalid', -200, date: invalid),
                ],
              ),
            ],
            next: 'c2',
            expected: 'c1',
            tick: 1,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('out-of-range transaction date'),
          ),
        ),
      );
      expect(
        (await repository.transactions(visible)).entries.single.id,
        imported.id,
      );
      expect((await repository.getAccounts()).single.balanceMinor, 123456);
      final state = await repository.getBankSyncState('item-1');
      expect(state.cursor, 'c1');
      expect(state.lastSuccessAt, fetched);
    }

    await repository.addAccount(
      name: 'Manual',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    final manual = (await repository.getAccounts())
        .singleWhere((a) => !a.isLinked)
        .id;
    await expectLater(
      repository.addEntry(
        accountId: manual,
        occurredOn: DateTime(today.year, today.month, today.day + 1),
        payee: 'Future manual entry',
        category: 'Other',
        kind: FlowKind.expense,
        amountMinor: -100,
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('between 01/01/1900 and today'),
        ),
      ),
    );
  });

  test(
    'a bad account or SQL failure rolls back all data, balances and cursor',
    () async {
      final accounts = [account(), account(id: 'account-2')];
      await select(accounts);
      await repository.importBankSnapshot(batch(accounts, next: 'c1'));
      await expectLater(
        repository.importBankSnapshot(
          batch(
            [
              account(balance: 999999, entries: [tx('should-rollback', -100)]),
              account(id: 'account-2', currency: 'EUR'),
            ],
            next: 'c2',
            expected: 'c1',
            tick: 1,
          ),
        ),
        throwsStateError,
      );
      expect((await repository.transactions(all)).entries, isEmpty);
      expect(
        (await repository.getAccounts()).every((a) => a.balanceMinor == 123456),
        isTrue,
      );
      expect((await repository.getBankSyncState('item-1')).cursor, 'c1');
      final external = sqlite3.open(path);
      external.execute(
        "CREATE TRIGGER fail_bank_insert BEFORE INSERT ON ledger WHEN NEW.payee = 'Failure' BEGIN SELECT RAISE(ABORT,'injected failure'); END;",
      );
      external.close();
      await expectLater(
        repository.importBankSnapshot(
          batch(
            [
              account(entries: [tx('ok', -100)]),
              account(
                id: 'account-2',
                entries: [tx('fail', -100, description: 'Failure')],
              ),
            ],
            next: 'c2',
            expected: 'c1',
            tick: 2,
          ),
        ),
        throwsStateError,
      );
      expect((await repository.transactions(all)).entries, isEmpty);
      final state = await repository.getBankSyncState('item-1');
      expect(state.cursor, 'c1');
      expect(state.lastSuccessAt, fetched);
      await repository.recordBankSyncFailure('item-1', 'Synthetic failure');
      expect(
        (await repository.getBankSyncState('item-1')).lastError,
        'Synthetic failure',
      );
    },
  );

  test(
    'unchanged transaction cursor still refreshes bank balances and freshness',
    () async {
      await select([account()]);
      await repository.importBankSnapshot(
        batch([account(balance: 10000)], next: 'c1'),
      );
      await repository.importBankSnapshot(
        batch([account(balance: 12000)], next: 'c1', expected: 'c1', tick: 1),
      );
      expect(
        (await repository.getAccounts()).single.reportedBalanceMinor,
        12000,
      );
      expect(
        (await repository.getBankSyncState('item-1')).lastSuccessAt,
        fetched.add(const Duration(seconds: 1)),
      );
      expect((await repository.transactions(all)).entries, isEmpty);
    },
  );

  test('cursor compare-and-swap rejects stale deltas and selection changes replay history', () async {
    final first = account(entries: [tx('first', -100)]);
    await select([first]);
    await repository.importBankSnapshot(batch([first], next: 'c1'));
    await expectLater(
      repository.importBankSnapshot(
        batch(
          [
            account(entries: [tx('bad', -900)]),
          ],
          next: 'c2',
          expected: 'outdated',
          tick: 1,
        ),
      ),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries.length, 1);
    final second = account(id: 'account-2', entries: [tx('first', -200)]);
    await select([first, second]);
    expect((await repository.getBankSyncState('item-1')).cursor, isNull);
    await repository.importBankSnapshot(
      batch([first, second], next: 'new-cursor', tick: 2),
    );
    expect((await repository.transactions(all)).entries.length, 2);
    expect((await repository.report(all)).expenseMinor, 300);
    expect((await repository.getBankSyncStates()).length, 1);
  });

  test('explicit pending replacement preserves identity and ignores removal of old alias', () async {
    final first = account(entries: [tx('pending-id', -1000, pending: true)]);
    await select([first]);
    await repository.importBankSnapshot(batch([first], next: 'c1'));
    final pending = (await repository.transactions(all)).entries.single;
    await repository.classifyImportedEntry(
      pending.id,
      kind: FlowKind.expense,
      category: 'Dining',
      note: 'Dinner',
    );
    await repository.importBankSnapshot(
      batch(
        [
          account(
            entries: [tx('posted-id', -1200, replaces: 'pending-id')],
            removed: ['pending-id'],
          ),
        ],
        next: 'c2',
        expected: 'c1',
        tick: 1,
      ),
    );
    final posted = (await repository.transactions(all)).entries.single;
    expect(posted.id, pending.id);
    expect(posted.amountMinor, -1200);
    expect(posted.isPending, isFalse);
    expect(posted.category, 'Dining');
    expect(posted.note, 'Dinner');
    await repository.importBankSnapshot(
      batch(
        [
          account(entries: [tx('pending-id', -1000, pending: true)]),
        ],
        next: 'c3',
        expected: 'c2',
        tick: 2,
      ),
    );
    expect(
      (await repository.transactions(all)).entries.single.amountMinor,
      -1200,
    );
  });

  test('unmatched pending records retire only within complete authoritative windows', () async {
    final oldDate = DateTime(today.year, today.month, today.day - 20);
    final first = account(
      entries: [
        tx('pending-new', -100, pending: true),
        tx('pending-old', -100, pending: true, date: oldDate),
      ],
    );
    await select([first]);
    await repository.importBankSnapshot(batch([first], next: 'c1'));
    final originalId = (await repository.transactions(all)).entries.first.id;
    await repository.importBankSnapshot(
      batch(
        [
          account(entries: [tx('posted-different-id', -100)]),
        ],
        next: 'c2',
        expected: 'c1',
        tick: 1,
      ),
    );
    expect(
      (await repository.report(all)).pendingCount,
      2,
    ); // Delta absence is not removal.
    await repository.importBankSnapshot(
      batch(
        [
          account(complete: true, entries: [tx('posted-different-id', -100)]),
        ],
        next: 'c3',
        expected: 'c2',
        tick: 2,
        start: DateTime(today.year, today.month, today.day - 5),
      ),
    );
    final entries = (await repository.transactions(all)).entries;
    expect(entries.length, 2);
    expect(entries.where((e) => e.isPending).single.occurredOn, oldDate);
    expect(
      entries.singleWhere((e) => !e.isPending).id,
      isNot(originalId),
    ); // No fuzzy merging.
    expect((await repository.report(all)).expenseMinor, 100);
  });

  test('explicit removals apply outside recent windows and posted absence never removes history', () async {
    final old = tx(
      'old-posted',
      -450,
      date: DateTime(today.year, today.month, today.day - 90),
    );
    await select([account()]);
    await repository.importBankSnapshot(
      batch([
        account(entries: [old]),
      ], next: 'c1'),
    );
    await repository.importBankSnapshot(
      batch([account(complete: true)], next: 'c2', expected: 'c1', tick: 1),
    );
    expect((await repository.transactions(all)).entries.length, 1);
    await repository.importBankSnapshot(
      batch(
        [
          account(removed: ['old-posted']),
        ],
        next: 'c3',
        expected: 'c2',
        tick: 2,
        start: DateTime(today.year, today.month, today.day - 5),
      ),
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    expect((await repository.report(all)).expenseMinor, 0);
  });

  test(
    'ambiguous card payments/refunds stay out of totals until classified',
    () async {
      await select([account(kind: AccountKind.creditCard)]);
      await repository.importBankSnapshot(
        batch([
          account(
            kind: AccountKind.creditCard,
            balance: -9000,
            entries: [
              tx('purchase', -2000),
              tx('payment', 1000, description: 'Payment received'),
              tx('refund', 500, description: 'Merchant refund'),
              tx('authorization', 0, pending: true),
            ],
          ),
        ], next: 'c1'),
      );
      var report = await repository.report(all);
      expect(report.incomeMinor, 0);
      expect(report.expenseMinor, 2000);
      expect(report.reviewCount, 2);
      final entries = (await repository.transactions(all)).entries;
      await repository.classifyImportedEntry(
        entries.singleWhere((e) => e.payee == 'Payment received').id,
        kind: FlowKind.transfer,
        category: 'Credit card payment',
      );
      await repository.classifyImportedEntry(
        entries.singleWhere((e) => e.payee == 'Merchant refund').id,
        kind: FlowKind.expense,
        category: 'Shopping',
      );
      report = await repository.report(all);
      expect(report.reviewCount, 0);
      expect(report.incomeMinor, 0);
      expect(report.expenseMinor, 1500);
      expect(report.transferCount, 1);
      expect((await repository.getAccounts()).single.balanceMinor, -9000);
      final accountId = (await repository.getAccounts()).single.id;
      final purchaseId = entries.singleWhere((e) => e.amountMinor == -2000).id;
      await expectLater(repository.deleteEntry(purchaseId), throwsStateError);
      await expectLater(
        repository.updateEntry(
          purchaseId,
          accountId: accountId,
          occurredOn: today,
          payee: 'Tampered',
          category: 'Bad',
          kind: FlowKind.expense,
          amountMinor: -1,
        ),
        throwsStateError,
      );
      await expectLater(
        repository.addEntry(
          accountId: accountId,
          occurredOn: today,
          payee: 'Manual duplicate',
          category: 'Bad',
          kind: FlowKind.expense,
          amountMinor: -1,
        ),
        throwsStateError,
      );
      await repository.addAccount(
        name: 'Manual',
        institution: '',
        kind: AccountKind.cash,
        openingBalanceMinor: 0,
      );
      final manual = (await repository.getAccounts()).singleWhere(
        (a) => !a.isLinked,
      );
      await expectLater(
        repository.addTransfer(
          fromAccountId: manual.id,
          toAccountId: accountId,
          occurredOn: today,
          amountMinor: 1,
        ),
        throwsStateError,
      );
    },
  );

  test('account type confirmation clears ordinary review flags without overwriting user choices', () async {
    await select([account(kind: null)]);
    await repository.importBankSnapshot(
      batch([
        account(
          kind: null,
          entries: [
            tx('expense', -100),
            tx('income', 500, description: 'Employer'),
          ],
        ),
      ], next: 'c1'),
    );
    expect((await repository.report(all)).reviewCount, 2);
    final entries = (await repository.transactions(all)).entries;
    final income = entries.singleWhere((e) => e.amountMinor == 500);
    await repository.classifyImportedEntry(
      income.id,
      kind: FlowKind.expense,
      category: 'My refund',
    );
    await repository.setLinkedAccountKind(
      (await repository.getAccounts()).single.id,
      AccountKind.checking,
    );
    expect((await repository.report(all)).reviewCount, 0);
    expect((await repository.report(all)).expenseMinor, -400);
    expect(
      (await repository.transactions(all)).entries
          .singleWhere((e) => e.id == income.id)
          .category,
      'My refund',
    );
    expect((await repository.getAccounts()).single.needsReview, isFalse);
  });

  test('connection/account namespaces isolate provider IDs; disconnect keeps history', () async {
    final snapshot = account(entries: [tx('reused-id', -100)]);
    await select([snapshot]);
    await select([snapshot], connection: 'item-2');
    await repository.importBankSnapshot(batch([snapshot], next: 'c1'));
    await repository.importBankSnapshot(
      batch([snapshot], connection: 'item-2', next: 'c1'),
    );
    expect((await repository.getBankSyncStates()).length, 2);
    expect((await repository.getAccounts()).length, 2);
    expect((await repository.report(all)).expenseMinor, 200);
    await repository.disconnectBank('item-1');
    await expectLater(
      repository.importBankSnapshot(
        batch([snapshot], next: 'c2', expected: 'c1', tick: 1),
      ),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries.length, 2);
    expect((await repository.getBankSyncState('item-1')).enabled, isFalse);
  });

  test('type changes through selection reclassify old rows even with an empty delta', () async {
    final initial = account(
      kind: null,
      entries: [
        tx('purchase', -100),
        tx('deposit', 500, description: 'Employer'),
      ],
    );
    await select([initial]);
    await repository.importBankSnapshot(batch([initial], next: 'c1'));
    expect((await repository.report(all)).reviewCount, 2);
    final purchase = (await repository.transactions(all)).entries
        .singleWhere((e) => e.amountMinor == -100);
    await repository.classifyImportedEntry(
      purchase.id,
      kind: FlowKind.expense,
      category: 'My category',
      note: 'Keep this',
    );
    await repository.saveBankConnectionSelection(
      'item-1',
      accountKeys: {initial.accountKey},
      accountKinds: {initial.accountKey: AccountKind.checking},
    );
    await repository.importBankSnapshot(
      batch([account(kind: null)], expected: 'c1', next: 'c1', tick: 1),
    );
    expect((await repository.report(all)).reviewCount, 0);
    expect((await repository.report(all)).incomeMinor, 500);
    final saved = (await repository.transactions(all)).entries
        .singleWhere((e) => e.id == purchase.id);
    expect(saved.category, 'My category');
    expect(saved.note, 'Keep this');
  });

  test('v1 migration preserves manual records and requires explicit plaintext test mode', () async {
    await repository.close();
    final legacyPath =
        '${directory.path}${Platform.pathSeparator}legacy.sqlite';
    final legacy = sqlite3.open(legacyPath);
    legacy.execute('''
      CREATE TABLE accounts(id TEXT PRIMARY KEY,name TEXT,institution TEXT,kind TEXT,currency TEXT,opening_minor INTEGER);
      CREATE TABLE ledger(id TEXT PRIMARY KEY,account_id TEXT REFERENCES accounts(id),occurred_on TEXT,payee TEXT,category TEXT,
        kind TEXT,amount_minor INTEGER,note TEXT,is_pending INTEGER,transfer_group TEXT);
      INSERT INTO accounts VALUES ('manual','My account','','checking','USD',10000);
      INSERT INTO ledger VALUES ('old','manual','2024-01-02','Old purchase','Food','expense',-150,'Keep note',0,NULL);
      PRAGMA application_id = 1128680535;
      PRAGMA user_version = 1;
    ''');
    legacy.close();
    await expectLater(FinanceRepository.open(legacyPath), throwsStateError);
    repository = await FinanceRepository.open(
      legacyPath,
      allowPlaintextForTesting: true,
    );
    expect((await repository.getAccounts()).single.balanceMinor, 9850);
    expect(
      (await repository.transactions(all)).entries.single.note,
      'Keep note',
    );
    expect((await repository.report(all)).expenseMinor, 150);
    expect((await repository.getBankSyncStates()), isEmpty);
  });

  test('account balances reconcile mixed manual, imported, pending and retired signed entries', () async {
    for (final entry in [
      ('Manual', 5000),
      ('Destination', -100),
      ('Empty', 77),
    ]) {
      await repository.addAccount(
        name: entry.$1,
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: entry.$2,
      );
    }
    final manual = (await repository.getAccounts()).singleWhere(
      (a) => a.name == 'Manual',
    );
    final destination = (await repository.getAccounts()).singleWhere(
      (a) => a.name == 'Destination',
    );
    for (final value in [-1000, 200]) {
      await repository.addEntry(
        accountId: manual.id,
        occurredOn: today,
        payee: 'Manual purchase/refund',
        category: 'Shopping',
        kind: FlowKind.expense,
        amountMinor: value,
      );
    }
    await repository.addEntry(
      accountId: manual.id,
      occurredOn: today,
      payee: 'Pending',
      category: 'Shopping',
      kind: FlowKind.expense,
      amountMinor: -999,
      isPending: true,
    );
    await repository.addTransfer(
      fromAccountId: manual.id,
      toAccountId: destination.id,
      occurredOn: today,
      amountMinor: 300,
    );
    final bank = account(
      balance: 54321,
      entries: [
        tx('purchase', -1000),
        tx('refund', 200, hint: FlowKind.expense),
        tx('transfer', -500, hint: FlowKind.transfer),
        tx('pending', -9000, pending: true),
        tx('removed-purchase', -300),
        tx('removed-refund', 50, hint: FlowKind.expense),
        tx('removed-pending', -600, pending: true),
      ],
    );
    await select([bank]);
    await repository.importBankSnapshot(batch([bank], next: 'c1'));
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.isLinked)
          .ledgerBalanceMinor,
      -1550,
    );
    await repository.importBankSnapshot(
      batch(
        [
          account(
            balance: 54321,
            removed: ['removed-purchase', 'removed-refund', 'removed-pending'],
          ),
        ],
        expected: 'c1',
        next: 'c2',
        tick: 1,
      ),
    );
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    final balances = await repository.getAccounts();
    expect(balances.singleWhere((a) => a.name == 'Manual').balanceMinor, 3900);
    expect(
      balances.singleWhere((a) => a.name == 'Destination').balanceMinor,
      200,
    );
    expect(balances.singleWhere((a) => a.name == 'Empty').balanceMinor, 77);
    final linked = balances.singleWhere((a) => a.isLinked);
    expect(linked.balanceMinor, 54321);
    expect(linked.reportedBalanceMinor, 54321);
    expect(linked.ledgerBalanceMinor, -1300);
  });
}
