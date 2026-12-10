part of 'finance_repository.dart';

extension FinanceInsights on FinanceRepository {
  Future<void> captureNetWorthSnapshot(DateTime now) =>
      _request('insightCapture', {'now': now});
  Future<InsightsBundle> loadInsights(
    DateRange range, {
    required DateTime now,
    String? accountId,
  }) => _request('insightLoad', {
    'range': range,
    'now': now,
    'accountId': accountId,
  });
  Future<InsightDetailPage> insightTransactions(
    DateRange range, {
    required InsightDimension dimension,
    required String value,
    String? accountId,
    int offset = 0,
    int limit = 25,
  }) => _request('insightTransactions', {
    'range': range,
    'dimension': dimension,
    'value': value,
    'accountId': accountId,
    'offset': offset,
    'limit': limit,
  });
}

extension _InsightOperations on _Database {
  /// Called inside the shared v6 migration's transaction.
  void _migrateInsightsSchema() {
    db.execute('''
      CREATE TABLE insight_snapshots (
        day TEXT PRIMARY KEY,
        captured_at TEXT NOT NULL,
        assets_minor INTEGER NOT NULL CHECK(assets_minor >= 0),
        debts_minor INTEGER NOT NULL CHECK(debts_minor >= 0),
        account_count INTEGER NOT NULL CHECK(account_count >= 0),
        oldest_bank_balance_at TEXT,
        stale_bank_count INTEGER NOT NULL CHECK(stale_bank_count >= 0)
      );
      CREATE TABLE insight_snapshot_accounts (
        day TEXT NOT NULL REFERENCES insight_snapshots(day) ON DELETE CASCADE,
        account_id TEXT NOT NULL,
        name TEXT NOT NULL,
        kind TEXT NOT NULL CHECK(kind IN ('checking','savings','creditCard','cash','asset','liability')),
        balance_minor INTEGER NOT NULL,
        bank_retrieved_at TEXT,
        PRIMARY KEY(day,account_id)
      );
    ''');
  }

  Null _captureNetWorthSnapshot(DateTime now) => _atomic(() {
    final day = _date(now);
    final captured = now.toUtc().toIso8601String();
    final prior = db.select(
      'SELECT captured_at FROM insight_snapshots WHERE day=?',
      [day],
    );
    if (prior.isNotEmpty &&
        DateTime.parse(prior.single['captured_at'] as String).isAfter(now))
      return null;
    final accounts = _accounts();
    if (accounts.isEmpty) return null;
    var assets = 0, debts = 0, stale = 0;
    DateTime? oldest;
    for (final account in accounts) {
      if (account.currency != 'USD')
        throw StateError('Unsupported snapshot currency.');
      final value = account.reportedBalanceMinor ?? account.balanceMinor;
      if (value >= 0) {
        assets += value;
      } else {
        debts -= value;
      }
      if (account.isLinked) {
        final time = account.reportedBalanceAt;
        if (time == null || now.difference(time) >= const Duration(hours: 48))
          stale++;
        if (time != null && (oldest == null || time.isBefore(oldest)))
          oldest = time;
      }
    }
    db.execute(
      '''
      INSERT INTO insight_snapshots(day,captured_at,assets_minor,debts_minor,account_count,oldest_bank_balance_at,stale_bank_count)
        VALUES(?,?,?,?,?,?,?) ON CONFLICT(day) DO UPDATE SET captured_at=excluded.captured_at,
        assets_minor=excluded.assets_minor,debts_minor=excluded.debts_minor,
        account_count=excluded.account_count,oldest_bank_balance_at=excluded.oldest_bank_balance_at,
        stale_bank_count=excluded.stale_bank_count
    ''',
      [
        day,
        captured,
        assets,
        debts,
        accounts.length,
        oldest?.toUtc().toIso8601String(),
        stale,
      ],
    );
    db.execute('DELETE FROM insight_snapshot_accounts WHERE day=?', [day]);
    final insert = db.prepare(
      'INSERT INTO insight_snapshot_accounts(day,account_id,name,kind,balance_minor,bank_retrieved_at) VALUES(?,?,?,?,?,?)',
    );
    try {
      for (final account in accounts) {
        insert.execute([
          day,
          account.id,
          account.name,
          account.kind.name,
          account.reportedBalanceMinor ?? account.balanceMinor,
          account.reportedBalanceAt?.toUtc().toIso8601String(),
        ]);
      }
    } finally {
      insert.close();
    }
    return null;
  });

  CashflowReport _insightTotals(DateRange range, String? accountId) {
    final (where, params) = _filter(range, accountId);
    final row = db.select('''
      SELECT COALESCE(SUM(CASE WHEN kind='income' AND is_pending=0 AND needs_review=0 THEN amount_minor ELSE 0 END),0) AS income,
        COALESCE(SUM(CASE WHEN kind='expense' AND is_pending=0 AND needs_review=0 THEN -amount_minor ELSE 0 END),0) AS expense,
        COALESCE(SUM(is_pending),0) AS pending,COALESCE(SUM(needs_review),0) AS review
      FROM ledger_read WHERE $where
    ''', params).single;
    return CashflowReport(
      incomeMinor: row['income'] as int,
      expenseMinor: row['expense'] as int,
      pendingCount: row['pending'] as int,
      reviewCount: row['review'] as int,
    );
  }

  List<InsightGroup> _insightGroups(
    DateRange range,
    String? accountId,
    InsightDimension dimension,
  ) {
    final (where, params) = _filter(range, accountId);
    final category = dimension == InsightDimension.category;
    final read = category
        ? allocationRead(db, where, params)
        : (cte: '', source: 'ledger_read', filter: where);
    final key = category ? 'category' : 'lower(trim(payee))';
    final label = category ? 'category' : 'MIN(trim(payee))';
    final identity = category ? 'ledger_id' : 'id';
    return db
        .select('''
      ${read.cte}
      SELECT $key AS group_key,$label AS label,COUNT(DISTINCT $identity) AS count,
        SUM(CASE WHEN kind='income' THEN amount_minor ELSE 0 END) AS income,
        SUM(CASE WHEN kind='expense' THEN -amount_minor ELSE 0 END) AS expense
      FROM ${read.source} WHERE ${read.filter} AND is_pending=0 AND needs_review=0 AND kind!='transfer'
      GROUP BY $key ORDER BY SUM(ABS(amount_minor)) DESC,group_key LIMIT 101
    ''', params)
        .map(
          (r) => InsightGroup(
            value: r['group_key'] as String,
            label: r['label'] as String,
            incomeMinor: r['income'] as int,
            expenseMinor: r['expense'] as int,
            count: r['count'] as int,
          ),
        )
        .toList();
  }

  InsightsBundle _loadInsights(Map<String, Object?> args) {
    final range = args['range'] as DateRange, now = args['now'] as DateTime;
    final accountId = args['accountId'] as String?;
    db.execute('BEGIN');
    try {
      final previousRange = previousInsightRange(range);
      final current = _insightTotals(range, accountId);
      final previous = previousRange == null
          ? null
          : _insightTotals(previousRange, accountId);
      final categories = _insightGroups(
        range,
        accountId,
        InsightDimension.category,
      );
      final merchants = _insightGroups(
        range,
        accountId,
        InsightDimension.merchant,
      );
      final hasExcludedBanks = db
          .select('SELECT 1 FROM bank_connection_exclusions LIMIT 1')
          .isNotEmpty;
      final snapshots = db
          .select(
            hasExcludedBanks
                ? '''
        WITH recent AS (SELECT * FROM insight_snapshots WHERE day<=? ORDER BY day DESC LIMIT 3660)
        SELECT s.day,s.captured_at,
          SUM(CASE WHEN a.balance_minor>=0 THEN a.balance_minor ELSE 0 END) AS assets_minor,
          SUM(CASE WHEN a.balance_minor<0 THEN -a.balance_minor ELSE 0 END) AS debts_minor,
          COUNT(*) AS account_count,MIN(a.bank_retrieved_at) AS oldest_bank_balance_at,
          SUM(CASE WHEN (a.bank_retrieved_at IS NOT NULL AND julianday(s.captured_at)-julianday(a.bank_retrieved_at)>=2)
            OR(a.bank_retrieved_at IS NULL AND EXISTS(SELECT 1 FROM bank_accounts b WHERE b.account_id=a.account_id))
            THEN 1 ELSE 0 END) AS stale_bank_count
        FROM recent s JOIN insight_snapshot_accounts a ON a.day=s.day
        WHERE NOT EXISTS(SELECT 1 FROM bank_accounts b JOIN bank_connection_exclusions x
          ON x.connection_id=b.connection_id WHERE b.account_id=a.account_id)
        GROUP BY s.day ORDER BY s.day
      '''
                : '''
        SELECT * FROM (SELECT * FROM insight_snapshots WHERE day<=? ORDER BY day DESC LIMIT 3660) ORDER BY day
      ''',
            [_date(now)],
          )
          .map(
            (r) => NetWorthSnapshot(
              day: DateTime.parse(r['day'] as String),
              capturedAt: DateTime.parse(r['captured_at'] as String),
              assetsMinor: r['assets_minor'] as int,
              debtsMinor: r['debts_minor'] as int,
              accountCount: r['account_count'] as int,
              oldestBankBalanceAt: _optionalTime(r['oldest_bank_balance_at']),
              staleBankCount: r['stale_bank_count'] as int,
            ),
          )
          .toList();
      // Bounded independent history for cadence, not restricted by the report
      // period. Keep account filter so the user can inspect one source account.
      final (historyWhere, historyParams) = _filter(
        DateRange(
          start: insightDate(insightDay(now) - 1100),
          endExclusive: insightDate(insightDay(now) + 1),
        ),
        accountId,
      );
      final history = db.select('''
        SELECT *
        FROM ledger_read WHERE $historyWhere AND is_pending=0 AND needs_review=0
          AND ((kind='income' AND amount_minor>0) OR (kind='expense' AND amount_minor<0))
        ORDER BY occurred_on DESC,id DESC LIMIT 10001
      ''', historyParams);
      final result = InsightsBundle(
        asOf: now,
        accountId: accountId,
        comparison: CashflowComparison(
          range: range,
          current: current,
          previousRange: previousRange,
          previous: previous,
        ),
        snapshots: List.unmodifiable(snapshots),
        categories: List.unmodifiable(categories.take(100)),
        merchants: List.unmodifiable(merchants.take(100)),
        categoriesTruncated: categories.length > 100,
        merchantsTruncated: merchants.length > 100,
        recurringTruncated: history.length > 10000,
        recurring: detectRecurringCandidates(
          history
              .take(10000)
              .map(
                (row) => LedgerEntry(
                  id: row['id'] as String,
                  accountId: row['account_id'] as String,
                  occurredOn: DateTime.parse(row['occurred_on'] as String),
                  payee: row['payee'] as String,
                  category: row['category'] as String,
                  amountMinor: row['amount_minor'] as int,
                  kind: FlowKind.values.byName(row['kind'] as String),
                  isImported: row['is_imported'] == 1,
                ),
              ),
          now: now,
          plans: _readScheduledItems(),
        ),
      );
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  InsightDetailPage _insightTransactions(Map<String, Object?> args) {
    final offset = args['offset'] as int, limit = args['limit'] as int;
    if (offset < 0 || limit < 1 || limit > 100)
      throw ArgumentError('Invalid insight page.');
    final value = _text(
      args['value'] as String,
      'Insight filter',
      200,
      allowEmpty: true,
    );
    final dimension = args['dimension'] as InsightDimension;
    final (where, params) = _filter(
      args['range'] as DateRange,
      args['accountId'] as String?,
    );
    final isCategory = dimension == InsightDimension.category;
    final read = isCategory
        ? allocationRead(db, where, params)
        : (cte: '', source: 'ledger_read', filter: where);
    final select = isCategory
        ? '''
      SELECT ledger_id AS selected_id,SUM(amount_minor) AS included_amount
      FROM ${read.source} WHERE ${read.filter} AND category=? AND is_pending=0 AND needs_review=0 AND kind!='transfer'
      GROUP BY ledger_id
    '''
        : '''
      SELECT id AS selected_id,amount_minor AS included_amount FROM ledger_read
      WHERE $where AND lower(trim(payee))=? AND is_pending=0 AND needs_review=0 AND kind!='transfer'
    ''';
    final rows = db.select(
      '''
      ${read.cte}
      SELECT l.*,s.included_amount,${_entryColumns('l')}
      FROM ($select) s JOIN ledger_read l ON l.id=s.selected_id
      ORDER BY l.occurred_on DESC,l.id DESC LIMIT ? OFFSET ?
    ''',
      [...params, value, limit + 1, offset],
    );
    return InsightDetailPage(
      rows: rows
          .take(limit)
          .map(
            (row) => InsightDetail(
              entry: _entry(row),
              includedAmountMinor: row['included_amount'] as int,
            ),
          )
          .toList(),
      hasMore: rows.length > limit,
    );
  }
}
