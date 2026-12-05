// Measures only encrypted local imports with invented provider records.
// No HTTP requests, credentials, OS-vault entries or user databases are used.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';

Future<void> main() async {
  final results = <Object>[];
  for (final rows in [5000, 50000]) {
    results.add(await benchmark(rows));
  }
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'dataset': 'synthetic only; SQLCipher encrypted',
      'runtime': Platform.version,
      'results': results,
      'note':
          'Local worker round trips only. No provider/network time. First import '
          'is a single cold sample; repeat/delta metrics are warm. Every run checks '
          'insert/update counts and final reference totals.',
    }),
  );
}

Map<String, Object> summarize(List<int> samples) {
  samples.sort();
  final count = samples.length;
  return {
    'median_ms': count.isOdd
        ? samples[count ~/ 2] / 1000
        : (samples[count ~/ 2 - 1] + samples[count ~/ 2]) / 2000,
    'max_ms': samples.last / 1000,
    'runs': count,
  };
}

Future<Map<String, Object>> benchmark(int rows) async {
  final directory = await Directory.systemTemp.createTemp(
    'cashflow-import-benchmark-',
  );
  final random = Random.secure();
  final key = Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  FinanceRepository? repository;
  try {
    repository = await FinanceRepository.open(
      '${directory.path}${Platform.pathSeparator}synthetic.db',
      encryptionKey: key,
    );
    final active = repository;
    final today = calendarDate(DateTime.now());
    final fetched = DateTime.now().toUtc().subtract(const Duration(hours: 1));
    var expectedIncome = 0;
    var expectedExpense = 0;
    final entries = List.generate(rows, (i) {
      final income = i % 11 == 0;
      final amount = income ? 10000 + i % 1000 : -100 - i % 500;
      if (income) {
        expectedIncome += amount;
      } else {
        expectedExpense -= amount;
      }
      return BankTransactionSnapshot(
        id: 'synthetic-$i',
        occurredOn: DateTime(today.year, today.month, today.day - i % 365),
        amountMinor: amount,
        description: 'Synthetic merchant ${i % 100}',
        kindHint: income ? FlowKind.income : FlowKind.expense,
        categoryHint: income ? 'Salary' : 'Groceries',
      );
    });
    BankAccountSnapshot account(
      List<BankTransactionSnapshot> transactions,
      int tick,
    ) => BankAccountSnapshot(
      id: 'account-1',
      providerConnectionId: 'synthetic-institution',
      name: 'Synthetic checking',
      institution: 'Synthetic bank',
      currency: 'USD',
      kind: AccountKind.checking,
      balanceMinor: expectedIncome - expectedExpense,
      balanceAt: fetched.add(Duration(seconds: tick)),
      transactions: transactions,
      transactionsComplete: false,
    );
    await active.saveBankConnectionSelection(
      'synthetic-connection',
      accountKeys: {account(const [], 0).accountKey},
    );
    String? cursor;
    var tick = 0;
    Future<(int, BankImportResult)> run(
      List<BankTransactionSnapshot> transactions,
    ) async {
      final next = 'cursor-${++tick}';
      final batch = BankSyncBatch(
        connectionId: 'synthetic-connection',
        accounts: [account(transactions, tick)],
        requestedFrom: DateTime(today.year - 2),
        requestedTo: DateTime(today.year, today.month, today.day + 1),
        fetchedAt: fetched.add(Duration(seconds: tick)),
        expectedCursor: cursor,
        nextCursor: next,
      );
      final watch = Stopwatch()..start();
      final result = await active.importBankSnapshot(batch);
      watch.stop();
      cursor = next;
      return (watch.elapsedMicroseconds, result);
    }

    final first = await run(entries);
    if (first.$2.insertedEntries != rows)
      throw StateError('First import did not reconcile.');
    final replay = <int>[];
    for (var i = 0; i < 3; i++) {
      final result = await run(entries);
      if (result.$2.insertedEntries != 0)
        throw StateError('Replay duplicated records.');
      replay.add(result.$1);
    }
    final changed = <int>[];
    const deltaRows = 5000;
    for (var i = 1; i <= 5; i++) {
      final delta = entries
          .take(deltaRows)
          .map(
            (entry) => BankTransactionSnapshot(
              id: entry.id,
              occurredOn: entry.occurredOn,
              amountMinor: entry.amountMinor - i,
              description: entry.description,
              kindHint: entry.kindHint,
              categoryHint: entry.categoryHint,
            ),
          )
          .toList();
      for (final entry in entries.take(deltaRows)) {
        if (entry.kindHint == FlowKind.income) {
          expectedIncome--;
        } else {
          expectedExpense++;
        }
      }
      final result = await run(delta);
      if (result.$2.insertedEntries != 0 ||
          result.$2.updatedEntries != deltaRows) {
        throw StateError('Correction delta did not reconcile.');
      }
      changed.add(result.$1);
    }
    final empty = <int>[];
    for (var i = 0; i < 20; i++) {
      final result = await run(const []);
      if (result.$2.insertedEntries != 0 || result.$2.updatedEntries != 0) {
        throw StateError('Empty delta changed entries.');
      }
      empty.add(result.$1);
    }
    final report = await active.report(
      DateRange.forPeriod(ReportPeriod.allTime, today),
    );
    final linked = (await active.getAccounts()).single;
    if (report.incomeMinor != expectedIncome ||
        report.expenseMinor != expectedExpense ||
        linked.balanceMinor != expectedIncome - expectedExpense ||
        linked.ledgerBalanceMinor != linked.balanceMinor) {
      throw StateError('Final import reference totals did not reconcile.');
    }
    return {
      'rows': rows,
      'first_import': summarize([first.$1]),
      'repeat_full_payload': summarize(replay),
      'correct_5000_existing': summarize(changed),
      'no_change_delta': summarize(empty),
      'reference_totals_match': true,
      'no_duplicate_inserts': true,
    };
  } finally {
    await repository?.close();
    key.fillRange(0, key.length, 0);
    await directory.delete(recursive: true);
  }
}
