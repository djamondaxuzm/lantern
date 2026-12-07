import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late String path, firstAccount, secondAccount;
  late FinanceRepository repository;
  final date = DateTime(2025, 1, 2), all = DateRange();
  var nextPayee = 0, tick = 0;
  String? cursor;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-integrity-test-',
    );
    path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    for (final name in ['First', 'Second']) {
      await repository.addAccount(
        name: name,
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 0,
      );
    }
    final accounts = await repository.getAccounts();
    firstAccount = accounts.singleWhere((a) => a.name == 'First').id;
    secondAccount = accounts.singleWhere((a) => a.name == 'Second').id;
    nextPayee = 0;
    tick = 0;
    cursor = null;
  });
  tearDown(() async {
    await repository.close();
    expect(directory.parent.absolute.path, Directory.systemTemp.absolute.path);
    expect(
      directory.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .last
          .startsWith('lantern-integrity-test-'),
      isTrue,
    );
    await directory.delete(recursive: true);
  });
  Future<List<LedgerEntry>> entries() =>
      repository.transactions(all, limit: 500).then((p) => p.entries);
  Future<String> add(
    int amount, {
    String? account,
    FlowKind kind = FlowKind.expense,
    bool pending = false,
    DateTime? on,
  }) async {
    final payee = 'Synthetic ${nextPayee++}';
    await repository.addEntry(
      accountId: account ?? firstAccount,
      occurredOn: on ?? date,
      payee: payee,
      category: 'Original',
      kind: kind,
      amountMinor: amount,
      isPending: pending,
    );
    return (await entries()).singleWhere((e) => e.payee == payee).id;
  }

  Future<void> edit(
    String id,
    int amount, {
    String note = '',
    String category = 'Original',
  }) async {
    final e = (await entries()).singleWhere((e) => e.id == id);
    await repository.updateEntry(
      id,
      accountId: e.accountId,
      occurredOn: e.occurredOn,
      payee: e.payee,
      category: category,
      kind: e.kind,
      amountMinor: amount,
      note: note,
      isPending: e.isPending,
    );
  }

  Future<ChangeHistoryEntry> lastAction(String action) async =>
      (await repository.listChangeHistory()).firstWhere(
        (h) => h.action == action,
      );
  BankTransactionSnapshot bankTx(
    String id,
    int amount, {
    FlowKind? kind,
    DateTime? on,
    String? payee,
  }) => BankTransactionSnapshot(
    id: id,
    occurredOn: on ?? date,
    amountMinor: amount,
    description: payee ?? 'Bank $id',
    kindHint: kind ?? (amount < 0 ? FlowKind.expense : FlowKind.income),
  );
  BankAccountSnapshot bank(
    String id,
    List<BankTransactionSnapshot> rows, {
    List<String> removed = const [],
  }) => BankAccountSnapshot(
    id: id,
    name: 'Linked $id',
    institution: 'Synthetic bank',
    currency: 'USD',
    kind: AccountKind.checking,
    balanceMinor: id == 'a' ? 50000 : 10000,
    balanceAt: DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 5))
        .add(Duration(seconds: tick)),
    transactions: rows,
    transactionsComplete: false,
    removedTransactionIds: removed,
  );
  Future<void> sync(List<BankAccountSnapshot> accounts) async {
    if (cursor == null)
      await repository.saveBankConnectionSelection(
        'item',
        accountKeys: accounts.map((a) => a.accountKey).toSet(),
      );
    tick++;
    final next = 'cursor-$tick';
    await repository.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'item',
        accounts: accounts,
        requestedFrom: DateTime(1900),
        requestedTo: DateTime.now().add(const Duration(days: 1)),
        fetchedAt: DateTime.now()
            .toUtc()
            .subtract(const Duration(minutes: 4))
            .add(Duration(seconds: tick)),
        expectedCursor: cursor,
        nextCursor: next,
      ),
    );
    cursor = next;
  }

  test('statement anchors include exact posted period movement without creating balancing transactions', () async {
    await add(-999, on: DateTime(2025, 1, 1));
    final expense = await add(-1000);
    await add(2000, kind: FlowKind.income);
    await add(-900, pending: true);
    final before = (await entries()).length;
    final p = await repository.previewReconciliation(
      accountId: firstAccount,
      startOn: date,
      asOf: date,
      openingBalanceMinor: 50000,
      statementBalanceMinor: 51000,
    );
    expect(
      [
        p.postedActivityMinor,
        p.expectedBalanceMinor,
        p.differenceMinor,
        p.postedCount,
        p.pendingCount,
      ],
      [1000, 51000, 0, 2, 1],
    );
    await repository.saveReconciliation(
      p.id,
      note: 'Statement opening balance supplied explicitly',
    );
    expect((await repository.listReconciliations()).single.isCurrent, isTrue);
    expect((await entries()).length, before);
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.id == firstAccount)
          .balanceMinor,
      1,
    );
    final stale = await repository.previewReconciliation(
      accountId: firstAccount,
      startOn: date,
      asOf: date,
      openingBalanceMinor: 50000,
      statementBalanceMinor: 51000,
    );
    await edit(expense, -1100);
    await expectLater(
      repository.saveReconciliation(stale.id),
      throwsStateError,
    );
    expect((await repository.listReconciliations()).single.isCurrent, isFalse);
    final mismatch = await repository.previewReconciliation(
      accountId: firstAccount,
      startOn: date,
      asOf: date,
      openingBalanceMinor: 50000,
      statementBalanceMinor: 51000,
    );
    expect(mismatch.differenceMinor, 100);
    await expectLater(
      repository.saveReconciliation(mismatch.id),
      throwsStateError,
    );
  });

  test(
    'splits conserve signed amounts and restore through manual delete undo',
    () async {
      final id = await add(-10001);
      final balance = (await repository.getAccounts())
          .singleWhere((a) => a.id == firstAccount)
          .balanceMinor;
      await expectLater(
        repository.setTransactionSplits(id, [
          const TransactionSplit(category: 'One', amountMinor: -5000),
          const TransactionSplit(category: 'Two', amountMinor: -5000),
        ]),
        throwsStateError,
      );
      await expectLater(
        repository.setTransactionSplits(id, [
          const TransactionSplit(category: 'One', amountMinor: -11001),
          const TransactionSplit(category: 'Two', amountMinor: 1000),
        ]),
        throwsStateError,
      );
      await repository.setTransactionSplits(id, [
        const TransactionSplit(category: 'Food', amountMinor: -6000),
        const TransactionSplit(category: 'Home', amountMinor: -4001),
      ]);
      var report = await repository.report(all);
      expect(report.expenseMinor, 10001);
      expect(
        {for (final c in report.categories) c.category: c.amountMinor},
        {'Food': 6000, 'Home': 4001},
      );
      expect(
        (await repository.getAccounts())
            .singleWhere((a) => a.id == firstAccount)
            .balanceMinor,
        balance,
      );
      expect((await entries()).single.splitCount, 2);
      await expectLater(edit(id, -10002), throwsStateError);
      await repository.deleteEntry(id);
      final deletion = await lastAction('manualDelete');
      expect(deletion.label, contains('Synthetic 0'));
      expect(deletion.label, contains('-\$100.01'));
      expect(deletion.label, contains('First'));
      expect(await repository.undoChange(deletion.id), 1);
      final detail = await repository.getTransactionSplits(id);
      expect(detail.splits.map((s) => s.amountMinor), [-6000, -4001]);
      expect(detail.isCurrent, isTrue);
      report = await repository.report(all);
      expect(report.expenseMinor, 10001);
      final refund = await add(301);
      await repository.setTransactionSplits(refund, [
        const TransactionSplit(category: 'Food', amountMinor: 100),
        const TransactionSplit(category: 'Home', amountMinor: 201),
      ]);
      expect((await repository.report(all)).expenseMinor, 9700);
    },
  );

  test('reviewed matching uses two existing rows, rejects stale candidates and restores classifications', () async {
    final out = await add(-500),
        incoming = await add(
          500,
          account: secondAccount,
          kind: FlowKind.income,
        );
    await add(500); // Same account must not be a candidate.
    await add(500, account: secondAccount, pending: true);
    await add(500, account: secondAccount, on: DateTime(2025, 1, 10));
    final candidates = await repository.transferCandidates(out);
    expect(candidates.map((c) => c.entry.id), [incoming]);
    final stale = await repository.previewTransferMatch(out, incoming);
    await edit(incoming, 500, note: 'A separate edit');
    await expectLater(
      repository.confirmTransferMatch(stale.id),
      throwsStateError,
    );
    final p = await repository.previewTransferMatch(out, incoming);
    final before = (await entries()).length;
    final balances = {
      for (final a in await repository.getAccounts()) a.id: a.balanceMinor,
    };
    final match = await repository.confirmTransferMatch(p.id);
    expect((await entries()).length, before);
    expect({
      for (final a in await repository.getAccounts()) a.id: a.balanceMinor,
    }, balances);
    expect((await repository.report(all)).transferCount, 1);
    await expectLater(repository.deleteEntry(out), throwsStateError);
    final listed = (await repository.listTransferMatches()).single;
    expect(listed.amountMinor, 500);
    expect(listed.firstLabel, contains('First'));
    expect(listed.first, isNotNull);
    await repository.unmatchTransfer(match);
    expect(
      (await entries()).singleWhere((e) => e.id == out).kind,
      FlowKind.expense,
    );
    expect(
      (await entries()).singleWhere((e) => e.id == incoming).kind,
      FlowKind.income,
    );
    expect((await repository.report(all)).transferCount, 0);
  });

  test('identical bank refresh preserves verification and provider corrections invalidate matching safely', () async {
    await sync([
      bank('a', [bankTx('out', -1000)]),
      bank('b', [bankTx('in', 1000)]),
    ]);
    final a = (await entries()).singleWhere((e) => e.payee == 'Bank out');
    final b = (await entries()).singleWhere((e) => e.payee == 'Bank in');
    final matchPreview = await repository.previewTransferMatch(a.id, b.id);
    await repository.confirmTransferMatch(matchPreview.id);
    final statement = await repository.previewReconciliation(
      accountId: a.accountId,
      startOn: date,
      asOf: date,
      openingBalanceMinor: 9000,
      statementBalanceMinor: 8000,
    );
    await repository.saveReconciliation(statement.id);
    await sync([
      bank('a', [bankTx('out', -1000)]),
      bank('b', [bankTx('in', 1000)]),
    ]);
    expect((await repository.listReconciliations()).single.isCurrent, isTrue);
    expect((await repository.listTransferMatches()).single.isCurrent, isTrue);
    expect((await repository.report(all)).transferCount, 1);
    await sync([
      bank('a', [bankTx('out', -1100)]),
      bank('b', []),
    ]);
    final rows = await entries();
    expect(rows.length, 2);
    expect(rows.every((e) => e.needsReview), isTrue);
    expect(rows.every((e) => e.integrityWarning != null), isTrue);
    expect((await repository.listTransferMatches()).single.isCurrent, isFalse);
    expect((await repository.listReconciliations()).single.isCurrent, isFalse);
    expect((await repository.report(all)).reviewCount, 2);
    expect((await repository.report(all)).transferCount, 0);
    await repository.classifyImportedEntry(
      a.id,
      kind: FlowKind.expense,
      category: 'Reviewed',
    );
    expect(
      (await entries()).singleWhere((e) => e.id == a.id).needsReview,
      isFalse,
    );
    await sync([
      bank('a', [], removed: ['out']),
      bank('b', []),
    ]);
    expect((await repository.listTransferMatches()).single.first, isNull);
    expect(
      (await repository.listTransferMatches()).single.firstLabel,
      contains('Bank out'),
    );
  });

  test('bank amount correction retains split draft but uses the full corrected parent amount', () async {
    await sync([
      bank('a', [bankTx('purchase', -1000)]),
    ]);
    final id = (await entries()).single.id;
    await repository.setTransactionSplits(id, [
      const TransactionSplit(category: 'Food', amountMinor: -600),
      const TransactionSplit(category: 'Home', amountMinor: -400),
    ]);
    expect((await repository.report(all)).expenseMinor, 1000);
    await sync([
      bank('a', [bankTx('purchase', -1200)]),
    ]);
    final detail = await repository.getTransactionSplits(id);
    expect(detail.isCurrent, isFalse);
    expect(detail.splits.fold<int>(0, (s, e) => s + e.amountMinor), -1000);
    final entry = (await entries()).single;
    expect(entry.isSplitCurrent, isFalse);
    final report = await repository.report(all);
    expect(report.expenseMinor, 1200);
    expect(report.categories.single.amountMinor, 1200);
    expect(report.categories.single.category, entry.category);
    await sync([
      bank('a', [
        BankTransactionSnapshot(
          id: 'purchase',
          occurredOn: date,
          amountMinor: 1200,
          description: 'Refund',
        ),
      ]),
    ]);
    expect((await entries()).single.needsReview, isTrue);
    // An already invalid split must not trap the user between a classification
    // requirement and a split editor that requires reviewed classification.
    await repository.classifyImportedEntry(
      id,
      kind: FlowKind.expense,
      category: 'Refund',
    );
    expect((await repository.report(all)).expenseMinor, -1200);
    await repository.setTransactionSplits(id, [
      const TransactionSplit(category: 'Food', amountMinor: 600),
      const TransactionSplit(category: 'Home', amountMinor: 600),
    ]);
    expect((await repository.getTransactionSplits(id)).isCurrent, isTrue);
  });

  test('manual undo supports a trusted chain but rejects cross-window stale edits and statement dependencies', () async {
    final id = await add(-100);
    final creation = await lastAction('manualAdd');
    expect(creation.label, contains('Synthetic 0'));
    expect(creation.label, contains('-\$1.00'));
    expect(creation.label, contains('First'));
    await edit(id, -200);
    final firstEdit = await lastAction('manualEdit');
    expect(firstEdit.label, contains('-\$2.00'));
    await edit(id, -300);
    final secondEdit = await lastAction('manualEdit');
    await expectLater(repository.undoChange(firstEdit.id), throwsStateError);
    await repository.undoChange(secondEdit.id);
    await repository.undoChange(firstEdit.id);
    expect((await entries()).single.amountMinor, -100);
    final other = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    try {
      final row = (await entries()).single;
      await other.updateEntry(
        id,
        accountId: firstAccount,
        occurredOn: date,
        payee: row.payee,
        category: 'Other window',
        kind: FlowKind.expense,
        amountMinor: -100,
      );
      await expectLater(repository.undoChange(creation.id), throwsStateError);
      expect((await entries()).single.category, 'Other window');
    } finally {
      await other.close();
    }
    final newId = await add(-500);
    final newCreation = await lastAction('manualAdd');
    final statement = await repository.previewReconciliation(
      accountId: firstAccount,
      startOn: date,
      asOf: date,
      openingBalanceMinor: 10000,
      statementBalanceMinor: 9400,
    );
    await repository.saveReconciliation(statement.id);
    await expectLater(repository.undoChange(newCreation.id), throwsStateError);
    expect((await entries()).any((e) => e.id == newId), isTrue);
  });

  test('undo CSV batch retains exact replay receipts and rejects edits until safely undone', () async {
    const source =
        'Date,Payee,Amount\n2025-01-02,One,-1.00\n2025-01-02,Two,-2.00\n';
    final document = await repository.inspectCsv(
      Uint8List.fromList(utf8.encode(source)),
    );
    const mapping = CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      amountColumn: 2,
      dateFormat: CsvDateFormat.iso,
    );
    final p = await repository.previewCsvImport(
      document,
      accountId: firstAccount,
      mapping: mapping,
    );
    await repository.commitCsvImport(p.id, selectedRows: {2, 3});
    final imported = await lastAction('csvImport');
    final id = (await entries()).first.id;
    await repository.classifyCsvEntry(
      id,
      kind: FlowKind.expense,
      category: 'Changed',
    );
    final classified = await lastAction('csvClassify');
    await expectLater(repository.undoChange(imported.id), throwsStateError);
    await repository.undoChange(classified.id);
    expect(await repository.undoChange(imported.id), 2);
    expect(await entries(), isEmpty);
    final replay = await repository.previewCsvImport(
      document,
      accountId: firstAccount,
      mapping: mapping,
    );
    expect(replay.replayCount, 2);
    expect(
      (await repository.commitCsvImport(
        replay.id,
        selectedRows: {2, 3},
      )).inserted,
      0,
    );
    final raw = sqlite3.open(path);
    try {
      expect(
        raw
            .select(
              'SELECT COUNT(*) AS n FROM csv_import_rows WHERE ledger_id IS NULL',
            )
            .single['n'],
        2,
      );
    } finally {
      raw.close();
    }
  });

  test('failed transfer-delete undo rolls back all restored rows and remains retryable', () async {
    await repository.addTransfer(
      fromAccountId: firstAccount,
      toAccountId: secondAccount,
      occurredOn: date,
      amountMinor: 400,
    );
    final rows = await entries();
    await repository.deleteEntry(rows.first.id);
    final deletion = await lastAction('manualDelete');
    final reject = rows.map((e) => e.id).toList()..sort();
    final raw = sqlite3.open(path);
    try {
      raw.execute(
        "CREATE TRIGGER synthetic_undo_failure BEFORE INSERT ON ledger WHEN NEW.id='${reject.last}' BEGIN SELECT RAISE(ABORT,'Synthetic undo failure'); END",
      );
      await expectLater(repository.undoChange(deletion.id), throwsStateError);
      expect(await entries(), isEmpty);
      expect(
        (await repository.listChangeHistory())
            .singleWhere((h) => h.id == deletion.id)
            .undoneAt,
        isNull,
      );
      raw.execute('DROP TRIGGER synthetic_undo_failure');
      expect(await repository.undoChange(deletion.id), 2);
      expect((await repository.report(all)).transferCount, 1);
      expect(
        (await repository.getAccounts()).map((a) => a.balanceMinor).toSet(),
        {-400, 400},
      );
    } finally {
      raw.close();
    }
  });

  test('reopening rejects altered revision triggers, financial views and views impersonating tables', () async {
    await add(-321);
    await repository.close();
    var raw = sqlite3.open(path);
    final original =
        raw
                .select(
                  "SELECT sql FROM sqlite_master WHERE name='integrity_ledger_update'",
                )
                .single['sql']
            as String;
    raw.execute('DROP TRIGGER integrity_ledger_update');
    raw.execute(
      'CREATE TRIGGER integrity_ledger_update AFTER UPDATE ON ledger BEGIN SELECT 1; END',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    raw = sqlite3.open(path);
    expect(
      raw.select('SELECT amount_minor FROM ledger').single['amount_minor'],
      -321,
    );
    expect(
      raw
          .select(
            "SELECT sql FROM sqlite_master WHERE name='integrity_ledger_update'",
          )
          .single['sql'],
      contains('SELECT 1'),
    );
    raw.execute('DROP TRIGGER integrity_ledger_update');
    raw.execute(original);
    final originalView =
        raw
                .select(
                  "SELECT sql FROM sqlite_master WHERE name='ledger_allocations'",
                )
                .single['sql']
            as String;
    raw.execute('DROP VIEW ledger_allocations');
    // This remains a syntactically valid view with the expected columns, but
    // duplicates every allocation and would double category totals.
    raw.execute(
      '$originalView UNION ALL SELECT l.id,NULL,l.account_id,l.occurred_on,l.payee,l.category,l.kind,l.amount_minor,l.note,l.is_pending,l.transfer_group,l.is_imported,l.needs_review FROM ledger_read l',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    raw = sqlite3.open(path);
    expect(
      raw.select('SELECT COUNT(*) AS n FROM ledger_allocations').single['n'],
      2,
    );
    raw.execute('DROP VIEW ledger_allocations');
    raw.execute(originalView);
    raw.execute('DROP TABLE ledger_revisions');
    raw.execute(
      'CREATE VIEW ledger_revisions AS SELECT id AS ledger_id,1 AS revision FROM ledger',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    raw = sqlite3.open(path);
    expect(
      raw.select('SELECT amount_minor FROM ledger').single['amount_minor'],
      -321,
    );
    expect(raw.select('PRAGMA user_version').single['user_version'], currentFinanceSchemaVersion);
    raw.close();
  });

  test('v5 migration preserves data and custom objects and atomically rejects a schema collision', () async {
    await add(-321);
    await repository.close();
    var raw = sqlite3.open(path);
    makeVersion5Fixture(raw);
    raw.execute(
      'CREATE VIEW synthetic_custom_view AS SELECT id,amount_minor FROM ledger',
    );
    raw.execute(
      "CREATE TABLE statement_reconciliations(marker TEXT); INSERT INTO statement_reconciliations VALUES('keep me')",
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    raw = sqlite3.open(path);
    expect(raw.select('PRAGMA user_version').single['user_version'], 5);
    expect(
      raw
          .select('SELECT marker FROM statement_reconciliations')
          .single['marker'],
      'keep me',
    );
    expect(
      raw
          .select('SELECT amount_minor FROM synthetic_custom_view')
          .single['amount_minor'],
      -321,
    );
    expect(
      raw.select("SELECT 1 FROM sqlite_master WHERE name='ledger_revisions'"),
      isEmpty,
    );
    raw.execute('DROP TABLE statement_reconciliations');
    raw.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    expect((await entries()).single.amountMinor, -321);
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.id == firstAccount)
          .balanceMinor,
      -321,
    );
    expect(await repository.listChangeHistory(), isEmpty);
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    expect((await entries()).single.amountMinor, -321);
  });
}
