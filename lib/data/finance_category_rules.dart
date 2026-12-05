part of 'finance_repository.dart';

const _recordCategorySql = '''
  INSERT INTO ledger_category_state(ledger_id,origin,rule_id,rule_revision,category_revision) VALUES(?,?,?,?,1)
  ON CONFLICT(ledger_id) DO UPDATE SET origin=excluded.origin,rule_id=excluded.rule_id,rule_revision=excluded.rule_revision,category_revision=category_revision+1
''';

class _CategoryChoice {
  const _CategoryChoice(
    this.category,
    this.origin, [
    this.ruleId,
    this.ruleRevision,
  ]);
  final String category;
  final CategoryOrigin origin;
  final String? ruleId;
  final int? ruleRevision;
}

class _CategoryPrepared {
  const _CategoryPrepared(
    this.preview,
    this.expected,
    this.catalog,
    this.createdAt,
  );
  final CategoryRulePreview preview;
  final Map<String, Map<String, Object?>> expected;
  final String catalog;
  final DateTime createdAt;
}

const _categorySnapshotFields = [
  'account_id',
  'occurred_on',
  'payee',
  'category',
  'kind',
  'amount_minor',
  'is_pending',
  'category_origin',
  'category_revision',
];

extension _CategoryRules on _Database {
  void _migrateCategoryRules() {
    final version =
        db.select('PRAGMA user_version').single['user_version'] as int;
    if (version >= 5) return;
    if (version != 4) throw StateError('Unsupported category-rule migration.');
    _atomic(() {
      final current =
          db.select('PRAGMA user_version').single['user_version'] as int;
      if (current >= 5) return; // Another opener may already have reached v6.
      if (current != 4) throw StateError('The database version changed.');
      db.execute('''
        CREATE TABLE category_rules (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 120),
          merchant_text TEXT NOT NULL CHECK(length(trim(merchant_text)) BETWEEN 1 AND 200),
          category TEXT NOT NULL CHECK(length(trim(category)) BETWEEN 1 AND 80),
          match_mode TEXT NOT NULL CHECK(match_mode IN ('exact','contains')),
          account_id TEXT REFERENCES accounts(id) ON DELETE RESTRICT,
          enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
          priority INTEGER NOT NULL CHECK(priority BETWEEN 0 AND 1000000),
          revision INTEGER NOT NULL CHECK(revision > 0)
        );
        CREATE TABLE ledger_category_state (
          ledger_id TEXT PRIMARY KEY REFERENCES ledger(id) ON DELETE CASCADE,
          origin TEXT NOT NULL CHECK(origin IN ('manual','file','provider','uncategorized','rule','unlocked')),
          rule_id TEXT REFERENCES category_rules(id) ON DELETE SET NULL,
          rule_revision INTEGER,
          category_revision INTEGER NOT NULL DEFAULT 1 CHECK(category_revision > 0)
        );
        CREATE INDEX category_rules_order ON category_rules(priority,id);
        INSERT INTO ledger_category_state(ledger_id,origin)
          SELECT l.id, CASE WHEN b.ledger_id IS NOT NULL AND b.user_classified = 0
            THEN CASE WHEN l.category = 'Uncategorized' THEN 'uncategorized' ELSE 'provider' END
            ELSE 'manual' END
          FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id=l.id;
        PRAGMA user_version=5;
      ''');
      if (db.select('PRAGMA foreign_key_check').isNotEmpty)
        throw StateError('Category migration failed a reference check.');
    });
  }

  List<CategoryRule> _categoryRules() => db
      .select('SELECT * FROM category_rules ORDER BY priority,id')
      .map(
        (row) => CategoryRule(
          id: row['id'] as String,
          name: row['name'] as String,
          merchantText: row['merchant_text'] as String,
          category: row['category'] as String,
          matchMode: CategoryMatchMode.values.byName(
            row['match_mode'] as String,
          ),
          accountId: row['account_id'] as String?,
          enabled: row['enabled'] == 1,
          priority: row['priority'] as int,
          revision: row['revision'] as int,
        ),
      )
      .toList(growable: false);

  String _ruleCatalog(List<CategoryRule> rules) => sha256
      .convert(
        utf8.encode(
          jsonEncode(
            rules
                .map(
                  (rule) => [
                    rule.id,
                    rule.revision,
                    rule.priority,
                    rule.name,
                    rule.merchantText,
                    rule.category,
                    rule.matchMode.name,
                    rule.accountId,
                    rule.enabled,
                  ],
                )
                .toList(),
          ),
        ),
      )
      .toString();

  String _saveCategoryRule(CategoryRule rule) => _atomic(() {
    final name = _text(rule.name, 'Rule name', 120);
    final merchant = _text(rule.merchantText, 'Merchant text', 200);
    final category = _text(rule.category, 'Category', 80);
    if (rule.priority < 0 || rule.priority > 1000000)
      throw ArgumentError('Invalid rule priority.');
    if (rule.accountId != null) _requireAccount(rule.accountId!);
    final id = rule.id.isEmpty ? _id() : _text(rule.id, 'Rule ID', 100);
    if (rule.id.isEmpty) {
      if (rule.revision != 0)
        throw ArgumentError('A new rule cannot have an existing revision.');
      if ((db.select('SELECT count(*) AS n FROM category_rules').single['n']
              as int) >=
          500)
        throw StateError('Keep at most 500 category rules.');
      final priority =
          (db
                  .select(
                    'SELECT COALESCE(MAX(priority),-1)+1 AS next FROM category_rules',
                  )
                  .single['next']
              as int);
      if (priority > 1000000)
        throw StateError('Reorder existing rules before adding another.');
      db.execute(
        'INSERT INTO category_rules(id,name,merchant_text,category,match_mode,account_id,enabled,priority,revision) VALUES(?,?,?,?,?,?,?,?,1)',
        [
          id,
          name,
          merchant,
          category,
          rule.matchMode.name,
          rule.accountId,
          rule.enabled ? 1 : 0,
          priority,
        ],
      );
    } else {
      final existing = db.select(
        'SELECT revision FROM category_rules WHERE id=?',
        [id],
      );
      if (existing.isEmpty || existing.single['revision'] != rule.revision)
        throw StateError('This rule changed. Refresh before saving.');
      db.execute(
        'UPDATE category_rules SET name=?,merchant_text=?,category=?,match_mode=?,account_id=?,enabled=?,priority=?,revision=revision+1 WHERE id=?',
        [
          name,
          merchant,
          category,
          rule.matchMode.name,
          rule.accountId,
          rule.enabled ? 1 : 0,
          rule.priority,
          id,
        ],
      );
    }
    return id;
  });

  Null _deleteCategoryRule(String id) {
    _atomic(() {
      if (db.select('SELECT 1 FROM category_rules WHERE id=?', [id]).isEmpty)
        throw StateError('This rule no longer exists.');
      db.execute('DELETE FROM category_rules WHERE id=?', [id]);
    });
    return null;
  }

  Null _reorderCategoryRules(List<String> ids) {
    _atomic(() {
      final current = _categoryRules().map((rule) => rule.id).toSet();
      if (current.length != ids.length ||
          ids.toSet().length != ids.length ||
          !current.containsAll(ids))
        throw StateError('The rule list changed. Refresh before reordering.');
      for (var index = 0; index < ids.length; index++) {
        db.execute(
          'UPDATE category_rules SET priority=?,revision=revision+1 WHERE id=?',
          [index, ids[index]],
        );
      }
    });
    return null;
  }

  _CategoryChoice _chooseCategory(
    CategoryRuleMatcher rules,
    String accountId,
    String merchant,
    String category,
    CategoryOrigin origin,
  ) {
    if (categoryOriginLocked(origin)) return _CategoryChoice(category, origin);
    final match = rules.match(accountId, merchant);
    return match == null
        ? _CategoryChoice(category, origin)
        : _CategoryChoice(
            match.category,
            CategoryOrigin.rule,
            match.id,
            match.revision,
          );
  }

  void _recordCategory(
    String id,
    CategoryOrigin origin, {
    String? ruleId,
    int? ruleRevision,
    PreparedStatement? statement,
  }) {
    final values = <Object?>[id, origin.name, ruleId, ruleRevision];
    if (statement == null) {
      db.execute(_recordCategorySql, values);
    } else {
      statement.execute(values);
    }
  }

  Null _allowCategoryRules(String id) {
    _atomic(() {
      _requireUnmatched(id);
      if (db.select('SELECT 1 FROM transaction_split_sets WHERE ledger_id=?', [
        id,
      ]).isNotEmpty)
        throw StateError(
          'Edit this transaction’s split categories instead of applying a parent category rule.',
        );
      if (db.select('SELECT 1 FROM ledger_read WHERE id=?', [id]).isEmpty)
        throw StateError('This transaction no longer exists.');
      _recordCategory(id, CategoryOrigin.unlocked);
    });
    return null;
  }

  CategoryRulePreview _previewCategoryRules(Map<String, Object?> args) {
    db.execute('BEGIN');
    try {
      final rules = _categoryRules();
      final matcher = CategoryRuleMatcher(rules);
      final range = args['range'] as DateRange? ?? DateRange();
      final (where, params) = _filter(range, args['accountId'] as String?);
      final rows = db.select(
        '''SELECT l.*, COALESCE(s.origin,'manual') AS category_origin,COALESCE(s.category_revision,0) AS category_revision
        FROM ledger_read l LEFT JOIN ledger_category_state s ON s.ledger_id=l.id WHERE $where ORDER BY l.occurred_on DESC,l.id DESC LIMIT 50001''',
        params,
      );
      if (rows.length > 50000)
        throw StateError(
          'Preview at most 50,000 transactions. Choose a shorter period.',
        );
      var protected = 0;
      var unchanged = 0;
      final changes = <CategoryRuleChange>[];
      final expected = <String, Map<String, Object?>>{};
      for (final row in rows) {
        final origin = CategoryOrigin.values.byName(
          row['category_origin'] as String,
        );
        if (categoryOriginLocked(origin)) {
          protected++;
          continue;
        }
        final match = matcher.match(
          row['account_id'] as String,
          row['payee'] as String,
        );
        if (match == null || match.category == row['category']) {
          unchanged++;
          continue;
        }
        final id = row['id'] as String;
        changes.add(
          CategoryRuleChange(
            entryId: id,
            occurredOn: DateTime.parse(row['occurred_on'] as String),
            payee: row['payee'] as String,
            amountMinor: row['amount_minor'] as int,
            oldCategory: row['category'] as String,
            newCategory: match.category,
            ruleId: match.id,
            ruleName: match.name,
          ),
        );
        expected[id] = {
          for (final field in _categorySnapshotFields) field: row[field],
        };
      }
      final preview = CategoryRulePreview(
        id: _id(),
        changes: List.unmodifiable(changes),
        protectedCount: protected,
        unchangedCount: unchanged,
      );
      while (_categoryPreviews.length >= 4) {
        _categoryPreviews.remove(_categoryPreviews.keys.first);
      }
      _categoryPreviews[preview.id] = _CategoryPrepared(
        preview,
        expected,
        _ruleCatalog(rules),
        DateTime.now(),
      );
      db.execute('COMMIT');
      return preview;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  int _commitCategoryPreview(Map<String, Object?> args) => _atomic(() {
    final prepared = _categoryPreviews[args['previewId'] as String];
    if (prepared == null ||
        DateTime.now().difference(prepared.createdAt) >
            const Duration(minutes: 30))
      throw StateError('This category preview expired. Preview again.');
    final ids = args['entryIds'] as Set<String>;
    if (ids.isEmpty || ids.any((id) => !prepared.expected.containsKey(id)))
      throw ArgumentError('Choose valid preview transactions.');
    final rules = _categoryRules();
    if (_ruleCatalog(rules) != prepared.catalog)
      throw StateError(
        'Category rules changed. Preview again before applying.',
      );
    for (final change in prepared.preview.changes.where(
      (change) => ids.contains(change.entryId),
    )) {
      final rows = db.select(
        '''SELECT l.*,COALESCE(s.origin,'manual') AS category_origin,COALESCE(s.category_revision,0) AS category_revision
        FROM ledger_read l LEFT JOIN ledger_category_state s ON s.ledger_id=l.id WHERE l.id=?''',
        [change.entryId],
      );
      final expected = prepared.expected[change.entryId]!;
      if (rows.isEmpty ||
          _categorySnapshotFields.any(
            (field) => rows.single[field] != expected[field],
          ) ||
          categoryOriginLocked(
            CategoryOrigin.values.byName(
              rows.single['category_origin'] as String,
            ),
          ))
        throw StateError(
          'Transactions changed since preview. Preview again before applying.',
        );
      final rule = rules.singleWhere((rule) => rule.id == change.ruleId);
      _historyTouch(change.entryId);
      db.execute('UPDATE ledger SET category=? WHERE id=?', [
        change.newCategory,
        change.entryId,
      ]);
      _recordCategory(
        change.entryId,
        CategoryOrigin.rule,
        ruleId: rule.id,
        ruleRevision: rule.revision,
      );
    }
    return ids.length;
  });
}
