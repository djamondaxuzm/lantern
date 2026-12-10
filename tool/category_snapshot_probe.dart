// Synthetic two-process SQLite concurrency probe. Never opens an app database.
// Run with: dart run tool/category_snapshot_probe.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:sqlite3/sqlite3.dart';

void require(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    require(
      args.length == 3 && args.first == '--owned-writer',
      'Invalid probe arguments.',
    );
    await writer(args[1], args[2]);
    return;
  }
  const rows = 2000;
  final directory = await Directory.systemTemp.createTemp(
    'lantern-snapshot-probe-',
  );
  final random = Random.secure();
  final token = List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  await File('${directory.path}${Platform.pathSeparator}owned-probe')
      .writeAsString(token);
  final path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
  FinanceRepository? repository;
  Process? child;
  StreamIterator<String>? replies;
  try {
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    await repository.addAccount(
      name: 'Synthetic',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    final account = (await repository.getAccounts()).single.id;
    await repository.saveCategoryRule(
      const CategoryRule(
        name: 'Atomic phase',
        merchantText: 'Phase A',
        category: 'A',
      ),
    );
    final raw = sqlite3.open(path);
    try {
      raw.execute('PRAGMA foreign_keys=ON');
      raw.execute('BEGIN IMMEDIATE');
      final insert = raw.prepare(
        "INSERT INTO ledger(id,account_id,occurred_on,payee,category,kind,amount_minor,is_pending) VALUES(?,?,'2025-01-01','Phase A','Uncategorized','expense',-100,0)",
      );
      final provenance = raw.prepare(
        "INSERT INTO ledger_category_state(ledger_id,origin) VALUES(?,'uncategorized')",
      );
      try {
        for (var i = 0; i < rows; i++) {
          final id = 'synthetic-${i.toString().padLeft(5, '0')}';
          insert.execute([id, account]);
          provenance.execute([id]);
        }
      } finally {
        insert.close();
        provenance.close();
      }
      raw.execute('COMMIT');
    } finally {
      raw.close();
    }
    final dart =
        Platform.environment['DART_EXECUTABLE'] ??
        '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}${Platform.isWindows ? 'dart.exe' : 'dart'}';
    final process = await Process.start(
      dart,
      [
        'run',
        '--verbosity=error',
        Platform.script.toFilePath(),
        '--owned-writer',
        path,
        token,
      ],
      workingDirectory: Directory.current.path,
      runInShell: false,
    );
    child = process;
    final errorOutput = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(errorOutput.write);
    final lines = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    replies = lines;
    Future<Map<String, dynamic>> reply() async {
      require(
        await lines.moveNext().timeout(const Duration(seconds: 45)),
        'Writer exited: $errorOutput',
      );
      final value = jsonDecode(lines.current) as Map<String, dynamic>;
      require(value['error'] == null, 'Writer failed: $value');
      return value;
    }

    Future<void> command(Map<String, Object?> message) async {
      process.stdin.writeln(jsonEncode(message));
      await process.stdin.flush();
      require((await reply())['ok'] == true, 'Writer command failed.');
    }

    require((await reply())['ready'] == true, 'No writer handshake.');
    final phases = <String>{};
    var previews = 0;
    final active = repository;
    await Future.wait([
      () async {
        for (var i = 0; i < 80; i++) {
          await command({'op': 'flip', 'phase': i.isEven ? 'B' : 'A'});
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }(),
      () async {
        for (var i = 0; i < 40; i++) {
          final preview = await active.previewCategoryRules();
          require(
            preview.changes.length == rows,
            'Read crossed two committed snapshots: ${preview.changes.length}/$rows rows.',
          );
          final phase = preview.changes.first.newCategory;
          require(
            preview.changes.every(
              (e) => e.newCategory == phase && e.payee == 'Phase $phase',
            ),
            'Rule and ledger came from different commits.',
          );
          phases.add(phase);
          previews++;
        }
      }(),
    ]);
    require(
      phases.length == 2,
      'Probe failed to observe both competing committed states.',
    );
    final preview = await repository.previewCategoryRules();
    final first = preview.changes.first;
    final last = preview.changes.last;
    await command({'op': 'manual-edit', 'id': last.entryId});
    var rejected = false;
    try {
      await repository.commitCategoryRulePreview(
        preview.id,
        entryIds: {first.entryId, last.entryId},
      );
    } on StateError {
      rejected = true;
    }
    require(
      rejected,
      'Stale preview overwrote a separate-process manual edit.',
    );
    final check = sqlite3.open(path);
    try {
      require(
        check.select('SELECT category FROM ledger WHERE id=?', [
              first.entryId,
            ]).single['category'] ==
            'Uncategorized',
        'Early selected row did not roll back.',
      );
      require(
        check.select(
              'SELECT origin FROM ledger_category_state WHERE ledger_id=?',
              [first.entryId],
            ).single['origin'] ==
            'uncategorized',
        'Early category provenance did not roll back.',
      );
      require(
        check.select('SELECT category FROM ledger WHERE id=?', [
              last.entryId,
            ]).single['category'] ==
            'Other process choice',
        'Other-process manual category was overwritten.',
      );
      require(
        check
                .select('SELECT SUM(amount_minor) AS total FROM ledger')
                .single['total'] ==
            -100 * rows,
        'Financial facts changed.',
      );
    } finally {
      check.close();
    }
    final report = await repository.report(DateRange());
    require(
      report.expenseMinor == rows * 100 && report.incomeMinor == 0,
      'Reports changed during category-only activity.',
    );
    await command({'op': 'close'});
    await process.stdin.close();
    require(
      await process.exitCode.timeout(const Duration(seconds: 15)) == 0,
      'Writer failed on close.',
    );
    child = null;
    stdout.writeln(
      jsonEncode({
        'synthetic': true,
        'processes': 2,
        'rows': rows,
        'atomicWriterCommits': 80,
        'consistentPreviews': previews,
        'observedPhases': (phases.toList()..sort()),
        'otherProcessEditRejected': true,
        'selectedBatchRolledBack': true,
        'financialFactsUnchanged': true,
      }),
    );
  } finally {
    if (child != null) {
      child.kill();
      await child.exitCode.timeout(const Duration(seconds: 15));
    }
    await replies?.cancel();
    await repository?.close();
    final resolved = directory.absolute.path;
    require(
      directory.parent.absolute.path == Directory.systemTemp.absolute.path &&
          directory.uri.pathSegments
              .where((x) => x.isNotEmpty)
              .last
              .startsWith('lantern-snapshot-probe-'),
      'Refusing unexpected cleanup target.',
    );
    await Directory(resolved).delete(recursive: true);
  }
}

Future<void> writer(String path, String token) async {
  final file = File(path).absolute;
  final directory = file.parent;
  require(
    directory.parent.resolveSymbolicLinksSync() ==
            Directory.systemTemp.resolveSymbolicLinksSync() &&
        directory.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('lantern-snapshot-probe-') &&
        file.uri.pathSegments.last == 'synthetic.sqlite' &&
        File('${directory.path}${Platform.pathSeparator}owned-probe')
                .readAsStringSync() ==
            token,
    'Writer accepts only its parent-owned synthetic fixture.',
  );
  final db = sqlite3.open(path);
  try {
    require(
      db.select('PRAGMA application_id').single['application_id'] ==
              1128680535 &&
          db.select('PRAGMA user_version').single['user_version'] ==
              currentFinanceSchemaVersion,
      'Unexpected probe schema.',
    );
    db.execute('PRAGMA foreign_keys=ON');
    db.execute('PRAGMA busy_timeout=5000');
    stdout.writeln(jsonEncode({'ready': true}));
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      final message = jsonDecode(line) as Map<String, dynamic>;
      if (message['op'] == 'close') {
        stdout.writeln(jsonEncode({'ok': true}));
        break;
      }
      db.execute('BEGIN IMMEDIATE');
      try {
        if (message['op'] == 'flip') {
          final phase = message['phase'];
          require(phase == 'A' || phase == 'B', 'Unknown phase.');
          db.execute(
            'UPDATE category_rules SET merchant_text=?, category=?, revision=revision+1',
            ['Phase $phase', phase],
          );
          db.execute("UPDATE ledger SET payee=?,category='Uncategorized'", [
            'Phase $phase',
          ]);
          db.execute(
            "UPDATE ledger_category_state SET origin='uncategorized',category_revision=category_revision+1",
          );
        } else if (message['op'] == 'manual-edit') {
          db.execute(
            "UPDATE ledger SET category='Other process choice' WHERE id=?",
            [message['id']],
          );
          db.execute(
            "UPDATE ledger_category_state SET origin='manual',category_revision=category_revision+1 WHERE ledger_id=?",
            [message['id']],
          );
        } else {
          throw StateError('Unknown writer operation.');
        }
        db.execute('COMMIT');
        stdout.writeln(jsonEncode({'ok': true}));
      } catch (error) {
        db.execute('ROLLBACK');
        stdout.writeln(jsonEncode({'error': '$error'}));
      }
    }
  } finally {
    db.close();
  }
}
