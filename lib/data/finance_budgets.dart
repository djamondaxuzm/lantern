part of 'finance_repository.dart';

const _spendingGoalsTableSql =
    '''
CREATE TABLE spending_goals (
  category TEXT PRIMARY KEY NOT NULL CHECK(length(trim(category)) BETWEEN 1 AND 80 AND category=trim(category)),
  limit_minor INTEGER NOT NULL CHECK(typeof(limit_minor)='integer' AND limit_minor BETWEEN 1 AND $maxMoneyMinor)
)
''';

void _validateSpendingGoalsSchema(Database database) {
  final rows = database.select(
    "SELECT type,sql FROM sqlite_master WHERE name='spending_goals'",
  );
  if (rows.length != 1 ||
      rows.single['type'] != 'table' ||
      _normalizedIntegritySql(rows.single['sql'] as String? ?? '') !=
          _normalizedIntegritySql(_spendingGoalsTableSql)) {
    throw StateError(
      'The spending-goal table is missing or altered. The database was not changed.',
    );
  }
}

extension FinanceBudgets on FinanceRepository {
  /// Repeating calendar-month limits, with actuals through the supplied day.
  /// Account, search, and report-period filters intentionally do not apply.
  Future<SpendingGoalsSummary> loadSpendingGoals(DateTime now) =>
      _request('spendingGoals', {'now': now});

  Future<void> saveSpendingGoal({
    required String category,
    required int limitMinor,
  }) => _request('spendingGoalSave', {
    'category': category,
    'limitMinor': limitMinor,
  });

  Future<void> deleteSpendingGoal(String category) =>
      _request('spendingGoalDelete', {'category': category});
}

extension _SpendingGoals on _Database {
  void _migrateSpendingGoalsSchema() {
    if ((db.select('PRAGMA user_version').single['user_version'] as int) >= 7) {
      return;
    }
    _atomic(() {
      final version =
          db.select('PRAGMA user_version').single['user_version'] as int;
      if (version >= 7) return;
      if (version != 6)
        throw StateError('Unsupported spending-goal migration.');
      // A conflicting object is not ours to adopt or overwrite.
      if (db
          .select("SELECT name FROM sqlite_master WHERE name='spending_goals'")
          .isNotEmpty) {
        throw StateError(
          'An existing object conflicts with spending goals. The database was not changed.',
        );
      }
      db.execute(_spendingGoalsTableSql);
      _validateSpendingGoalsSchema(db);
      db.execute('PRAGMA user_version=7');
    });
  }

  SpendingGoalsSummary _loadSpendingGoals(DateTime now) {
    final start = DateTime(now.year, now.month);
    final end = DateTime(now.year, now.month + 1);
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final bounds = [_date(start), _date(tomorrow)];
    db.execute('BEGIN');
    try {
      final allocation = allocationRead(
        db,
        'occurred_on>=? AND occurred_on<?',
        bounds,
      );
      final actuals = <String, int>{
        for (final row in db.select('''
          ${allocation.cte}
          SELECT category,SUM(-amount_minor) AS spent
          FROM ${allocation.source}
          WHERE ${allocation.filter} AND kind='expense'
            AND is_pending=0 AND needs_review=0
          GROUP BY category
        ''', bounds))
          row['category'] as String: row['spent'] as int,
      };
      final goals = db
          .select(
            'SELECT category,limit_minor FROM spending_goals ORDER BY category COLLATE NOCASE,category',
          )
          .map(
            (row) => SpendingGoalProgress(
              category: row['category'] as String,
              limitMinor: row['limit_minor'] as int,
              spentMinor: actuals[row['category']] ?? 0,
            ),
          )
          .toList(growable: false);
      final categories =
          <String>{
            ...defaultSpendingGoalCategories,
            for (final row in db.select('''
          SELECT category FROM ledger WHERE kind='expense'
          UNION SELECT p.category FROM transaction_splits p
            JOIN ledger l ON l.id=p.ledger_id WHERE l.kind='expense'
          UNION SELECT category FROM category_rules
          UNION SELECT category FROM spending_goals
        '''))
              row['category'] as String,
          }.where((value) => value.trim().isNotEmpty).toList()..sort((a, b) {
            final comparison = a.toLowerCase().compareTo(b.toLowerCase());
            return comparison == 0 ? a.compareTo(b) : comparison;
          });
      final excluded = db.select('''
        SELECT COALESCE(SUM(is_pending),0) AS pending,
          COALESCE(SUM(needs_review),0) AS review
        FROM ledger_read
        WHERE occurred_on>=? AND occurred_on<? AND kind='expense'
      ''', bounds).single;
      final summary = SpendingGoalsSummary(
        monthStart: start,
        monthEndExclusive: end,
        throughDate: today,
        goals: goals,
        availableCategories: categories,
        pendingCount: excluded['pending'] as int,
        reviewCount: excluded['review'] as int,
      );
      db.execute('COMMIT');
      return summary;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  Null _saveSpendingGoal(Map<String, Object?> args) {
    final category = _text(args['category'] as String, 'Category', 80);
    final limit = args['limitMinor'] as int;
    if (limit <= 0 || limit > maxMoneyMinor) {
      throw ArgumentError('Enter a monthly limit greater than zero.');
    }
    _atomic(
      () => db.execute(
        '''
      INSERT INTO spending_goals(category,limit_minor) VALUES(?,?)
      ON CONFLICT(category) DO UPDATE SET limit_minor=excluded.limit_minor
    ''',
        [category, limit],
      ),
    );
    return null;
  }

  Null _deleteSpendingGoal(String value) {
    final category = _text(value, 'Category', 80);
    _atomic(
      () =>
          db.execute('DELETE FROM spending_goals WHERE category=?', [category]),
    );
    return null;
  }
}
