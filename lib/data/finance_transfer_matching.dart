part of 'finance_repository.dart';

class _MatchPrepared {
  const _MatchPrepared(
    this.preview,
    this.firstRevision,
    this.secondRevision,
    this.createdAt,
  );
  final TransferMatchPreview preview;
  final int firstRevision, secondRevision;
  final DateTime createdAt;
}

extension _TransferMatching on _Database {
  void _requireUnmatched(String id) {
    if (db.select(
      'SELECT 1 FROM transfer_matches WHERE active=1 AND(first_entry_id=? OR second_entry_id=?) LIMIT 1',
      [id, id],
    ).isNotEmpty) {
      throw StateError(
        'Unmatch this reviewed transfer before editing or deleting either transaction.',
      );
    }
  }

  LedgerEntry _matchable(String id) {
    final entry = _integrityEntry(id);
    _requireUnmatched(id);
    if (entry.isPending || entry.amountMinor == 0)
      throw StateError('Choose a posted, nonzero transaction to match.');
    if (db.select('SELECT 1 FROM transaction_split_sets WHERE ledger_id=?', [
      id,
    ]).isNotEmpty)
      throw StateError(
        'Clear the category split before matching this transfer.',
      );
    if (entry.transferGroupId != null &&
        (db.select('SELECT COUNT(*) AS n FROM ledger WHERE transfer_group=?', [
                  entry.transferGroupId,
                ]).single['n']
                as int) >
            1) {
      throw StateError(
        'This transaction already belongs to a paired transfer.',
      );
    }
    return entry;
  }

  int _daysApart(DateTime a, DateTime b) => DateTime.utc(
    a.year,
    a.month,
    a.day,
  ).difference(DateTime.utc(b.year, b.month, b.day)).inDays.abs();

  List<TransferCandidate> _transferCandidates(Map<String, Object?> args) {
    final limit = args['limit'] as int;
    _pageBounds(limit, 0);
    db.execute('BEGIN');
    try {
      final source = _matchable(args['id'] as String);
      final lower = DateTime(
        source.occurredOn.year,
        source.occurredOn.month,
        source.occurredOn.day - 7,
      );
      final upper = DateTime(
        source.occurredOn.year,
        source.occurredOn.month,
        source.occurredOn.day + 7,
      );
      final rows = db.select(
        '''SELECT l.id FROM ledger_read l WHERE l.account_id!=? AND l.amount_minor=? AND l.is_pending=0
        AND l.occurred_on BETWEEN ? AND ?
        AND NOT EXISTS(SELECT 1 FROM transaction_split_sets s WHERE s.ledger_id=l.id)
        AND NOT EXISTS(SELECT 1 FROM transfer_matches m WHERE m.active=1 AND(m.first_entry_id=l.id OR m.second_entry_id=l.id))
        AND(l.transfer_group IS NULL OR(SELECT COUNT(*) FROM ledger p WHERE p.transfer_group=l.transfer_group)=1)
        ORDER BY ABS(julianday(l.occurred_on)-julianday(?)),l.id LIMIT ?''',
        [
          source.accountId,
          -source.amountMinor,
          _date(lower),
          _date(upper),
          _date(source.occurredOn),
          limit,
        ],
      );
      final result = <TransferCandidate>[];
      for (final row in rows) {
        final entry = _integrityEntry(row['id'] as String);
        result.add(
          TransferCandidate(
            entry: entry,
            daysApart: _daysApart(source.occurredOn, entry.occurredOn),
          ),
        );
      }
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _validatePair(LedgerEntry first, LedgerEntry second) {
    if (first.id == second.id ||
        first.accountId == second.accountId ||
        first.amountMinor + second.amountMinor != 0 ||
        _daysApart(first.occurredOn, second.occurredOn) > 7) {
      throw ArgumentError(
        'Match equal and opposite posted amounts in different accounts, within seven calendar days.',
      );
    }
  }

  TransferMatchPreview _previewTransferMatch(Map<String, Object?> args) {
    db.execute('BEGIN');
    try {
      final first = _matchable(args['first'] as String),
          second = _matchable(args['second'] as String);
      _validatePair(first, second);
      final preview = TransferMatchPreview(
        id: _id(),
        first: first,
        second: second,
      );
      while (_matchPreviews.length >= 8) {
        _matchPreviews.remove(_matchPreviews.keys.first);
      }
      _matchPreviews[preview.id] = _MatchPrepared(
        preview,
        _revision(first.id),
        _revision(second.id),
        DateTime.now(),
      );
      db.execute('COMMIT');
      return preview;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  String _matchFacts(Map<String, Object?>? snapshot) {
    if (snapshot == null) return _hash(null);
    final l = snapshot['ledger'] as Map;
    final b = snapshot['bank'] as Map?;
    return _hash([
      for (final key in [
        'id',
        'account_id',
        'occurred_on',
        'payee',
        'amount_minor',
        'is_pending',
      ])
        l[key],
      b?['active'] ?? 1,
    ]);
  }

  String _confirmTransferMatch(String previewId) => _atomic(() {
    final prepared = _matchPreviews[previewId];
    if (prepared == null ||
        DateTime.now().difference(prepared.createdAt) >
            const Duration(minutes: 30))
      throw StateError('This matching preview expired. Preview again.');
    final first = _matchable(prepared.preview.first.id),
        second = _matchable(prepared.preview.second.id);
    _validatePair(first, second);
    if (_revision(first.id) != prepared.firstRevision ||
        _revision(second.id) != prepared.secondRevision)
      throw StateError(
        'A transaction changed after preview. Review the match again.',
      );
    final beforeFirst = _entrySnapshot(first.id)!,
        beforeSecond = _entrySnapshot(second.id)!;
    final matchId = _id();
    for (final entry in [first, second]) {
      _historyTouch(entry.id);
      db.execute(
        "UPDATE ledger SET kind='transfer',category='Transfer',transfer_group=? WHERE id=?",
        ['match:$matchId', entry.id],
      );
      db.execute(
        'UPDATE bank_transactions SET user_classified=1,needs_review=0 WHERE ledger_id=?',
        [entry.id],
      );
      db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [entry.id]);
      _recordCategory(entry.id, CategoryOrigin.manual);
    }
    db.execute(
      '''INSERT INTO transfer_matches(id,first_entry_id,second_entry_id,first_before,second_before,first_facts,second_facts,
      first_revision,second_revision,matched_at,active) VALUES(?,?,?,?,?,?,?,?,?,?,1)''',
      [
        matchId,
        first.id,
        second.id,
        jsonEncode(beforeFirst),
        jsonEncode(beforeSecond),
        _matchFacts(beforeFirst),
        _matchFacts(beforeSecond),
        _revision(first.id),
        _revision(second.id),
        _utcTime(DateTime.now()),
      ],
    );
    _matchPreviews.remove(previewId);
    return matchId;
  });

  void _restoreMatchSide(
    String id,
    Map<String, Object?> before, {
    required bool review,
  }) {
    final current = _entrySnapshot(id);
    if (current == null) return;
    _historyTouch(id);
    final old = before['ledger'] as Map;
    final category = before['category'] as Map?;
    db.execute(
      'UPDATE ledger SET kind=?,category=?,transfer_group=? WHERE id=?',
      [old['kind'], old['category'], old['transfer_group'], id],
    );
    final bank = before['bank'] as Map?;
    if (bank != null)
      db.execute(
        'UPDATE bank_transactions SET user_classified=?,needs_review=? WHERE ledger_id=?',
        [bank['user_classified'], review ? 1 : bank['needs_review'], id],
      );
    final origin = category == null
        ? CategoryOrigin.manual
        : CategoryOrigin.values.byName(category['origin'] as String);
    var ruleId = category?['rule_id'] as String?;
    if (ruleId != null &&
        db.select('SELECT 1 FROM category_rules WHERE id=?', [ruleId]).isEmpty)
      ruleId = null;
    _recordCategory(
      id,
      origin,
      ruleId: ruleId,
      ruleRevision: category?['rule_revision'] as int?,
    );
    db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    for (final flag in before['flags'] as List) {
      final value = flag as Map;
      db.execute(
        'INSERT INTO integrity_flags(ledger_id,code,reason) VALUES(?,?,?)',
        [id, value['code'], value['reason']],
      );
    }
    if (review) {
      db.execute(
        "INSERT INTO integrity_flags(ledger_id,code,reason) VALUES(?,'transfer','A matched transfer changed at the bank. Review both transaction classifications.') ON CONFLICT(ledger_id,code) DO UPDATE SET reason=excluded.reason",
        [id],
      );
    }
  }

  Null _unmatchTransfer(String id) {
    _atomic(() {
      final rows = db.select(
        'SELECT * FROM transfer_matches WHERE id=? AND active=1',
        [id],
      );
      if (rows.isEmpty) throw StateError('This transfer is no longer matched.');
      final row = rows.single;
      _restoreMatchSide(
        row['first_entry_id'] as String,
        Map<String, Object?>.from(
          jsonDecode(row['first_before'] as String) as Map,
        ),
        review: false,
      );
      _restoreMatchSide(
        row['second_entry_id'] as String,
        Map<String, Object?>.from(
          jsonDecode(row['second_before'] as String) as Map,
        ),
        review: false,
      );
      db.execute(
        "UPDATE transfer_matches SET active=0,invalid_reason='Unmatched by you' WHERE id=?",
        [id],
      );
    });
    return null;
  }

  void _invalidateChangedTransferMatches() {
    final rows = db.select(
      '''SELECT m.* FROM transfer_matches m LEFT JOIN ledger_revisions a ON a.ledger_id=m.first_entry_id
      LEFT JOIN ledger_revisions b ON b.ledger_id=m.second_entry_id WHERE m.active=1
      AND(COALESCE(a.revision,0)!=m.first_revision OR COALESCE(b.revision,0)!=m.second_revision)''',
    );
    for (final row in rows) {
      final first = row['first_entry_id'] as String,
          second = row['second_entry_id'] as String;
      if (_matchFacts(_entrySnapshot(first)) != row['first_facts'] ||
          _matchFacts(_entrySnapshot(second)) != row['second_facts']) {
        _restoreMatchSide(
          first,
          Map<String, Object?>.from(
            jsonDecode(row['first_before'] as String) as Map,
          ),
          review: true,
        );
        _restoreMatchSide(
          second,
          Map<String, Object?>.from(
            jsonDecode(row['second_before'] as String) as Map,
          ),
          review: true,
        );
        db.execute(
          "UPDATE transfer_matches SET active=0,invalid_reason='Bank facts changed; review required' WHERE id=?",
          [row['id']],
        );
      } else {
        db.execute(
          'UPDATE transfer_matches SET first_revision=?,second_revision=? WHERE id=?',
          [_revision(first), _revision(second), row['id']],
        );
      }
    }
  }

  List<MatchedTransfer> _transferMatches(Map<String, Object?> args) {
    final limit = args['limit'] as int, offset = args['offset'] as int;
    _pageBounds(limit, offset);
    db.execute('BEGIN');
    try {
      final rows = db.select(
        'SELECT * FROM transfer_matches ORDER BY matched_at DESC,id DESC LIMIT ? OFFSET ?',
        [limit, offset],
      );
      final result = <MatchedTransfer>[];
      for (final row in rows) {
        final first = row['first_entry_id'] as String,
            second = row['second_entry_id'] as String;
        LedgerEntry? visible(String id) =>
            db.select('SELECT 1 FROM ledger_read WHERE id=?', [id]).isEmpty
            ? null
            : _integrityEntry(id);
        final firstBefore = jsonDecode(row['first_before'] as String) as Map,
            secondBefore = jsonDecode(row['second_before'] as String) as Map;
        String label(Map snapshot) =>
            '${(snapshot['ledger'] as Map)['payee']} · ${snapshot['accountName'] ?? 'Account'}';
        result.add(
          MatchedTransfer(
            id: row['id'] as String,
            firstEntryId: first,
            secondEntryId: second,
            matchedAt: DateTime.parse(row['matched_at'] as String),
            isCurrent: row['active'] == 1,
            invalidReason: row['invalid_reason'] as String?,
            first: visible(first),
            second: visible(second),
            firstLabel: label(firstBefore),
            secondLabel: label(secondBefore),
            amountMinor: ((firstBefore['ledger'] as Map)['amount_minor'] as int)
                .abs(),
          ),
        );
      }
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
