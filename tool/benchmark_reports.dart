// Deterministic, encrypted synthetic benchmark. Never accepts an existing DB path.
// Run in WSL: dart run tool/benchmark_reports.dart --label=before --rows=50000
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cashflow/data/finance_allocation_sql.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/budget_models.dart';
import 'package:cashflow/domain/insight_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:path/path.dart' as p;

class _Fact {
  const _Fact(
    this.id,
    this.account,
    this.date,
    this.kind,
    this.amount,
    this.category,
    this.pending,
    this.review,
    this.retired,
    this.excluded,
    this.transfer,
    this.splits,
  );
  final String id, account, date, kind, category;
  final int amount;
  final bool pending, review, retired, excluded;
  final String? transfer;
  final List<(String, int)> splits;
  bool inRange(DateRange range, String? accountId) =>
      !retired &&
      !excluded &&
      (accountId == null || account == accountId) &&
      (range.start == null || date.compareTo(_date(range.start!)) >= 0) &&
      (range.endExclusive == null ||
          date.compareTo(_date(range.endExclusive!)) < 0);
}

String _date(DateTime value) => value.toIso8601String().substring(0, 10);
double _medianMs(List<int> values) {
  final sorted = List<int>.of(values)..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle] / 1000
      : (sorted[middle - 1] + sorted[middle]) / 2000;
}

void _check(bool condition, String message) {
  if (!condition) throw StateError('Synthetic reference mismatch: $message');
}

Map<String, int> _categoryOracle(
  List<_Fact> facts,
  DateRange range,
  String? accountId,
) {
  final result = <String, int>{};
  for (final fact in facts.where(
    (f) =>
        f.inRange(range, accountId) &&
        !f.pending &&
        !f.review &&
        f.kind == 'expense',
  )) {
    final splits = fact.splits.isEmpty
        ? [(fact.category, fact.amount)]
        : fact.splits;
    for (final (category, amount) in splits) {
      result[category] = (result[category] ?? 0) - amount;
    }
  }
  return result..removeWhere((_, amount) => amount == 0);
}

bool _sameMap(Map<String, int> a, Map<String, int> b) =>
    a.length == b.length &&
    a.entries.every((entry) => b[entry.key] == entry.value);

void _verifyReport(
  CashflowReport report,
  List<_Fact> facts,
  DateRange range,
  String? account,
) {
  var income = 0, expense = 0, pending = 0, review = 0;
  final transfers = <String>{},
      dailyIncome = <String, int>{},
      dailyExpense = <String, int>{};
  for (final f in facts.where((f) => f.inRange(range, account))) {
    if (f.pending) pending++;
    if (f.review) review++;
    if (f.transfer != null) transfers.add(f.transfer!);
    if (!f.pending && !f.review && f.kind != 'transfer') {
      dailyIncome.putIfAbsent(f.date, () => 0);
      dailyExpense.putIfAbsent(f.date, () => 0);
      if (f.kind == 'income') {
        income += f.amount;
        dailyIncome[f.date] = dailyIncome[f.date]! + f.amount;
      } else {
        expense -= f.amount;
        dailyExpense[f.date] = dailyExpense[f.date]! - f.amount;
      }
    }
  }
  _check(
    report.incomeMinor == income &&
        report.expenseMinor == expense &&
        report.pendingCount == pending &&
        report.reviewCount == review &&
        report.transferCount == transfers.length,
    'report totals',
  );
  _check(
    _sameMap({
          for (final d in report.daily) _date(d.date): d.incomeMinor,
        }, dailyIncome) &&
        _sameMap({
          for (final d in report.daily) _date(d.date): d.expenseMinor,
        }, dailyExpense),
    'daily totals',
  );
  _check(
    _sameMap({
      for (final c in report.categories) c.category: c.amountMinor,
    }, _categoryOracle(facts, range, account)),
    'category allocations',
  );
}

Future<void> main(List<String> arguments) async {
  var count = 50000, samples = 5, label = 'before';
  for (final argument in arguments) {
    if (['--rows=10000', '--rows=50000', '--rows=100000'].contains(argument)) {
      count = int.parse(argument.substring(7));
    } else if (['--samples=5', '--samples=10'].contains(argument)) {
      samples = int.parse(argument.substring(10));
    } else if (['--label=before', '--label=after'].contains(argument)) {
      label = argument.substring(8);
    } else {
      throw ArgumentError(
        'Only fixed synthetic row counts, samples, and before/after labels are accepted.',
      );
    }
  }
  final now = DateTime(2026, 12, 7), all = DateRange();
  final recent = DateRange.forPeriod(ReportPeriod.last30Days, now);
  final year = DateRange.forPeriod(ReportPeriod.thisYear, now);
  final month = DateRange(
    start: DateTime(now.year, now.month),
    endExclusive: DateTime(now.year, now.month, now.day + 1),
  );
  final root = await Directory.systemTemp.resolveSymbolicLinks();
  final temp = await Directory(root).createTemp('lantern-report-benchmark-');
  final path = p.join(temp.path, 'synthetic.sqlite');
  final random = Random.secure();
  final key = Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  FinanceRepository? repository;
  final facts = <_Fact>[];
  final measurements = <String, Object>{};
  final setupClock = Stopwatch()..start();
  var splitParents = 0, retiredRows = 0, reviewRows = 0, excludedRows = 0;
  late String accountFilter;
  late List<String> ids;
  late Map<String, Object> plans;
  try {
    repository = await FinanceRepository.open(path, encryptionKey: key);
    for (var index = 0; index < 10; index++) {
      await repository.addAccount(
        name: 'Synthetic ${index.toString().padLeft(2, '0')}',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 0,
      );
    }
    ids = (await repository.getAccounts())
        .map((account) => account.id)
        .toList();
    accountFilter = ids.first;
    await repository.close();
    repository = null;
    final db = openEncryptedDatabase(
      path,
      key,
      validateLegacy: (_) => throw StateError('Unexpected plaintext fixture.'),
    );
    try {
      db.execute('BEGIN');
      for (var index = 0; index < 2; index++) {
        final connection = 'synthetic-bank-$index';
        db.execute('INSERT INTO bank_connections(id) VALUES(?)', [connection]);
        db.execute(
          '''INSERT INTO bank_accounts(account_id,connection_id,provider_connection_id,
          provider_account_id,account_key,reported_balance_minor,balance_at,last_synced_at,kind_confirmed)
          VALUES(?,?,?,?,?,?,?,?,1)''',
          [
            ids[index],
            connection,
            connection,
            'synthetic-account-$index',
            '["Synthetic bank","synthetic-account-$index"]',
            100000,
            '2026-12-07T12:00:00Z',
            '2026-12-07T12:00:00Z',
          ],
        );
      }
      db.execute('INSERT INTO bank_connection_exclusions VALUES(?,?,?)', [
        'synthetic-bank-1',
        'synthetic-bank-0',
        '2026-12-07T12:00:00Z',
      ]);
      final entry = db.prepare(
        '''INSERT INTO ledger(id,account_id,occurred_on,payee,category,
        kind,amount_minor,note,is_pending,transfer_group) VALUES(?,?,?,?,?,?,?,?,?,?)''',
      );
      final provenance = db.prepare(
        "INSERT INTO ledger_category_state(ledger_id,origin) VALUES(?,'manual')",
      );
      final flag = db.prepare(
        "INSERT INTO integrity_flags(ledger_id,code,reason) VALUES(?,'SYNTHETIC_REVIEW','Synthetic review fixture')",
      );
      final parent = db.prepare(
        'INSERT INTO transaction_split_sets VALUES(?,?,?)',
      );
      final split = db.prepare(
        'INSERT INTO transaction_splits VALUES(?,?,?,?)',
      );
      final bank = db.prepare(
        '''INSERT INTO bank_transactions(ledger_id,account_id,current_provider_id,
        active,user_classified,needs_review,last_seen_at) VALUES(?,?,?,?,1,?,?)''',
      );
      try {
        for (var index = 0; index < count; index++) {
          final id = 'synthetic-${index.toString().padLeft(7, '0')}';
          final account = ids[index % ids.length];
          final date = _date(
            DateTime(now.year, now.month, now.day - index % 1000),
          );
          final transfer = index % 100 < 2;
          final kind = transfer
              ? 'transfer'
              : index % 11 == 0
              ? 'income'
              : 'expense';
          final magnitude = 100 + index % 50000;
          final amount = transfer
              ? (index % 100 == 0 ? -2500 : 2500)
              : kind == 'income'
              ? (index % 67 == 0 ? -magnitude : magnitude)
              : index % 37 == 0
              ? magnitude
              : -magnitude;
          final pending = !transfer && index % 13 == 0;
          final review = index % 97 == 0;
          final linked = index % 10 < 2;
          final retired = linked && index % 173 == 0;
          final excluded = index % 10 == 1;
          final category = 'Category ${index % 12}';
          final transferGroup = transfer ? 'transfer-${index ~/ 100}' : null;
          final splits = <(String, int)>[];
          if (!transfer && (index * 17) % 101 < 20) {
            final first = amount.sign * (amount.abs() ~/ 3);
            splits.add(('Allocation ${index % 8}', first));
            splits.add(('Allocation ${(index + 1) % 8}', amount - first));
          }
          entry.execute([
            id,
            account,
            date,
            'Merchant ${index % 300}',
            category,
            kind,
            amount,
            index % 251 == 0 ? 'Synthetic long receipt note ' * 150 : '',
            pending ? 1 : 0,
            transferGroup,
          ]);
          provenance.execute([id]);
          if (linked) {
            bank.execute([
              id,
              account,
              'provider-$id',
              retired ? 0 : 1,
              review ? 1 : 0,
              '2026-12-07T12:00:00Z',
            ]);
          } else if (review) {
            flag.execute([id]);
          }
          if (splits.isNotEmpty) {
            parent.execute([id, amount, kind]);
            for (var position = 0; position < splits.length; position++) {
              split.execute([
                id,
                position,
                splits[position].$1,
                splits[position].$2,
              ]);
            }
            splitParents++;
          }
          if (retired) retiredRows++;
          if (review) reviewRows++;
          if (excluded) excludedRows++;
          facts.add(
            _Fact(
              id,
              account,
              date,
              kind,
              amount,
              category,
              pending,
              review,
              retired,
              excluded,
              transferGroup,
              splits,
            ),
          );
        }
        for (final category in [
          for (var i = 0; i < 12; i++) 'Category $i',
          for (var i = 0; i < 8; i++) 'Allocation $i',
        ]) {
          db.execute(
            'INSERT INTO spending_goals(category,limit_minor) VALUES(?,100000)',
            [category],
          );
        }
        db.execute('COMMIT');
      } finally {
        entry.close();
        provenance.close();
        flag.close();
        parent.close();
        split.close();
        bank.close();
      }
      _check(
        db.select('PRAGMA foreign_key_check').isEmpty,
        'fixture foreign keys',
      );
      final bounds = [_date(recent.start!), _date(recent.endExclusive!)];
      const where = 'occurred_on >= ? AND occurred_on < ?';
      const aggregate =
          "kind='expense' AND is_pending=0 AND needs_review=0 GROUP BY category";
      List<String> explain(String sql) => db
          .select('EXPLAIN QUERY PLAN $sql', bounds)
          .map((row) => row['detail'] as String)
          .toList();
      final selected = allocationRead(db, where, bounds);
      plans = {
        'sqlite_version':
            db.select('SELECT sqlite_version() AS version').single['version']
                as String,
        'legacy_allocation_plan': explain(
          "SELECT category,SUM(-amount_minor) FROM ledger_allocations WHERE $where AND $aggregate",
        ),
        'candidate_allocation_plan': explain(
          "${scopedAllocationCte(where)} SELECT category,SUM(-amount_minor) FROM scoped_allocations WHERE $aggregate",
        ),
        'selected_allocation_plan': explain(
          "${selected.cte} SELECT category,SUM(-amount_minor) FROM ${selected.source} WHERE ${selected.filter} AND $aggregate",
        ),
        'strategy_count_plan': explain(
          "SELECT (SELECT COUNT(*) FROM transaction_split_sets) AS split_sets,(SELECT COUNT(*) FROM ledger WHERE $where) AS scoped_parents",
        ),
      };
    } finally {
      db.close();
    }
    setupClock.stop();

    Future<void> measure(
      String name,
      Future<Object?> Function(FinanceRepository) operation, [
      void Function(Object?)? verify,
    ]) async {
      final active = await FinanceRepository.open(path, encryptionKey: key);
      repository = active;
      try {
        final cold = Stopwatch()..start();
        final first = await operation(active);
        cold.stop();
        verify?.call(first);
        await operation(active);
        final values = <int>[];
        for (var run = 0; run < samples; run++) {
          final clock = Stopwatch()..start();
          final value = await operation(active);
          clock.stop();
          values.add(clock.elapsedMicroseconds);
          verify?.call(value);
        }
        values.sort();
        measurements[name] = {
          'cold_connection_ms': cold.elapsedMicroseconds / 1000,
          'median_ms': _medianMs(values),
          'p95_ms': values[(values.length * .95).ceil() - 1] / 1000,
          'min_ms': values.first / 1000,
          'max_ms': values.last / 1000,
          'samples': samples,
        };
      } finally {
        await active.close();
        repository = null;
      }
    }

    await measure(
      'last30_report',
      (r) => r.report(recent),
      (value) => _verifyReport(value as CashflowReport, facts, recent, null),
    );
    await measure(
      'last30_account_report',
      (r) => r.report(recent, accountId: accountFilter),
      (value) =>
          _verifyReport(value as CashflowReport, facts, recent, accountFilter),
    );
    await measure(
      'alltime_report',
      (r) => r.report(all),
      (value) => _verifyReport(value as CashflowReport, facts, all, null),
    );
    await measure(
      'alltime_account_report',
      (r) => r.report(all, accountId: accountFilter),
      (value) =>
          _verifyReport(value as CashflowReport, facts, all, accountFilter),
    );
    await measure(
      'thisyear_report',
      (r) => r.report(year),
      (value) => _verifyReport(value as CashflowReport, facts, year, null),
    );
    await measure('current_month_goals', (r) => r.loadSpendingGoals(now), (
      value,
    ) {
      final actuals = value as SpendingGoalsSummary;
      final expected = _categoryOracle(facts, month, null);
      _check(
        actuals.goals.every(
          (goal) => goal.spentMinor == (expected[goal.category] ?? 0),
        ),
        'monthly spending goals',
      );
    });
    await measure('last30_insights', (r) => r.loadInsights(recent, now: now), (
      value,
    ) {
      final actual = value as InsightsBundle;
      final expected = _categoryOracle(facts, recent, null);
      final categoryExpense = {
        for (final group in actual.categories)
          if (group.expenseMinor != 0) group.label: group.expenseMinor,
      };
      _check(_sameMap(categoryExpense, expected), 'insight category expenses');
    });
    await measure(
      'last30_category_detail',
      (r) => r.insightTransactions(
        recent,
        dimension: InsightDimension.category,
        value: 'Allocation 0',
      ),
    );
    await measure('alltime_first50', (r) => r.transactions(all));
    await measure(
      'alltime_offset25000',
      (r) => r.transactions(all, offset: 25000),
    );
    await measure(
      'alltime_search50',
      (r) => r.transactions(all, search: 'Merchant 27'),
    );
    await measure(
      'last30_search50',
      (r) => r.transactions(recent, search: 'Merchant 27'),
    );
    await measure(
      'overview_search_batch',
      (r) => Future.wait<Object>([
        r.getAccounts(),
        r.report(recent),
        r.transactions(recent, search: 'Merchant 27'),
        r.getBankSyncStates(),
        r.listScheduledItems(),
        r.listCategoryRules(),
      ]),
    );
    await measure('posted_balances', (r) => r.getAccounts(), (value) {
      final actual = value as List<Account>;
      _check(actual.length == 9, 'excluded account count');
      for (final account in actual) {
        final expected = facts
            .where((f) => f.account == account.id && !f.pending && !f.retired)
            .fold<int>(0, (sum, f) => sum + f.amount);
        _check(
          account.ledgerBalanceMinor == expected,
          'posted account balance',
        );
      }
    });
    await measure(
      'overview_read_batch',
      (r) => Future.wait<Object>([
        r.getAccounts(),
        r.report(recent),
        r.transactions(recent),
        r.getBankSyncStates(),
        r.listScheduledItems(),
        r.listCategoryRules(),
      ]),
    );
    // Paired raw-SQL controls use the same encrypted fixture and cache. Removing
    // its synthetic splits only happens after all repository/oracle checks.
    final allocationControls = <String, Object>{};
    const controlSamples = 10;
    final controlDb = openEncryptedDatabase(
      path,
      key,
      validateLegacy: (_) => throw StateError('Unexpected plaintext fixture.'),
    );
    try {
      for (final splitState in ['mixed_splits', 'no_splits']) {
        if (splitState == 'no_splits') {
          controlDb.execute('BEGIN');
          controlDb.execute('DELETE FROM transaction_splits');
          controlDb.execute('DELETE FROM transaction_split_sets');
          controlDb.execute('COMMIT');
        }
        for (final (name, range) in [
          ('last30', recent),
          ('thisyear', year),
          ('alltime', all),
        ]) {
          final where = range.start == null
              ? '1 = 1'
              : 'occurred_on >= ? AND occurred_on < ?';
          final bounds = range.start == null
              ? <String>[]
              : [_date(range.start!), _date(range.endExclusive!)];
          const aggregate =
              "kind='expense' AND is_pending=0 AND needs_review=0 GROUP BY category ORDER BY category";
          final legacy =
              "SELECT category,SUM(-amount_minor) AS amount FROM ledger_allocations WHERE $where AND $aggregate";
          final scoped =
              "${scopedAllocationCte(where)} SELECT category,SUM(-amount_minor) AS amount FROM scoped_allocations WHERE $aggregate";
          Map<String, int> result(String sql) => {
            for (final row in controlDb.select(sql, bounds))
              row['category'] as String: row['amount'] as int,
          };
          final expected = result(legacy);
          final elapsed = <String, List<int>>{
            'legacy': [],
            'scoped': [],
            'adaptive': [],
          };
          for (var run = 0; run < controlSamples + 1; run++) {
            // Alternate order to reduce a systematic cache advantage.
            final queries = [
              ('legacy', () => result(legacy)),
              ('scoped', () => result(scoped)),
              (
                'adaptive',
                () {
                  final read = allocationRead(controlDb, where, bounds);
                  return result(
                    "${read.cte} SELECT category,SUM(-amount_minor) AS amount FROM ${read.source} WHERE ${read.filter} AND $aggregate",
                  );
                },
              ),
            ];
            for (final (implementation, action)
                in (run.isEven ? queries : queries.reversed)) {
              final watch = Stopwatch()..start();
              final actual = action();
              watch.stop();
              _check(_sameMap(actual, expected), 'paired allocation control');
              if (run > 0) {
                elapsed[implementation]!.add(watch.elapsedMicroseconds);
              }
            }
          }
          final strategyTimes = <int>[];
          for (var run = 0; run < samples; run++) {
            final watch = Stopwatch()..start();
            allocationRead(controlDb, where, bounds);
            watch.stop();
            strategyTimes.add(watch.elapsedMicroseconds);
          }
          strategyTimes.sort();
          final chosen = allocationRead(controlDb, where, bounds);
          allocationControls['${splitState}_$name'] = {
            'selected_source': chosen.source,
            'samples': controlSamples,
            'strategy_median_ms': _medianMs(strategyTimes),
            'scope_rows':
                controlDb
                        .select(
                          'SELECT COUNT(*) AS n FROM ledger_read WHERE $where',
                          bounds,
                        )
                        .single['n']
                    as int,
            for (final entry in elapsed.entries)
              '${entry.key}_median_ms': _medianMs(entry.value),
          };
        }
      }
    } finally {
      controlDb.close();
    }
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert({
        'label': label,
        'dataset': 'deterministic synthetic encrypted data only',
        'date': _date(now),
        'rows': count,
        'split_parents': splitParents,
        'split_rows': splitParents * 2,
        'accounts': 10,
        'retired_bank_rows': retiredRows,
        'excluded_account_rows': excludedRows,
        'review_rows': reviewRows,
        'schema_version': currentFinanceSchemaVersion,
        'runtime': Platform.version,
        'fixture_setup_ms': setupClock.elapsedMilliseconds,
        'max_rss_mib': ProcessInfo.maxRss / (1024 * 1024),
        'reference_totals_match': true,
        'measurements': measurements,
        'allocation_query_controls': allocationControls,
        'query_plans': plans,
        'note': 'Repository round trips include isolate messaging. Cold means a new DB connection; operating-system caches may be warm. Warm samples exclude reference checks. No UI frame, launch, or bank network timings.',
      }),
    );
  } finally {
    await repository?.close();
    key.fillRange(0, key.length, 0);
    if (p.dirname(temp.absolute.path) != root ||
        !p.basename(temp.path).startsWith('lantern-report-benchmark-')) {
      throw StateError('Refusing unexpected benchmark cleanup path.');
    }
    await temp.delete(recursive: true);
  }
}
