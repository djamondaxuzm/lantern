part of 'finance_repository.dart';

extension FinanceIntegrityRepository on FinanceRepository {
  Future<ReconciliationPreview> previewReconciliation({
    required String accountId,
    required DateTime startOn,
    required DateTime asOf,
    required int openingBalanceMinor,
    required int statementBalanceMinor,
  }) => _request('reconciliationPreview', {
    'accountId': accountId,
    'startOn': startOn,
    'asOf': asOf,
    'opening': openingBalanceMinor,
    'closing': statementBalanceMinor,
  });
  Future<String> saveReconciliation(String previewId, {String note = ''}) =>
      _request('reconciliationSave', {'previewId': previewId, 'note': note});
  Future<List<SavedReconciliation>> listReconciliations({
    String? accountId,
    int limit = 50,
    int offset = 0,
  }) => _request('reconciliations', {
    'accountId': accountId,
    'limit': limit,
    'offset': offset,
  });
  Future<List<TransferCandidate>> transferCandidates(
    String entryId, {
    int limit = 30,
  }) => _request('transferCandidates', {'id': entryId, 'limit': limit});
  Future<TransferMatchPreview> previewTransferMatch(
    String firstEntryId,
    String secondEntryId,
  ) => _request('transferMatchPreview', {
    'first': firstEntryId,
    'second': secondEntryId,
  });
  Future<String> confirmTransferMatch(String previewId) =>
      _request('transferMatchConfirm', {'previewId': previewId});
  Future<List<MatchedTransfer>> listTransferMatches({
    int limit = 50,
    int offset = 0,
  }) => _request('transferMatches', {'limit': limit, 'offset': offset});
  Future<void> unmatchTransfer(String matchId) =>
      _request('transferUnmatch', {'id': matchId});
  Future<TransactionSplitDetail> getTransactionSplits(String entryId) =>
      _request('transactionSplits', {'id': entryId});
  Future<void> setTransactionSplits(
    String entryId,
    List<TransactionSplit> splits,
  ) => _request('transactionSplitsSet', {'id': entryId, 'splits': splits});
  Future<void> clearTransactionSplits(String entryId) =>
      _request('transactionSplitsClear', {'id': entryId});
  Future<List<ChangeHistoryEntry>> listChangeHistory({
    int limit = 50,
    int offset = 0,
  }) => _request('changeHistory', {'limit': limit, 'offset': offset});
  Future<int> undoChange(String changeId) =>
      _request('undoChange', {'id': changeId});
}

const _integrityTables = <String, Set<String>>{
  'ledger_revisions': {'ledger_id', 'revision'},
  'statement_reconciliations': {
    'id',
    'account_id',
    'start_on',
    'as_of',
    'opening_minor',
    'closing_minor',
    'fingerprint',
    'verified_at',
    'note',
  },
  'transaction_split_sets': {'ledger_id', 'parent_amount', 'parent_kind'},
  'transaction_splits': {'ledger_id', 'position', 'category', 'amount_minor'},
  'transfer_matches': {
    'id',
    'first_entry_id',
    'second_entry_id',
    'first_before',
    'second_before',
    'first_facts',
    'second_facts',
    'first_revision',
    'second_revision',
    'matched_at',
    'active',
    'invalid_reason',
  },
  'integrity_flags': {'ledger_id', 'code', 'reason'},
  'change_history': {
    'id',
    'action',
    'label',
    'created_at',
    'entry_count',
    'undoable',
    'undone_at',
  },
  'change_items': {
    'change_id',
    'ledger_id',
    'before_json',
    'after_revision',
    'after_exists',
  },
  'ofx_import_rows': {
    'source_account',
    'fit_id',
    'account_id',
    'ledger_id',
    'financial_fingerprint',
  },
  'csv_mapping_profiles': {'id', 'profile_json'},
  'insight_snapshots': {
    'day',
    'captured_at',
    'assets_minor',
    'debts_minor',
    'account_count',
    'oldest_bank_balance_at',
    'stale_bank_count',
  },
  'insight_snapshot_accounts': {
    'day',
    'account_id',
    'name',
    'kind',
    'balance_minor',
    'bank_retrieved_at',
  },
};

// Reuse these definitions during both migration and validation. A same-name
// no-op trigger must not silently disable protection against stale undo.
final _integrityTriggers = <String, ({String table, String sql})>{
  for (final table in [
    'ledger',
    'ledger_category_state',
    'bank_transactions',
    'transaction_split_sets',
    'transaction_splits',
    'integrity_flags',
  ])
    for (final event in ['insert', 'update', 'delete'])
      'integrity_${table}_$event': (
        table: table,
        sql: _integrityTriggerSql(table, event),
      ),
};

String _integrityTriggerSql(String table, String event) {
  final column = table == 'ledger' ? 'id' : 'ledger_id';
  final row = event == 'delete' ? 'OLD' : 'NEW';
  final tracked = table == 'ledger'
      ? [
          'id',
          'account_id',
          'occurred_on',
          'payee',
          'category',
          'kind',
          'amount_minor',
          'note',
          'is_pending',
          'transfer_group',
        ]
      : table == 'bank_transactions'
      ? [
          'active',
          'needs_review',
          'user_classified',
          'kind_hint',
          'category_hint',
        ]
      : <String>[];
  final condition = event == 'update' && tracked.isNotEmpty
      ? 'WHEN ${tracked.map((c) => 'OLD.$c IS NOT NEW.$c').join(' OR ')}'
      : '';
  return '''CREATE TRIGGER integrity_${table}_$event AFTER $event ON $table $condition BEGIN
    INSERT INTO ledger_revisions(ledger_id,revision) VALUES($row.$column,1)
    ON CONFLICT(ledger_id) DO UPDATE SET revision=revision+1;
  END''';
}

String _normalizedIntegritySql(String sql) => sql
    .replaceAll(RegExp(r'\s+'), '')
    .replaceFirst(RegExp(r';$'), '')
    .toLowerCase();

const _integrityViews = <String, String>{
  'ledger_read': '''CREATE VIEW ledger_read AS SELECT l.*,CASE WHEN b.ledger_id IS NULL THEN 0 ELSE 1 END AS is_imported,
    CASE WHEN COALESCE(b.needs_review,0)=1 OR EXISTS(SELECT 1 FROM integrity_flags f WHERE f.ledger_id=l.id) THEN 1 ELSE 0 END AS needs_review
    FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id=l.id WHERE COALESCE(b.active,1)=1''',
  'ledger_allocations': '''CREATE VIEW ledger_allocations AS
    WITH valid AS(SELECT s.ledger_id,s.parent_amount,s.parent_kind FROM transaction_split_sets s
      JOIN transaction_splits p ON p.ledger_id=s.ledger_id GROUP BY s.ledger_id
      HAVING COUNT(*) BETWEEN 2 AND 50 AND SUM(p.amount_minor)=s.parent_amount
        AND((s.parent_amount>0 AND MIN(p.amount_minor)>0) OR(s.parent_amount<0 AND MAX(p.amount_minor)<0)))
    SELECT l.id AS ledger_id,p.position AS split_position,l.account_id,l.occurred_on,l.payee,p.category,l.kind,p.amount_minor,
      l.note,l.is_pending,l.transfer_group,l.is_imported,l.needs_review
    FROM ledger_read l JOIN valid v ON v.ledger_id=l.id AND v.parent_amount=l.amount_minor AND v.parent_kind=l.kind
      JOIN transaction_splits p ON p.ledger_id=l.id
    UNION ALL
    SELECT l.id,NULL,l.account_id,l.occurred_on,l.payee,l.category,l.kind,l.amount_minor,l.note,l.is_pending,l.transfer_group,l.is_imported,l.needs_review
    FROM ledger_read l WHERE NOT EXISTS(SELECT 1 FROM valid v WHERE v.ledger_id=l.id AND v.parent_amount=l.amount_minor AND v.parent_kind=l.kind)''',
};

void _validateIntegritySchema(Database db) {
  for (final entry in _integrityTables.entries) {
    final object = db.select(
      'SELECT type,sql FROM sqlite_master WHERE name=?',
      [entry.key],
    );
    if (object.length != 1 ||
        object.single['type'] != 'table' ||
        !(object.single['sql'] as String? ?? '')
            .trimLeft()
            .toUpperCase()
            .startsWith('CREATE TABLE ')) {
      throw StateError(
        'A required financial-integrity table is missing or altered. The database was not changed.',
      );
    }
    final columns = db
        .select('PRAGMA table_info(${entry.key})')
        .map((r) => r['name'])
        .toSet();
    if (!columns.containsAll(entry.value))
      throw StateError(
        'Required financial-integrity data is missing. The database was not changed.',
      );
  }
  for (final view in _integrityViews.entries) {
    final actual = db.select(
      "SELECT sql FROM sqlite_master WHERE type='view' AND name=?",
      [view.key],
    );
    if (actual.length != 1 ||
        _normalizedIntegritySql(actual.single['sql'] as String? ?? '') !=
            _normalizedIntegritySql(db.userVersion >= 8 && view.key == 'ledger_read'
              ? _deduplicatedLedgerView : view.value)) {
      throw StateError(
        'A required financial view is missing or altered. The database was not changed.',
      );
    }
  }
  for (final trigger in _integrityTriggers.entries) {
    final actual = db.select(
      "SELECT tbl_name,sql FROM sqlite_master WHERE type='trigger' AND name=?",
      [trigger.key],
    );
    if (actual.length != 1 ||
        actual.single['tbl_name'] != trigger.value.table ||
        _normalizedIntegritySql(actual.single['sql'] as String? ?? '') !=
            _normalizedIntegritySql(trigger.value.sql)) {
      throw StateError(
        'A required change-tracking trigger is missing or altered. The database was not changed.',
      );
    }
  }
}

extension _IntegritySchema on _Database {
  void _migrateIntegritySchema() {
    if ((db.select('PRAGMA user_version').single['user_version'] as int) >= 6)
      return;
    _atomic(() {
      final version = db.select('PRAGMA user_version').single['user_version'];
      if (version == 6) return;
      if (version != 5)
        throw StateError('Unsupported financial-integrity migration.');
      db.execute('''
        CREATE TABLE ledger_revisions(ledger_id TEXT PRIMARY KEY,revision INTEGER NOT NULL CHECK(revision>0));
        INSERT INTO ledger_revisions SELECT id,1 FROM ledger;
        CREATE TABLE statement_reconciliations(
          id TEXT PRIMARY KEY,account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
          start_on TEXT NOT NULL,as_of TEXT NOT NULL,opening_minor INTEGER NOT NULL,closing_minor INTEGER NOT NULL,
          fingerprint TEXT NOT NULL,verified_at TEXT NOT NULL,note TEXT NOT NULL DEFAULT '',CHECK(start_on<=as_of));
        CREATE INDEX reconciliation_account_period ON statement_reconciliations(account_id,start_on,as_of);
        CREATE TABLE transaction_split_sets(ledger_id TEXT PRIMARY KEY REFERENCES ledger(id) ON DELETE CASCADE,
          parent_amount INTEGER NOT NULL,parent_kind TEXT NOT NULL CHECK(parent_kind IN ('income','expense')));
        CREATE TABLE transaction_splits(ledger_id TEXT NOT NULL REFERENCES transaction_split_sets(ledger_id) ON DELETE CASCADE,
          position INTEGER NOT NULL CHECK(position BETWEEN 0 AND 49),category TEXT NOT NULL CHECK(length(trim(category)) BETWEEN 1 AND 80),
          amount_minor INTEGER NOT NULL CHECK(amount_minor!=0 AND amount_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor),PRIMARY KEY(ledger_id,position));
        CREATE TABLE transfer_matches(id TEXT PRIMARY KEY,first_entry_id TEXT NOT NULL,second_entry_id TEXT NOT NULL,
          first_before TEXT NOT NULL,second_before TEXT NOT NULL,first_facts TEXT NOT NULL,second_facts TEXT NOT NULL,
          first_revision INTEGER NOT NULL,second_revision INTEGER NOT NULL,matched_at TEXT NOT NULL,
          active INTEGER NOT NULL CHECK(active IN(0,1)),invalid_reason TEXT,CHECK(first_entry_id!=second_entry_id));
        CREATE INDEX transfer_match_first ON transfer_matches(first_entry_id) WHERE active=1;
        CREATE INDEX transfer_match_second ON transfer_matches(second_entry_id) WHERE active=1;
        CREATE INDEX ledger_match_candidate ON ledger(amount_minor,occurred_on,account_id) WHERE is_pending=0;
        CREATE TABLE integrity_flags(ledger_id TEXT NOT NULL REFERENCES ledger(id) ON DELETE CASCADE,
          code TEXT NOT NULL,reason TEXT NOT NULL,PRIMARY KEY(ledger_id,code));
        CREATE TABLE change_history(id TEXT PRIMARY KEY,action TEXT NOT NULL,label TEXT NOT NULL,created_at TEXT NOT NULL,
          entry_count INTEGER NOT NULL CHECK(entry_count>=0),undoable INTEGER NOT NULL CHECK(undoable IN(0,1)),undone_at TEXT);
        CREATE INDEX change_history_created ON change_history(created_at DESC,id DESC);
        CREATE TABLE change_items(change_id TEXT NOT NULL REFERENCES change_history(id) ON DELETE CASCADE,
          ledger_id TEXT NOT NULL,before_json TEXT,after_revision INTEGER NOT NULL,after_exists INTEGER NOT NULL CHECK(after_exists IN(0,1)),
          PRIMARY KEY(change_id,ledger_id));
        CREATE INDEX change_items_ledger ON change_items(ledger_id);
      ''');
      for (final trigger in _integrityTriggers.values) {
        db.execute(trigger.sql);
      }
      // Original ledger facts remain one row per transaction. Review flags and
      // category allocations are read layers, never extra balance transactions.
      db.execute('DROP VIEW ledger_read');
      for (final view in _integrityViews.values) {
        db.execute(view);
      }
      _migrateInsightsSchema();
      _migrateOfxSchema();
      _migrateCsvProfilesSchema();
      if (db.select('PRAGMA foreign_key_check').isNotEmpty)
        throw StateError(
          'Financial-integrity migration failed its reference check.',
        );
      db.execute('PRAGMA user_version=6');
    });
  }

  void _pageBounds(int limit, int offset, {int maximum = 100}) {
    if (limit < 1 || limit > maximum || offset < 0)
      throw ArgumentError('Invalid page bounds.');
  }

  LedgerEntry _integrityEntry(String id) {
    final rows = db.select(
      '''SELECT l.*,${_entryColumns('l')}
      FROM ledger_read l WHERE l.id=?''',
      [id],
    );
    if (rows.isEmpty)
      throw StateError(
        'This transaction is no longer available. Refresh the list.',
      );
    return _entry(rows.single);
  }

  int _revision(String id) =>
      db.select('SELECT revision FROM ledger_revisions WHERE ledger_id=?', [
            id,
          ]).firstOrNull?['revision']
          as int? ??
      0;
  String _hash(Object? value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  String _entryColumns(String alias) =>
      '''
    EXISTS(SELECT 1 FROM csv_import_rows c WHERE c.ledger_id=$alias.id) AS is_csv_imported,
    EXISTS(SELECT 1 FROM ofx_import_rows o WHERE o.ledger_id=$alias.id) AS is_ofx_imported,
    COALESCE((SELECT origin IN('manual','file') FROM ledger_category_state c WHERE c.ledger_id=$alias.id),1) AS category_locked,
    (SELECT COUNT(*) FROM transaction_splits s WHERE s.ledger_id=$alias.id) AS split_count,
    NOT EXISTS(SELECT 1 FROM transaction_split_sets s WHERE s.ledger_id=$alias.id AND(s.parent_amount!=$alias.amount_minor OR s.parent_kind!=$alias.kind
      OR(SELECT COUNT(*) FROM transaction_splits p WHERE p.ledger_id=s.ledger_id) NOT BETWEEN 2 AND 50
      OR COALESCE((SELECT SUM(p.amount_minor) FROM transaction_splits p WHERE p.ledger_id=s.ledger_id),0)!=s.parent_amount)) AS split_current,
    (SELECT id FROM transfer_matches m WHERE m.active=1 AND(m.first_entry_id=$alias.id OR m.second_entry_id=$alias.id) LIMIT 1) AS matched_transfer_id,
    (SELECT GROUP_CONCAT(reason,' ') FROM integrity_flags f WHERE f.ledger_id=$alias.id) AS integrity_warning
  ''';
}
