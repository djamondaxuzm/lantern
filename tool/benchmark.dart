// Synthetic local benchmark, never opens a user's database.
// Run with: dart run tool/benchmark.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/encrypted_database.dart';

Future<void> main() async {
  final directory = await Directory.systemTemp.createTemp(
    'cashflow-benchmark-',
  );
  final path = '${directory.path}${Platform.pathSeparator}benchmark.sqlite';
  FinanceRepository? repository;
  final random = Random.secure();
  final key = Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  const rows = 50000;
  final now = DateTime.now();
  final range = DateRange.forPeriod(ReportPeriod.last30Days, now);
  var expectedIncome = 0;
  var expectedExpense = 0;
  var expectedPostedBalance = 0;
  var schemaVersion = 0;
  try {
    repository = await FinanceRepository.open(path, encryptionKey: key);
    await repository.addAccount(
      name: 'Synthetic account',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    final account = (await repository.getAccounts()).single;
    await repository.close();
    final database = openEncryptedDatabase(
      path,
      key,
      validateLegacy: (_) =>
          throw StateError('Benchmark unexpectedly became plaintext.'),
    );
    try {
      schemaVersion =
          database.select('PRAGMA user_version').single['user_version'] as int;
      database.execute('BEGIN');
      final insert = database.prepare(
        'INSERT INTO ledger (id, account_id, occurred_on, payee, category, kind, amount_minor, is_pending) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      );
      try {
        for (var i = 0; i < rows; i++) {
          final date = DateTime(now.year, now.month, now.day - i % 1000);
          final dateString =
              '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
          final income = i % 11 == 0;
          final pending = i % 13 == 0;
          final magnitude = 100 + i % 50000;
          final amount = income
              ? (i % 67 == 0 ? -magnitude : magnitude)
              : (i % 37 == 0 ? magnitude : -magnitude);
          insert.execute([
            'synthetic-$i',
            account.id,
            dateString,
            'Payee ${i % 300}',
            'Category ${i % 12}',
            income ? 'income' : 'expense',
            amount,
            pending ? 1 : 0,
          ]);
          if (!pending) expectedPostedBalance += amount;
          if (!pending &&
              !date.isBefore(range.start!) &&
              date.isBefore(range.endExclusive!)) {
            if (income) {
              expectedIncome += amount;
            } else {
              expectedExpense -= amount;
            }
          }
        }
        // Include real v5 category metadata rather than timing indexed misses
        // against an empty provenance table created by synthetic direct inserts.
        database.execute(
          "INSERT INTO ledger_category_state(ledger_id,origin) SELECT id,'manual' FROM ledger",
        );
        database.execute('COMMIT');
      } finally {
        insert.close();
      }
    } finally {
      database.close();
    }
    repository = await FinanceRepository.open(path, encryptionKey: key);
    final report = await repository.report(range);
    if (report.incomeMinor != expectedIncome ||
        report.expenseMinor != expectedExpense) {
      throw StateError('Synthetic reference totals did not reconcile.');
    }
    if ((await repository.getAccounts()).single.balanceMinor !=
        expectedPostedBalance) {
      throw StateError('Synthetic posted balance did not reconcile.');
    }
    final measurements = <String, Object>{};
    Future<void> measure(
      String label,
      Future<Object?> Function() operation,
    ) async {
      await operation(); // Warm the connection separately from recorded samples.
      final samples = <int>[];
      for (var i = 0; i < 20; i++) {
        final watch = Stopwatch()..start();
        await operation();
        watch.stop();
        samples.add(watch.elapsedMicroseconds);
      }
      samples.sort();
      measurements[label] = {
        'median_ms': (samples[9] + samples[10]) / 2000,
        'max_ms': samples.last / 1000,
        'runs': samples.length,
      };
    }

    final active = repository;
    await measure('last_30_days_report', () => active.report(range));
    await measure('first_50_rows', () => active.transactions(range));
    await measure(
      'search_50_rows',
      () => active.transactions(range, search: 'Payee 2'),
    );
    await measure('posted_balances', active.getAccounts);
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert({
        'dataset': 'synthetic only',
        'rows': rows,
        'schema_version': schemaVersion,
        'category_provenance_rows': rows,
        'runtime': Platform.version,
        'reference_totals_match': true,
        'measurements': measurements,
        'note': 'Warm local repository round trips, including isolate messages. These are not UI frame or bank-sync benchmarks.',
      }),
    );
  } finally {
    await repository?.close();
    key.fillRange(0, key.length, 0);
    if (directory.parent.absolute.path != Directory.systemTemp.absolute.path ||
        !directory.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('cashflow-benchmark-')) {
      throw StateError('Refusing unexpected benchmark cleanup path.');
    }
    await directory.delete(recursive: true);
  }
}
