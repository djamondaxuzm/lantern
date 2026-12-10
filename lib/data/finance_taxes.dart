part of 'finance_repository.dart';

const _taxProfileMaximumBytes = 32768;

const _taxProfilesSql = '''
CREATE TABLE tax_profiles(
  year INTEGER PRIMARY KEY NOT NULL CHECK(typeof(year)='integer' AND year BETWEEN 1900 AND 9998),
  profile_json TEXT NOT NULL CHECK(typeof(profile_json)='text' AND length(profile_json) BETWEEN 2 AND 32768)
)
''';

void _validateTaxSchema(Database database) {
  final rows = database.select(
    "SELECT type,sql FROM sqlite_master WHERE name='tax_profiles'",
  );
  if (rows.length != 1 ||
      rows.single['type'] != 'table' ||
      _normalizedIntegritySql(rows.single['sql'] as String? ?? '') !=
          _normalizedIntegritySql(_taxProfilesSql)) {
    throw StateError(
      'The tax-profile table is missing or altered. The database was not changed.',
    );
  }
}

void _validateTaxYear(int year) {
  // Keep the exclusive end inside Dart's supported four-digit date format.
  // Calculation-rule coverage belongs to the tax model, not database migration.
  if (year < 1900 || year > 9998) {
    throw ArgumentError('Choose a supported four-digit tax year.');
  }
}

extension FinanceTaxes on FinanceRepository {
  Future<TaxProfile?> getTaxProfile(int year) =>
      _request('taxProfile', {'year': year});

  Future<void> saveTaxProfile(TaxProfile profile) =>
      _request('taxProfileSave', {'profile': profile});

  Future<void> deleteTaxProfile(int year) =>
      _request('taxProfileDelete', {'year': year});

  /// Recorded income is a review aid, never automatic proof of taxable income.
  /// Values cover the selected calendar year across included accounts, separate
  /// from the Overview's date/account/search filters. Pending/review counts may
  /// overlap; neither contributes to the posted income total.
  Future<TaxIncomeSummary> getTaxIncome(int year) =>
      _request('taxIncome', {'year': year});
}

extension _TaxOperations on _Database {
  void _migrateTaxSchema() {
    if (db.userVersion >= 9) return;
    _atomic(() {
      if (db.userVersion >= 9) return;
      if (db.userVersion != 8) {
        throw StateError('Unsupported tax-profile migration.');
      }
      if (db
          .select("SELECT name FROM sqlite_master WHERE name='tax_profiles'")
          .isNotEmpty) {
        throw StateError(
          'An existing object conflicts with tax profiles. The database was not changed.',
        );
      }
      db.execute(_taxProfilesSql);
      _validateTaxSchema(db);
      db.userVersion = 9;
    });
  }

  TaxProfile? _getTaxProfile(int year) {
    _validateTaxYear(year);
    final rows = db.select(
      'SELECT year,profile_json FROM tax_profiles WHERE year=?',
      [year],
    );
    if (rows.isEmpty) return null;
    final text = rows.single['profile_json'];
    if (text is! String || utf8.encode(text).length > _taxProfileMaximumBytes) {
      throw StateError('The saved tax profile is invalid or too large.');
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid tax profile.');
      }
      final profile = TaxProfile.fromJson(Map<String, Object?>.from(decoded));
      validateTaxProfile(profile);
      if (profile.year != year) {
        throw const FormatException('Tax profile year does not match.');
      }
      return profile;
    } catch (_) {
      // Do not echo a malformed JSON payload containing financial inputs.
      throw StateError(
        'The saved tax profile is invalid. No financial records were changed.',
      );
    }
  }

  Null _saveTaxProfile(TaxProfile profile) {
    _validateTaxYear(profile.year);
    validateTaxProfile(profile);
    final text = jsonEncode(profile.toJson());
    if (utf8.encode(text).length > _taxProfileMaximumBytes) {
      throw ArgumentError('The tax profile exceeds its supported size.');
    }
    _atomic(() {
      db.execute(
        '''INSERT INTO tax_profiles(year,profile_json) VALUES(?,?)
        ON CONFLICT(year) DO UPDATE SET profile_json=excluded.profile_json''',
        [profile.year, text],
      );
    });
    return null;
  }

  Null _deleteTaxProfile(int year) {
    _validateTaxYear(year);
    _atomic(() {
      db.execute('DELETE FROM tax_profiles WHERE year=?', [year]);
    });
    return null;
  }

  TaxIncomeSummary _getTaxIncome(int year) {
    _validateTaxYear(year);
    final bounds = [_date(DateTime(year)), _date(DateTime(year + 1))];
    const where = 'occurred_on>=? AND occurred_on<?';
    // Category allocations and parent counts share one consistent read snapshot.
    db.execute('BEGIN');
    try {
      final totals = db.select('''
        SELECT
          COALESCE(SUM(CASE WHEN is_pending=0 AND needs_review=0 THEN amount_minor ELSE 0 END),0) AS income,
          COALESCE(SUM(CASE WHEN is_pending=0 AND needs_review=0 THEN 1 ELSE 0 END),0) AS entries,
          COALESCE(SUM(CASE WHEN is_pending=1 THEN amount_minor ELSE 0 END),0) AS pending_income,
          COALESCE(SUM(is_pending),0) AS pending_count,
          COALESCE(SUM(needs_review),0) AS review_count
        FROM ledger_read WHERE $where AND kind='income'
      ''', bounds).single;
      final allocation = allocationRead(db, where, bounds);
      final categories = db
          .select('''
        ${allocation.cte}
        SELECT category,SUM(amount_minor) AS income,
          COUNT(DISTINCT ledger_id) AS entries
        FROM ${allocation.source}
        WHERE ${allocation.filter} AND kind='income'
          AND is_pending=0 AND needs_review=0
        GROUP BY category
        ORDER BY income DESC,category COLLATE NOCASE,category
      ''', bounds)
          .map(
            (row) => TaxIncomeCategory(
              category: row['category'] as String,
              incomeMinor: row['income'] as int,
              entryCount: row['entries'] as int,
            ),
          )
          .toList(growable: false);
      final result = TaxIncomeSummary(
        year: year,
        incomeMinor: totals['income'] as int,
        entryCount: totals['entries'] as int,
        pendingIncomeMinor: totals['pending_income'] as int,
        pendingCount: totals['pending_count'] as int,
        reviewCount: totals['review_count'] as int,
        categories: categories,
      );
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
