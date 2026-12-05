// Synthetic encrypted CSV workflow timing; never opens an app database.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> arguments) async {
  if (arguments.length > 1 ||
      (arguments.isNotEmpty &&
          !['--rows=5000', '--rows=50000'].contains(arguments.single)))
    throw ArgumentError('Use --rows=5000 or --rows=50000.');
  final count = arguments.isEmpty
      ? 5000
      : int.parse(arguments.single.substring(7));
  final tempRoot = await Directory.systemTemp.resolveSymbolicLinks();
  final directory = await Directory(tempRoot)
      .createTemp('lantern-csv-benchmark-');
  final random = Random.secure();
  final key = Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  FinanceRepository? repository;
  try {
    repository = await FinanceRepository.open(
      p.join(directory.path, 'synthetic.sqlite'),
      encryptionKey: key,
    );
    await repository.addAccount(
      name: 'Synthetic benchmark',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    final account = (await repository.getAccounts()).single.id;
    final today = calendarDate(DateTime.now());
    final source = StringBuffer('Date,Description,Amount\n');
    var income = 0;
    var expense = 0;
    for (var index = 0; index < count; index++) {
      final date = DateTime(today.year, today.month, today.day - index ~/ 10);
      final amount = index % 10 == 0 ? 200000 : -(index % 99 + 1) * 10;
      if (amount > 0) {
        income += amount;
      } else {
        expense -= amount;
      }
      source.writeln(
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')},Synthetic merchant $index,${amount < 0 ? '-' : ''}${amount.abs() ~/ 100}.${(amount.abs() % 100).toString().padLeft(2, '0')}',
      );
    }
    final bytes = Uint8List.fromList(utf8.encode(source.toString()));
    final timings = <String, double>{};
    Future<T> timed<T>(String label, Future<T> Function() operation) async {
      final clock = Stopwatch()..start();
      final result = await operation();
      timings[label] = clock.elapsedMicroseconds / 1000;
      return result;
    }

    final document = await timed(
      'inspectMs',
      () => repository!.inspectCsv(bytes),
    );
    const mapping = CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      amountColumn: 2,
      dateFormat: CsvDateFormat.iso,
    );
    final preview = await timed(
      'previewMs',
      () => repository!.previewCsvImport(
        document,
        accountId: account,
        mapping: mapping,
      ),
    );
    final selected = preview.rows.map((row) => row.recordNumber).toSet();
    final imported = await timed(
      'importMs',
      () => repository!.commitCsvImport(preview.id, selectedRows: selected),
    );
    final exported = await timed(
      'exportMs',
      () => repository!.exportCsv(DateRange(), accountId: account),
    );
    final replay = await timed(
      'replayPreviewMs',
      () => repository!.previewCsvImport(
        document,
        accountId: account,
        mapping: mapping,
      ),
    );
    final repeated = await timed(
      'replayCommitMs',
      () => repository!.commitCsvImport(replay.id, selectedRows: selected),
    );
    final report = await repository.report(DateRange());
    final balance = (await repository.getAccounts()).single.balanceMinor;
    if (imported.inserted != count ||
        repeated.inserted != 0 ||
        repeated.skippedReplay != count ||
        report.incomeMinor != income ||
        report.expenseMinor != expense ||
        balance != income - expense)
      throw StateError(
        'Reference totals or replay deduplication did not reconcile.',
      );
    await repository.discardCsvDocument(document.id);
    stdout.writeln(
      jsonEncode({
        'synthetic': true,
        'encrypted': true,
        'rows': count,
        'inputBytes': bytes.length,
        'exportBytes': exported.length,
        'samplesPerOperation': 1,
        'milliseconds': timings,
        'referenceTotalsMatched': true,
        'replayAddedRows': repeated.inserted,
      }),
    );
  } finally {
    await repository?.close();
    key.fillRange(0, key.length, 0);
    final resolved = await directory.resolveSymbolicLinks();
    if (!p.equals(p.dirname(resolved), tempRoot) ||
        !p.basename(resolved).startsWith('lantern-csv-benchmark-'))
      throw StateError('Unexpected benchmark cleanup path.');
    await directory.delete(recursive: true);
  }
}
