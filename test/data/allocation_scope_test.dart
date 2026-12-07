import 'dart:io';

import 'package:cashflow/data/finance_allocation_sql.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/insight_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  late FinanceRepository repo;
  late Database raw;
  late String path;
  late List<String> accounts;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-allocation-scope-',
    );
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    for (var i = 0; i < 3; i++) {
      await repo.addAccount(
        name: 'Synthetic $i',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 0,
      );
    }
    accounts = (await repo.getAccounts()).map((a) => a.id).toList();
    raw = sqlite3.open(path);
    raw.execute('BEGIN');
    for (var i = 1; i < 3; i++) {
      raw.execute('INSERT INTO bank_connections(id) VALUES(?)', ['bank-$i']);
      raw.execute(
        '''INSERT INTO bank_accounts(account_id,connection_id,
        provider_connection_id,provider_account_id,account_key,reported_balance_minor,
        balance_at,last_synced_at,kind_confirmed) VALUES(?,?,?,?,?,0,?,?,1)''',
        [
          accounts[i],
          'bank-$i',
          'bank-$i',
          'provider-$i',
          'key-$i',
          '2026-12-07T12:00:00Z',
          '2026-12-07T12:00:00Z',
        ],
      );
    }
    raw.execute('INSERT INTO bank_connection_exclusions VALUES(?,?,?)', [
      'bank-2',
      'bank-1',
      '2026-12-07T12:00:00Z',
    ]);
    for (var i = 0; i < 240; i++) {
      final id = 'row-${i.toString().padLeft(3, '0')}';
      final kind = i % 19 == 0
          ? 'transfer'
          : i % 11 == 0
          ? 'income'
          : 'expense';
      final amount =
          (kind == 'income' || i % 17 == 0 ? 1 : -1) * (1000 + i * 10);
      raw.execute(
        '''INSERT INTO ledger(id,account_id,occurred_on,payee,
        category,kind,amount_minor,note,is_pending,transfer_group)
        VALUES(?,?,?,?,?,?,?,'',?,?)''',
        [
          id,
          accounts[i % 3],
          DateTime(2026, 12, 7 - i % 60).toIso8601String().substring(0, 10),
          'Merchant ${i % 5}',
          'Parent ${i % 4}',
          kind,
          amount,
          i % 13 == 0 ? 1 : 0,
          kind == 'transfer' ? 'transfer-$i' : null,
        ],
      );
      raw.execute(
        "INSERT INTO ledger_category_state(ledger_id,origin) VALUES(?,'manual')",
        [id],
      );
      if (i % 3 != 0) {
        raw.execute(
          '''INSERT INTO bank_transactions(ledger_id,account_id,
          current_provider_id,active,user_classified,needs_review,last_seen_at)
          VALUES(?,?,?,?,1,?,?)''',
          [
            id,
            accounts[i % 3],
            'provider-$id',
            i % 23 == 0 ? 0 : 1,
            i % 29 == 0 ? 1 : 0,
            '2026-12-07T12:00:00Z',
          ],
        );
      } else if (i % 29 == 0) {
        raw.execute('INSERT INTO integrity_flags VALUES(?,?,?)', [
          id,
          'synthetic',
          'Synthetic review',
        ]);
      }
      if (kind != 'transfer' && i % 2 == 0) {
        raw.execute('INSERT INTO transaction_split_sets VALUES(?,?,?)', [
          id,
          amount,
          kind,
        ]);
        final first = amount ~/ 4;
        raw.execute('INSERT INTO transaction_splits VALUES(?,0,?,?)', [
          id,
          'Split A',
          first,
        ]);
        raw.execute('INSERT INTO transaction_splits VALUES(?,1,?,?)', [
          id,
          'Split B',
          amount - first,
        ]);
      }
    }
    raw.execute("INSERT INTO spending_goals VALUES('Split A',100000)");
    raw.execute("INSERT INTO spending_goals VALUES('Split B',100000)");
    raw.execute('COMMIT');
    expect(raw.select('PRAGMA foreign_key_check'), isEmpty);
  });
  tearDown(() async {
    raw.close();
    await repo.close();
    await directory.delete(recursive: true);
  });

  List<Map<String, Object?>> rows(String sql, List<Object?> params) =>
      raw.select(sql, params).map((r) => Map<String, Object?>.from(r)).toList();

  void equivalent(String where, List<Object?> params) {
    const order = 'ORDER BY ledger_id,split_position';
    final read = allocationRead(raw, where, params);
    expect(
      rows(
        '${scopedAllocationCte(where)} SELECT * FROM scoped_allocations $order',
        params,
      ),
      rows(
        'SELECT ledger_id,split_position,account_id,occurred_on,category,kind,amount_minor,is_pending,needs_review FROM ledger_allocations WHERE $where $order',
        params,
      ),
      reason:
          'Scoped allocations must preserve every source fact for $where / $params',
    );
    expect(
      rows(
        '${read.cte} SELECT ledger_id,split_position,account_id,occurred_on,category,kind,amount_minor,is_pending,needs_review FROM ${read.source} WHERE ${read.filter} $order',
        params,
      ),
      rows(
        '${scopedAllocationCte(where)} SELECT * FROM scoped_allocations $order',
        params,
      ),
      reason: 'The adaptive strategy must not change allocations',
    );
  }

  test(
    'scoped allocation rows match the canonical view across dates and accounts',
    () {
      equivalent('1 = 1', []);
      for (final account in [...accounts, 'nonexistent-account']) {
        equivalent('account_id = ?', [account]);
        equivalent('occurred_on >= ? AND occurred_on < ? AND account_id = ?', [
          '2026-11-12',
          '2026-12-08',
          account,
        ]);
      }
      for (var day = 1; day <= 31; day += 5) {
        final start = DateTime(
          2026,
          11,
          day,
        ).toIso8601String().substring(0, 10);
        final end = DateTime(
          2026,
          11,
          day + 7,
        ).toIso8601String().substring(0, 10);
        equivalent('occurred_on >= ? AND occurred_on < ?', [start, end]);
        equivalent('occurred_on >= ?', [start]);
        equivalent('occurred_on < ?', [end]);
      }
      equivalent('occurred_on >= ? AND occurred_on < ?', [
        '2030-01-01',
        '2030-02-01',
      ]);
      expect(raw.userVersion, currentFinanceSchemaVersion);
    },
  );

  test(
    'split-free databases preserve canonical rows for narrow and broad scopes',
    () {
      raw.execute('DELETE FROM transaction_splits');
      raw.execute('DELETE FROM transaction_split_sets');
      equivalent('1 = 1', []);
      equivalent('occurred_on >= ? AND occurred_on < ?', [
        '2026-12-01',
        '2026-12-08',
      ]);
      equivalent('occurred_on >= ?', ['2020-01-01']);
      equivalent('account_id = ?', [accounts[0]]);
    },
  );

  test(
    'invalid or stale split metadata falls back to exactly one original parent',
    () {
      // The optimization must preserve canonical validation and fallback.
      final ids = ['row-006', 'row-012', 'row-018', 'row-024', 'row-030'];
      raw.execute(
        'UPDATE transaction_split_sets SET parent_amount=parent_amount-1 WHERE ledger_id=?',
        [ids[0]],
      );
      raw.execute(
        "UPDATE transaction_split_sets SET parent_kind='income' WHERE ledger_id=?",
        [ids[1]],
      );
      raw.execute(
        'UPDATE transaction_splits SET amount_minor=amount_minor-1 WHERE ledger_id=? AND position=0',
        [ids[2]],
      );
      raw.execute(
        'DELETE FROM transaction_splits WHERE ledger_id=? AND position=1',
        [ids[3]],
      );
      raw.execute(
        'UPDATE transaction_splits SET amount_minor=10 WHERE ledger_id=? AND position=0',
        [ids[4]],
      );
      raw.execute(
        'UPDATE transaction_splits SET amount_minor=-1310 WHERE ledger_id=? AND position=1',
        [ids[4]],
      );
      const where = 'occurred_on >= ? AND occurred_on < ?';
      final params = ['2026-10-01', '2027-01-01'];
      equivalent(where, params);
      final scoped = rows(
        '${scopedAllocationCte(where)} SELECT * FROM scoped_allocations',
        params,
      );
      for (final id in ids) {
        final parent = scoped.where((row) => row['ledger_id'] == id).toList();
        expect(parent, hasLength(1), reason: id);
        expect(parent.single['split_position'], isNull);
        expect(parent.single['category'], startsWith('Parent '));
      }
    },
  );

  test('reports, insights, category drilldowns and goals reconcile with canonical allocations', () async {
    final range = DateRange(
      start: DateTime(2026, 11, 12),
      endExclusive: DateTime(2026, 12, 8),
    );
    for (final account in [null, accounts[0], accounts[1], accounts[2]]) {
      final where =
          'occurred_on >= ? AND occurred_on < ?${account == null ? '' : ' AND account_id = ?'}';
      final params = <Object?>[
        '2026-11-12',
        '2026-12-08',
        if (account != null) account,
      ];
      final expected = rows('''SELECT category,SUM(-amount_minor) AS amount
          FROM ledger_allocations WHERE $where AND kind='expense'
          AND is_pending=0 AND needs_review=0 GROUP BY category
          HAVING SUM(-amount_minor)!=0''', params);
      final expenseMap = {
        for (final row in expected) row['category']: row['amount'],
      };
      final report = await repo.report(range, accountId: account);
      expect({
        for (final c in report.categories) c.category: c.amountMinor,
      }, expenseMap);
      final insights = await repo.loadInsights(
        range,
        accountId: account,
        now: DateTime(2026, 12, 7),
      );
      expect({
        for (final g in insights.categories)
          if (g.expenseMinor != 0) g.label: g.expenseMinor,
      }, expenseMap);
      final expectedDetail = rows(
        '''SELECT ledger_id,SUM(amount_minor) AS amount
          FROM ledger_allocations WHERE $where AND category='Split A'
          AND kind!='transfer' AND is_pending=0 AND needs_review=0 GROUP BY ledger_id
          ORDER BY occurred_on DESC,ledger_id DESC''',
        params,
      );
      final detail = await repo.insightTransactions(
        range,
        accountId: account,
        dimension: InsightDimension.category,
        value: 'Split A',
        limit: 2,
      );
      expect(
        detail.rows.map((r) => (r.entry.id, r.includedAmountMinor)),
        expectedDetail.take(2).map((r) => (r['ledger_id'], r['amount'])),
      );
      expect(detail.hasMore, expectedDetail.length > 2);
      final next = await repo.insightTransactions(
        range,
        accountId: account,
        dimension: InsightDimension.category,
        value: 'Split A',
        limit: 100,
        offset: 2,
      );
      expect(
        next.rows.map((r) => (r.entry.id, r.includedAmountMinor)),
        expectedDetail.skip(2).map((r) => (r['ledger_id'], r['amount'])),
      );
    }
    final goals = await repo.loadSpendingGoals(DateTime(2026, 12, 7));
    final expectedGoals = rows(
      '''SELECT category,SUM(-amount_minor) AS amount
        FROM ledger_allocations WHERE occurred_on>='2026-12-01' AND occurred_on<'2026-12-08'
        AND kind='expense' AND is_pending=0 AND needs_review=0 GROUP BY category''',
      [],
    );
    final amounts = {
      for (final row in expectedGoals) row['category']: row['amount'],
    };
    for (final goal in goals.goals) {
      expect(goal.spentMinor, amounts[goal.category] ?? 0);
    }
  });
}
