part of 'finance_repository.dart';

extension _AccountValuations on _Database {
  void _migrateAccountKinds() {
    final version = db.select('PRAGMA user_version').single['user_version'];
    if (version >= 3) return;
    if (version != 2) throw StateError('Unsupported account migration.');
    // SQLite's table-rebuild procedure requires disabling enforcement outside
    // the transaction. Existing references keep the original `accounts` name.
    db.execute('PRAGMA foreign_keys = OFF');
    try {
      _atomic(() {
        final current = db.select('PRAGMA user_version').single['user_version'];
        if (current >= 3) return; // Another app instance finished first.
        if (current != 2) throw StateError('The database version changed.');
        const expected = {
          'id',
          'name',
          'institution',
          'kind',
          'currency',
          'opening_minor',
        };
        final columns = db
            .select('PRAGMA table_xinfo(accounts)')
            .map((row) => row['name'])
            .toSet();
        if (columns.length != expected.length ||
            !columns.containsAll(expected)) {
          throw StateError(
            'This account schema contains unsupported columns. Nothing was removed.',
          );
        }
        final originalSql =
            db
                    .select(
                      "SELECT sql FROM sqlite_master WHERE type='table' AND name='accounts'",
                    )
                    .single['sql']
                as String;
        final header = RegExp(
          r'^CREATE\s+TABLE\s+(?:"accounts"|`accounts`|\[accounts\]|accounts)\s*\(',
          caseSensitive: false,
        );
        if (!header.hasMatch(originalSql)) {
          throw StateError(
            'The account table definition is unsupported. It was not changed.',
          );
        }
        var newSql = originalSql.replaceFirst(
          header,
          'CREATE TABLE accounts_v3 (',
        );
        final oldKindCheck = RegExp(
          r"CHECK\s*\(\s*kind\s+IN\s*\(\s*'checking'\s*,\s*'savings'\s*,\s*'creditCard'\s*,\s*'cash'\s*\)\s*\)",
          caseSensitive: false,
        );
        const expandedCheck =
            "CHECK(kind IN ('checking','savings','creditCard','cash','asset','liability'))";
        if (oldKindCheck.allMatches(newSql).length == 1) {
          newSql = newSql.replaceFirst(oldKindCheck, expandedCheck);
        } else if (!RegExp(
          r'\bCHECK\b',
          caseSensitive: false,
        ).hasMatch(newSql)) {
          // Some early databases had no CHECK constraints. Preserve their
          // other declarations and add only the account-kind constraint.
          final closing = newSql.lastIndexOf(')');
          newSql =
              '${newSql.substring(0, closing)}, $expandedCheck${newSql.substring(closing)}';
        } else {
          throw StateError(
            'The account type constraint is unsupported. It was not changed.',
          );
        }
        final saved = db
            .select('''SELECT type,name,sql FROM sqlite_master
          WHERE sql IS NOT NULL AND (type IN ('trigger','view') OR (type='index' AND tbl_name='accounts'))
          ORDER BY type,name''')
            .map((row) => Map<String, Object?>.from(row))
            .toList();
        String quoted(String name) => '"${name.replaceAll('"', '""')}"';
        // Temporarily remove dependent views and triggers so ALTER TABLE cannot
        // rewrite their references or fail while the old table is absent.
        for (final object in saved) {
          if (object['type'] == 'trigger' || object['type'] == 'view') {
            db.execute(
              'DROP ${object['type']} ${quoted(object['name'] as String)}',
            );
          }
        }
        // Keep original inline UNIQUE, CHECK, foreign-key and table options;
        // the only constraint being relaxed is the recognized kind whitelist.
        db.execute(newSql);
        db.execute('''
          INSERT INTO accounts_v3(id,name,institution,kind,currency,opening_minor)
            SELECT id,name,institution,kind,currency,opening_minor FROM accounts;
          DROP TABLE accounts;
          ALTER TABLE accounts_v3 RENAME TO accounts;
        ''');
        for (final type in ['index', 'view', 'trigger']) {
          for (final object in saved.where(
            (object) => object['type'] == type,
          )) {
            db.execute(object['sql'] as String);
          }
        }
        if (db.select('PRAGMA foreign_key_check').isNotEmpty ||
            db.select('PRAGMA quick_check').single.values.first != 'ok') {
          throw StateError(
            'Account migration did not validate. Existing data was kept.',
          );
        }
        db.execute('PRAGMA user_version = 3');
      });
    } finally {
      db.execute('PRAGMA foreign_keys = ON');
    }
  }

  Null _updateAccountBalance(Map<String, Object?> args) {
    final target = args['balanceMinor'] as int;
    _amount(target, allowZero: true);
    final id = args['id'] as String;
    _atomic(() {
      _requireAccount(id);
      _requireManualAccount(id);
      final account = _accounts().singleWhere((account) => account.id == id);
      final opening =
          account.openingBalanceMinor + target - account.ledgerBalanceMinor;
      _amount(opening, allowZero: true);
      db.execute('UPDATE accounts SET opening_minor = ? WHERE id = ?', [
        opening,
        id,
      ]);
    });
    return null;
  }
}
