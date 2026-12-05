part of 'finance_repository.dart';

class _HistoryContext {
  const _HistoryContext(this.statement, this.captureBefore);
  final PreparedStatement statement;
  final bool captureBefore;
}

Map<String, Object?> _rowMap(Row row) => {
  for (final key in row.keys) key: row[key],
};

extension _ChangeHistory on _Database {
  Map<String, Object?>? _entrySnapshot(String id) {
    final row = db.select('SELECT * FROM ledger WHERE id=?', [id]);
    if (row.isEmpty) return null;
    Map<String, Object?>? one(String table) => db
        .select('SELECT * FROM $table WHERE ledger_id=?', [id])
        .map(_rowMap)
        .firstOrNull;
    return {
      'ledger': _rowMap(row.single),
      'revision': _revision(id),
      'accountName': _requireAccount(row.single['account_id'] as String),
      'category': one('ledger_category_state'),
      'splitSet': one('transaction_split_sets'),
      'splits': db
          .select(
            'SELECT * FROM transaction_splits WHERE ledger_id=? ORDER BY position',
            [id],
          )
          .map(_rowMap)
          .toList(),
      'csv': one('csv_import_rows'),
      'ofx': one('ofx_import_rows'),
      'bank': one('bank_transactions'),
      'flags': db
          .select(
            'SELECT * FROM integrity_flags WHERE ledger_id=? ORDER BY code',
            [id],
          )
          .map(_rowMap)
          .toList(),
    };
  }

  void _historyTouch(String id, {bool isNew = false}) {
    final context = _historyContext;
    if (context == null) return;
    if (!isNew &&
        db.select('SELECT 1 FROM temp.history_work WHERE ledger_id=?', [
          id,
        ]).isNotEmpty)
      return;
    final before = isNew || !context.captureBefore ? null : _entrySnapshot(id);
    context.statement.execute([id, before == null ? null : jsonEncode(before)]);
  }

  T _journalMutation<T>(
    String action,
    String label,
    T Function() operation, {
    bool undoable = true,
  }) => _atomic(() {
    if (_historyContext != null) return operation();
    db.execute(
      'CREATE TEMP TABLE IF NOT EXISTS history_work(ledger_id TEXT PRIMARY KEY,before_json TEXT)',
    );
    db.execute('DELETE FROM temp.history_work');
    final insert = db.prepare(
      'INSERT OR IGNORE INTO temp.history_work(ledger_id,before_json) VALUES(?,?)',
    );
    _historyContext = _HistoryContext(insert, undoable);
    try {
      final result = operation();
      final count =
          db.select('SELECT COUNT(*) AS n FROM temp.history_work').single['n']
              as int;
      if (count > 50000)
        throw StateError(
          'A single undoable change is limited to 50,000 transactions.',
        );
      if (count > 0) {
        final id = _auditEvent(
          action,
          count == 1 ? _singleEntryHistoryLabel(label) : label,
          count,
          undoable: undoable,
        );
        db.execute(
          '''INSERT INTO change_items(change_id,ledger_id,before_json,after_revision,after_exists)
          SELECT ?,w.ledger_id,w.before_json,COALESCE(r.revision,0),CASE WHEN l.id IS NULL THEN 0 ELSE 1 END
          FROM temp.history_work w LEFT JOIN ledger_revisions r ON r.ledger_id=w.ledger_id LEFT JOIN ledger l ON l.id=w.ledger_id''',
          [id],
        );
      }
      return result;
    } finally {
      _historyContext = null;
      insert.close();
      if (db
          .select(
            "SELECT 1 FROM sqlite_temp_master WHERE type='table' AND name='history_work'",
          )
          .isNotEmpty) {
        db.execute('DELETE FROM temp.history_work');
      }
    }
  });

  String _singleEntryHistoryLabel(String label) {
    final row = db.select(
      '''SELECT w.before_json,l.payee,l.amount_minor,a.name AS account_name
      FROM temp.history_work w LEFT JOIN ledger l ON l.id=w.ledger_id
      LEFT JOIN accounts a ON a.id=l.account_id LIMIT 1''',
    ).single;
    Object? payee = row['payee'], amount = row['amount_minor'];
    Object? account = row['account_name'];
    final before = row['before_json'];
    if (payee == null && before is String) {
      final snapshot = jsonDecode(before) as Map;
      final ledger = snapshot['ledger'] as Map;
      payee = ledger['payee'];
      amount = ledger['amount_minor'];
      account = snapshot['accountName'];
    }
    if (payee is! String || amount is! int || account is! String) return label;
    String brief(String value) {
      final cleaned = value.replaceAll(RegExp(r'\s+'), ' ').trim();
      return cleaned.length <= 120
          ? cleaned
          : '${cleaned.substring(0, 117)}...';
    }

    return '$label: ${brief(payee)} · ${amount > 0 ? '+' : ''}${formatMoney(amount)} · ${brief(account)}';
  }

  String _auditEvent(
    String action,
    String label,
    int count, {
    bool undoable = false,
  }) {
    final id = _id();
    db.execute(
      'INSERT INTO change_history(id,action,label,created_at,entry_count,undoable) VALUES(?,?,?,?,?,?)',
      [id, action, label, _utcTime(DateTime.now()), count, undoable ? 1 : 0],
    );
    return id;
  }

  List<ChangeHistoryEntry> _changeHistory(Map<String, Object?> args) {
    final limit = args['limit'] as int, offset = args['offset'] as int;
    _pageBounds(limit, offset);
    return db
        .select(
          'SELECT * FROM change_history ORDER BY created_at DESC,id DESC LIMIT ? OFFSET ?',
          [limit, offset],
        )
        .map(
          (r) => ChangeHistoryEntry(
            id: r['id'] as String,
            action: r['action'] as String,
            label: r['label'] as String,
            createdAt: DateTime.parse(r['created_at'] as String),
            entryCount: r['entry_count'] as int,
            undoAvailable: r['undoable'] == 1 && r['undone_at'] == null,
            undoneAt: _optionalTime(r['undone_at']),
          ),
        )
        .toList(growable: false);
  }

  int _undoChange(String changeId) => _atomic(() {
    final events = db.select('SELECT * FROM change_history WHERE id=?', [
      changeId,
    ]);
    if (events.isEmpty ||
        events.single['undoable'] != 1 ||
        events.single['undone_at'] != null)
      throw StateError('This change is not available to undo.');
    final items = db.select(
      '''SELECT i.*,r.revision,l.id AS current_id,l.account_id AS current_account,l.occurred_on AS current_date FROM change_items i
      LEFT JOIN ledger_revisions r ON r.ledger_id=i.ledger_id LEFT JOIN ledger l ON l.id=i.ledger_id
      WHERE i.change_id=? ORDER BY i.ledger_id''',
      [changeId],
    );
    if (items.isEmpty || items.length > 50000)
      throw StateError('This history record cannot be safely undone.');
    if (db
        .select(
          '''SELECT 1 FROM change_items i JOIN bank_transactions b ON b.ledger_id=i.ledger_id WHERE i.change_id=? LIMIT 1''',
          [changeId],
        )
        .isNotEmpty) {
      throw StateError(
        'Bank-owned transactions cannot be changed through undo.',
      );
    }
    if (db
        .select(
          '''SELECT 1 FROM change_items i JOIN transfer_matches m ON(m.first_entry_id=i.ledger_id OR m.second_entry_id=i.ledger_id)
      WHERE i.change_id=? AND m.active=1 LIMIT 1''',
          [changeId],
        )
        .isNotEmpty)
      throw StateError(
        'Unmatch the dependent transfer before undoing this change.',
      );
    final before = <String, Map<String, Object?>?>{};
    final affected = <String, Set<String>>{};
    final accounts = <String>{};
    for (final item in items) {
      final id = item['ledger_id'] as String;
      if (item['after_revision'] != item['revision'] ||
          (item['after_exists'] == 1) != (item['current_id'] != null)) {
        throw StateError(
          'These transactions changed after this action. Undo was cancelled without changing anything.',
        );
      }
      if (item['before_json'] is String &&
          (item['before_json'] as String).length > 100000)
        throw StateError('History metadata is too large to restore safely.');
      final snapshot = item['before_json'] == null
          ? null
          : Map<String, Object?>.from(
              jsonDecode(item['before_json'] as String) as Map,
            );
      before[id] = snapshot;
      if (snapshot?['bank'] != null)
        throw StateError(
          'Bank-owned transaction facts cannot be restored through undo.',
        );
      if (item['current_account'] case final String currentAccount) {
        accounts.add(currentAccount);
        affected
            .putIfAbsent(currentAccount, () => {})
            .add(item['current_date'] as String);
      }
      for (final data in [snapshot]) {
        if (data == null) continue;
        final ledger = Map<String, Object?>.from(data['ledger'] as Map);
        final account = ledger['account_id'] as String;
        accounts.add(account);
        affected
            .putIfAbsent(account, () => {})
            .add(ledger['occurred_on'] as String);
        final category = data['category'] as Map?;
        if (category?['rule_id'] != null &&
            db.select('SELECT 1 FROM category_rules WHERE id=?', [
              category!['rule_id'],
            ]).isEmpty) {
          throw StateError(
            'A category rule needed by this old state was deleted. Undo cannot safely restore it.',
          );
        }
      }
    }
    for (final account in accounts) {
      _requireAccount(account);
      _requireManualAccount(account);
    }
    // A currently verified statement is a real dependency, even for a deletion
    // whose ledger row is currently absent. Do not silently undo its basis.
    // Do not trust wall-clock ordering: a machine clock can move backwards.
    final statements = db.select('SELECT * FROM statement_reconciliations');
    for (final statement in statements) {
      final dates = affected[statement['account_id']];
      if (dates == null ||
          !dates.any(
            (d) =>
                d.compareTo(statement['start_on'] as String) >= 0 &&
                d.compareTo(statement['as_of'] as String) <= 0,
          ))
        continue;
      if (_savedStatementState(statement).$2 == statement['fingerprint'])
        throw StateError(
          'A verified statement depends on this change. Undo cannot invalidate that verification silently.',
        );
    }
    // Delete imported batches in one statement; FK SET NULL retains their
    // original replay receipts. No per-row snapshots/queries are needed.
    db.execute(
      '''DELETE FROM ledger WHERE id IN(SELECT ledger_id FROM change_items WHERE change_id=? AND before_json IS NULL)''',
      [changeId],
    );
    for (final item in items) {
      final id = item['ledger_id'] as String;
      final snapshot = before[id];
      if (snapshot != null) {
        _restoreEntrySnapshot(id, snapshot);
        // Trusted undo restores the exact prior snapshot. Retarget only earlier
        // undo records that referred to that prior revision, permitting a normal
        // undo chain without accepting unrelated edit-and-change-back sequences.
        if (snapshot['revision'] case final int priorRevision) {
          db.execute(
            '''UPDATE change_items SET after_revision=? WHERE ledger_id=? AND after_revision=? AND change_id!=?
            AND change_id IN(SELECT id FROM change_history WHERE undoable=1 AND undone_at IS NULL)''',
            [_revision(id), id, priorRevision, changeId],
          );
        }
      }
    }
    db.execute('UPDATE change_history SET undone_at=? WHERE id=?', [
      _utcTime(DateTime.now()),
      changeId,
    ]);
    _auditEvent('undo', 'Undid: ${events.single['label']}', items.length);
    return items.length;
  });

  void _restoreEntrySnapshot(String id, Map<String, Object?> snapshot) {
    final row = Map<String, Object?>.from(snapshot['ledger'] as Map);
    if (row['id'] != id) throw StateError('History identity is invalid.');
    final exists = db.select('SELECT 1 FROM ledger WHERE id=?', [
      id,
    ]).isNotEmpty;
    const fields = [
      'account_id',
      'occurred_on',
      'payee',
      'category',
      'kind',
      'amount_minor',
      'note',
      'is_pending',
      'transfer_group',
    ];
    if (exists) {
      db.execute(
        'UPDATE ledger SET ${fields.map((f) => '$f=?').join(',')} WHERE id=?',
        [...fields.map((f) => row[f]), id],
      );
    } else {
      db.execute(_insertLedgerSql, [id, ...fields.map((f) => row[f])]);
    }
    db.execute('DELETE FROM ledger_category_state WHERE ledger_id=?', [id]);
    db.execute('DELETE FROM transaction_split_sets WHERE ledger_id=?', [id]);
    db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    void insertMap(String table, Map value) {
      const allowed = {
        'ledger_category_state': [
          'ledger_id',
          'origin',
          'rule_id',
          'rule_revision',
          'category_revision',
        ],
        'transaction_split_sets': ['ledger_id', 'parent_amount', 'parent_kind'],
        'transaction_splits': [
          'ledger_id',
          'position',
          'category',
          'amount_minor',
        ],
        'integrity_flags': ['ledger_id', 'code', 'reason'],
      };
      final columns = allowed[table]!;
      if (value.length != columns.length ||
          !columns.every(value.containsKey) ||
          value['ledger_id'] != id)
        throw StateError('History metadata is invalid. Undo was cancelled.');
      db.execute(
        'INSERT INTO $table(${columns.join(',')}) VALUES(${List.filled(columns.length, '?').join(',')})',
        columns.map((c) => value[c]).toList(),
      );
    }

    if (snapshot['category'] case final Map category)
      insertMap('ledger_category_state', category);
    if (snapshot['splitSet'] case final Map splitSet)
      insertMap('transaction_split_sets', splitSet);
    for (final split in snapshot['splits'] as List) {
      insertMap('transaction_splits', split as Map);
    }
    for (final flag in snapshot['flags'] as List) {
      insertMap('integrity_flags', flag as Map);
    }
    if (snapshot['csv'] case final Map receipt) {
      final rows = db.select(
        'SELECT ledger_id FROM csv_import_rows WHERE account_id=? AND content_hash=? AND record_number=?',
        [
          receipt['account_id'],
          receipt['content_hash'],
          receipt['record_number'],
        ],
      );
      if (rows.length != 1 ||
          (rows.single['ledger_id'] != null && rows.single['ledger_id'] != id))
        throw StateError(
          'The original CSV import receipt changed. Undo was cancelled.',
        );
      db.execute(
        'UPDATE csv_import_rows SET ledger_id=? WHERE account_id=? AND content_hash=? AND record_number=?',
        [
          id,
          receipt['account_id'],
          receipt['content_hash'],
          receipt['record_number'],
        ],
      );
    }
    if (snapshot['ofx'] case final Map receipt) {
      final rows = db.select(
        'SELECT ledger_id,financial_fingerprint FROM ofx_import_rows WHERE source_account=? AND fit_id=?',
        [receipt['source_account'], receipt['fit_id']],
      );
      if (rows.length != 1 ||
          rows.single['financial_fingerprint'] !=
              receipt['financial_fingerprint'] ||
          (rows.single['ledger_id'] != null && rows.single['ledger_id'] != id))
        throw StateError(
          'The original OFX receipt changed. Undo was cancelled.',
        );
      db.execute(
        'UPDATE ofx_import_rows SET ledger_id=? WHERE source_account=? AND fit_id=?',
        [id, receipt['source_account'], receipt['fit_id']],
      );
    }
  }
}
