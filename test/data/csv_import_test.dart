import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/csv_codec.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late FinanceRepository repository;
  late String path, account;
  final all = DateRange();
  const mapping = CsvColumnMapping(
    dateColumn: 0,
    payeeColumn: 1,
    amountColumn: 2,
    dateFormat: CsvDateFormat.iso,
  );
  Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));
  Future<CsvImportPreview> preview(
    String text, {
    CsvColumnMapping columns = mapping,
    Map<int, CsvRowClassification> classifications = const {},
  }) async => repository.previewCsvImport(
    await repository.inspectCsv(bytes(text)),
    accountId: account,
    mapping: columns,
    classifications: classifications,
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-csv-test-');
    path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    await repository.addAccount(
      name: 'Synthetic checking',
      institution: 'Synthetic bank',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    account = (await repository.getAccounts()).single.id;
  });
  tearDown(() async {
    await repository.close();
    await directory.delete(recursive: true);
  });

  test('CSV preserves quoted multiline fields and validates money/date syntax without guessing', () {
    final rows = decodeCsv(
      bytes(
        '\uFEFFDate,Name,Amount\r\n2025-01-02,"A, B\nC ""quoted""","(1,234.56)"\r\n',
      ),
    );
    expect(rows[1][1], 'A, B\nC "quoted"');
    expect(parseCsvMoney(rows[1][2]), -123456);
    expect(parseCsvMoney('-\$1,000.01'), -100001);
    for (final value in [
      '1,23.00',
      '12,345,67',
      '1e3',
      'NaN',
      '1.234',
      '(-1)',
      '--1',
    ]) {
      expect(() => parseCsvMoney(value), throwsFormatException, reason: value);
    }
    expect(parseCsvDate('01/02/2025', CsvDateFormat.us), DateTime(2025, 1, 2));
    expect(parseCsvDate('01/02/2025', CsvDateFormat.eu), DateTime(2025, 2, 1));
    for (final value in [
      '2025-02-29',
      '2024-02-31',
      '25-01-02',
      '2025-13-01',
    ]) {
      expect(
        () => parseCsvDate(value, CsvDateFormat.iso),
        throwsFormatException,
      );
    }
    for (final source in [
      'a,b\n"unterminated,b',
      'a,b\n"ok"x,b',
      'a,b\nx"bad,b',
    ]) {
      expect(() => decodeCsv(bytes(source)), throwsFormatException);
    }
    expect(
      () => decodeCsv(Uint8List.fromList([0xFF, 0xFE])),
      throwsFormatException,
    );
  });

  test('selected atomic import preserves equal charges, preview review and exact file receipts through reopen/deletion', () async {
    const source =
        'Date,Payee,Amount\n2025-01-02,Employer,1000.00\n2025-01-03,Store,-10.00\n2025-01-03,Store,-10.00\n2025-01-04,Refund,2.00\n2025-01-05,Transfer,-100.00\n';
    var p = await preview(source);
    expect(p.rows[1].duplicateCandidateCount, 1);
    expect(p.rows[2].duplicateCandidateCount, 1);
    expect(p.reviewCount, 2);
    await expectLater(
      repository.commitCsvImport(
        p.id,
        selectedRows: {2, 3, 4, 5, 6},
        acceptedDuplicateRows: {3, 4},
      ),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    p = await preview(
      source,
      classifications: {
        5: const CsvRowClassification(
          kind: FlowKind.expense,
          category: 'Shopping',
        ),
        6: const CsvRowClassification(kind: FlowKind.transfer),
      },
    );
    await expectLater(
      repository.commitCsvImport(p.id, selectedRows: {2, 3, 4, 5, 6}),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    final imported = await repository.commitCsvImport(
      p.id,
      selectedRows: {2, 3, 4, 5, 6},
      acceptedDuplicateRows: {3, 4},
    );
    expect(imported.inserted, 5);
    var report = await repository.report(all);
    expect(report.incomeMinor, 100000);
    expect(report.expenseMinor, 1800);
    expect(report.transferCount, 1);
    expect((await repository.getAccounts()).single.balanceMinor, 88200);
    expect(
      (await repository.commitCsvImport(
        p.id,
        selectedRows: {2, 3, 4, 5, 6},
      )).skippedReplay,
      5,
    );
    await repository.deleteEntry(
      (await repository.transactions(all)).entries.first.id,
    );
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    p = await preview(source);
    expect(p.replayCount, 5);
    expect(p.reviewCount, 0);
    expect(
      (await repository.commitCsvImport(
        p.id,
        selectedRows: {2, 3, 4, 5, 6},
      )).inserted,
      0,
    );
    expect((await repository.transactions(all)).entries.length, 4);
  });

  test('debit/credit, pending, kind hints and invalid rows are explicit; stale duplicate preview fails atomically', () async {
    const columns = CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      debitColumn: 2,
      creditColumn: 3,
      statusColumn: 4,
      kindColumn: 5,
      dateFormat: CsvDateFormat.us,
    );
    final p = await preview(
      'Date,Payee,Debit,Credit,Status,Kind\n01/02/2025,Pending charge,10,,pending,expense\n01/03/2025,Refund,,3,posted,refund\n01/03/2025,Wrong,1,2,posted,expense\n01/04/2025,Missing amount,,,posted,expense\n',
      columns: columns,
    );
    expect(p.rows[2].errors, isNotEmpty);
    expect(p.rows[3].errors, contains('A debit or credit amount is required.'));
    await expectLater(
      repository.commitCsvImport(p.id, selectedRows: {2, 3, 4}),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    await repository.commitCsvImport(p.id, selectedRows: {2, 3});
    expect((await repository.report(all)).pendingCount, 1);
    expect((await repository.report(all)).expenseMinor, -300);
    expect((await repository.getAccounts()).single.balanceMinor, 300);
    final stale = await preview(
      'Date,Payee,Amount\n2025-02-01,Repeated store,-5.00\n2025-02-02,Other,-1.00\n',
    );
    await repository.addEntry(
      accountId: account,
      occurredOn: DateTime(2025, 2, 1),
      payee: 'Repeated store',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -500,
    );
    await expectLater(
      repository.commitCsvImport(stale.id, selectedRows: {2, 3}),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries.length, 3);
  });

  test('CSV SQL failure rolls back rows and receipts; linked accounts cannot accept CSV imports', () async {
    final p = await preview(
      'Date,Payee,Amount\n2025-01-01,Valid,-1\n2025-01-02,Fail,-2\n',
    );
    final raw = sqlite3.open(path);
    raw.execute(
      "CREATE TRIGGER csv_failure BEFORE INSERT ON ledger WHEN NEW.payee='Fail' BEGIN SELECT RAISE(ABORT,'synthetic'); END",
    );
    raw.close();
    await expectLater(
      repository.commitCsvImport(p.id, selectedRows: {2, 3}),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    expect(
      (await preview(
        'Date,Payee,Amount\n2025-01-01,Valid,-1\n2025-01-02,Fail,-2\n',
      )).replayCount,
      0,
    );
    final snapshot = BankAccountSnapshot(
      id: 'bank',
      name: 'Linked',
      institution: 'Synthetic',
      currency: 'USD',
      kind: AccountKind.checking,
      balanceMinor: 100,
      balanceAt: DateTime.now(),
      transactions: const [],
    );
    await repository.saveBankConnectionSelection(
      'item',
      accountKeys: {snapshot.accountKey},
    );
    await repository.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'item',
        accounts: [snapshot],
        requestedFrom: DateTime(1900),
        requestedTo: DateTime.now(),
        fetchedAt: DateTime.now(),
      ),
    );
    final linked = (await repository.getAccounts()).singleWhere(
      (a) => a.isLinked,
    );
    final document = await repository.inspectCsv(
      bytes('Date,Payee,Amount\n2025-01-01,Store,-1\n'),
    );
    await expectLater(
      repository.previewCsvImport(
        document,
        accountId: linked.id,
        mapping: mapping,
      ),
      throwsStateError,
    );
  });

  test('CSV export escapes formulas and leading apostrophes reversibly, preserves cents and pending state', () async {
    const names = [
      '=SUM(1,2)',
      "'=SUM(1,2)",
      '+Formula',
      '@Formula',
      '＝Formula',
      'Normal, "quoted"\nline',
      'Groceries 50%_off',
    ];
    for (final name in names) {
      await repository.addEntry(
        accountId: account,
        occurredOn: DateTime(2025, 1, 1),
        payee: name,
        category: '-formula',
        kind: FlowKind.expense,
        amountMinor: -12345,
        note: "'literal",
        isPending: name == '+Formula',
      );
    }
    final filtered = decodeCsv(
      await repository.exportCsv(all, accountId: account, search: ' %_ '),
    );
    expect(filtered.length, 2);
    expect(filtered[1][1], 'Groceries 50%_off');
    final listed = (await repository.transactions(
      all,
      accountId: account,
      search: ' %_ ',
    )).entries;
    expect(listed.single.payee, filtered[1][1]);
    final exported = await repository.exportCsv(all, accountId: account);
    final decoded = decodeCsv(exported);
    expect(
      decoded.skip(1).every((row) => !RegExp(r'^[=+\-@＝]').hasMatch(row[1])),
      isTrue,
    );
    expect(decoded.skip(1).every((row) => row[2] == '-123.45'), isTrue);
    await repository.addAccount(
      name: 'Reimport',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    account = (await repository.getAccounts())
        .singleWhere((a) => a.name == 'Reimport')
        .id;
    final document = await repository.inspectCsv(exported);
    const columns = CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      amountColumn: 2,
      categoryColumn: 3,
      kindColumn: 4,
      statusColumn: 5,
      noteColumn: 6,
      dateFormat: CsvDateFormat.iso,
    );
    final p = await repository.previewCsvImport(
      document,
      accountId: account,
      mapping: columns,
    );
    expect(p.errorCount, 0);
    expect(p.reviewCount, 0);
    await repository.commitCsvImport(
      p.id,
      selectedRows: p.rows.map((row) => row.recordNumber).toSet(),
    );
    final entries = (await repository.transactions(
      all,
      accountId: account,
    )).entries;
    expect(entries.map((row) => row.payee).toSet(), names.toSet());
    expect(
      entries.every(
        (row) => row.note == "'literal" && row.category == '-formula',
      ),
      isTrue,
    );
    expect((await repository.report(all, accountId: account)).pendingCount, 1);
    expect(
      (await repository.report(all, accountId: account)).expenseMinor,
      (names.length - 1) * 12345,
    );
  });

  test('v3 migration is additive and a conflicting table rolls back without replacing data', () async {
    await repository.addEntry(
      accountId: account,
      occurredOn: DateTime(2025, 1, 1),
      payee: 'Preserved',
      category: 'Other',
      kind: FlowKind.expense,
      amountMinor: -123,
    );
    await repository.close();
    var raw = sqlite3.open(path);
    makeVersion5Fixture(raw);
    raw.execute(
      'DROP TABLE ledger_category_state; DROP TABLE category_rules; DROP TABLE skipped_occurrences; DROP TABLE scheduled_items; DROP TABLE csv_import_rows; PRAGMA user_version=3; CREATE TABLE csv_import_rows(marker TEXT); INSERT INTO csv_import_rows VALUES (\'preserve me\');',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    raw = sqlite3.open(path);
    expect(raw.select('PRAGMA user_version').single['user_version'], 3);
    expect(
      raw.select('SELECT marker FROM csv_import_rows').single['marker'],
      'preserve me',
    );
    expect(
      raw.select('SELECT COUNT(*) AS count FROM ledger').single['count'],
      1,
    );
    raw.execute('DROP TABLE csv_import_rows');
    raw.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    expect((await repository.getAccounts()).single.balanceMinor, -123);
    expect(
      (await repository.transactions(all)).entries.single.payee,
      'Preserved',
    );
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    expect((await repository.getAccounts()).single.balanceMinor, -123);
  });

  test('CSV classification correction preserves facts and receipts, never changes paired manual transfers', () async {
    const source = 'Date,Payee,Amount\n2025-01-01,Card payment,-20\n';
    final p = await preview(
      source,
      classifications: {2: const CsvRowClassification(kind: FlowKind.transfer)},
    );
    await repository.commitCsvImport(p.id, selectedRows: {2});
    var entry = (await repository.transactions(all)).entries.single;
    expect(entry.isCsvImported, isTrue);
    expect(entry.isImported, isFalse);
    await repository.classifyCsvEntry(
      entry.id,
      kind: FlowKind.expense,
      category: 'Corrected',
      note: 'User correction',
    );
    entry = (await repository.transactions(all)).entries.single;
    expect(entry.amountMinor, -2000);
    expect(entry.payee, 'Card payment');
    expect(entry.occurredOn, DateTime(2025, 1, 1));
    expect(entry.kind, FlowKind.expense);
    expect(entry.note, 'User correction');
    expect((await repository.getAccounts()).single.balanceMinor, -2000);
    expect((await repository.report(all)).expenseMinor, 2000);
    expect((await repository.report(all)).transferCount, 0);
    expect((await preview(source)).replayCount, 1);
    await repository.addAccount(
      name: 'Second',
      institution: '',
      kind: AccountKind.savings,
      openingBalanceMinor: 0,
    );
    final second = (await repository.getAccounts())
        .singleWhere((a) => a.id != account)
        .id;
    await repository.addTransfer(
      fromAccountId: account,
      toAccountId: second,
      occurredOn: DateTime(2025, 1, 2),
      amountMinor: 500,
    );
    final manual = (await repository.transactions(all)).entries
        .where((e) => !e.isCsvImported)
        .toList();
    expect(manual.length, 2);
    await expectLater(
      repository.classifyCsvEntry(
        manual.first.id,
        kind: FlowKind.expense,
        category: 'Wrong',
      ),
      throwsStateError,
    );
    expect((await repository.report(all)).transferCount, 1);
    expect((await repository.transactions(all)).entries.length, 3);
  });

  test(
    'discarding a CSV releases its worker document and prevents stale commits',
    () async {
      final document = await repository.inspectCsv(
        bytes('Date,Payee,Amount\n2025-01-01,Store,-1\n'),
      );
      final prepared = await repository.previewCsvImport(
        document,
        accountId: account,
        mapping: mapping,
      );
      await repository.discardCsvDocument(document.id);
      await repository.discardCsvDocument(document.id);
      await expectLater(
        repository.previewCsvImport(
          document,
          accountId: account,
          mapping: mapping,
        ),
        throwsStateError,
      );
      await expectLater(
        repository.commitCsvImport(prepared.id, selectedRows: {2}),
        throwsStateError,
      );
      expect((await repository.transactions(all)).entries, isEmpty);
    },
  );

  test('a late SQL failure rolls back the reused statements and can retry safely', () async {
    final raw = sqlite3.open(path);
    try {
      final p = await preview(
        'Date,Payee,Amount\n2025-01-01,First,-1\n2025-01-02,Second,-2\n',
      );
      for (final failure in ['ABORT', 'ROLLBACK']) {
        raw.execute(
          '''CREATE TRIGGER synthetic_receipt_failure BEFORE INSERT ON csv_import_rows
          WHEN NEW.record_number = 3 BEGIN SELECT RAISE($failure,'Synthetic failure'); END''',
        );
        await expectLater(
          repository.commitCsvImport(p.id, selectedRows: {2, 3}),
          throwsStateError,
        );
        expect((await repository.transactions(all)).entries, isEmpty);
        for (final table in [
          'ledger',
          'ledger_category_state',
          'csv_import_rows',
          'change_history',
          'change_items',
        ]) {
          expect(raw.select('SELECT COUNT(*) AS n FROM $table').single['n'], 0);
        }
        raw.execute('DROP TRIGGER synthetic_receipt_failure');
      }
      final result = await repository.commitCsvImport(
        p.id,
        selectedRows: {2, 3},
      );
      expect(result.inserted, 2);
      expect((await repository.getAccounts()).single.balanceMinor, -300);
      expect(
        raw
            .select('SELECT COUNT(*) AS n FROM ledger_category_state')
            .single['n'],
        2,
      );
      final replay = await repository.commitCsvImport(
        p.id,
        selectedRows: {2, 3},
      );
      expect(replay.inserted, 0);
      expect(replay.skippedReplay, 2);
    } finally {
      raw.close();
    }
  });
}
