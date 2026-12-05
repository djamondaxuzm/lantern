part of 'finance_repository.dart';

class _ReconciliationPrepared {
  const _ReconciliationPrepared(this.preview, this.fingerprint, this.createdAt);
  final ReconciliationPreview preview;
  final String fingerprint;
  final DateTime createdAt;
}

extension _Reconciliation on _Database {
  (ReconciliationPreview, String) _statementState({
    required String accountId,
    required DateTime startOn,
    required DateTime asOf,
    required int opening,
    required int closing,
    String? id,
  }) {
    _requireAccount(accountId);
    _validateDate(startOn);
    _validateDate(asOf);
    if (calendarDate(startOn).isAfter(calendarDate(asOf)))
      throw ArgumentError('The statement must end on or after its start.');
    _amount(opening, allowZero: true);
    _amount(closing, allowZero: true);
    final rows = db.select(
      '''SELECT l.id,l.account_id,l.occurred_on,l.amount_minor,l.is_pending,l.needs_review,r.revision
      FROM ledger_read l JOIN ledger_revisions r ON r.ledger_id=l.id
      WHERE l.account_id=? AND l.occurred_on>=? AND l.occurred_on<=? ORDER BY l.id LIMIT 50001''',
      [accountId, _date(startOn), _date(asOf)],
    );
    if (rows.length > 50000)
      throw StateError(
        'Reconcile at most 50,000 transactions per statement period.',
      );
    var posted = 0, pending = 0, review = 0, activity = 0;
    for (final row in rows) {
      if (row['is_pending'] == 1) {
        pending++;
      } else {
        posted++;
        activity += row['amount_minor'] as int;
      }
      if (row['needs_review'] == 1) review++;
    }
    final linked = db.select('SELECT 1 FROM bank_accounts WHERE account_id=?', [
      accountId,
    ]).isNotEmpty;
    return (
      ReconciliationPreview(
        id: id ?? _id(),
        accountId: accountId,
        startOn: calendarDate(startOn),
        asOf: calendarDate(asOf),
        openingBalanceMinor: opening,
        statementBalanceMinor: closing,
        postedActivityMinor: activity,
        postedCount: posted,
        pendingCount: pending,
        reviewCount: review,
        isLinked: linked,
      ),
      _hash([
        accountId,
        _date(startOn),
        _date(asOf),
        opening,
        closing,
        for (final row in rows) row.values.toList(),
      ]),
    );
  }

  ReconciliationPreview _previewReconciliation(Map<String, Object?> args) {
    db.execute('BEGIN');
    try {
      final (preview, fingerprint) = _statementState(
        accountId: args['accountId'] as String,
        startOn: args['startOn'] as DateTime,
        asOf: args['asOf'] as DateTime,
        opening: args['opening'] as int,
        closing: args['closing'] as int,
      );
      while (_reconciliationPreviews.length >= 4) {
        _reconciliationPreviews.remove(_reconciliationPreviews.keys.first);
      }
      _reconciliationPreviews[preview.id] = _ReconciliationPrepared(
        preview,
        fingerprint,
        DateTime.now(),
      );
      db.execute('COMMIT');
      return preview;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  String _saveReconciliation(Map<String, Object?> args) => _atomic(() {
    final prepared = _reconciliationPreviews[args['previewId'] as String];
    if (prepared == null ||
        DateTime.now().difference(prepared.createdAt) >
            const Duration(minutes: 30))
      throw StateError('This statement preview expired. Preview again.');
    final p = prepared.preview;
    final (current, fingerprint) = _statementState(
      accountId: p.accountId,
      startOn: p.startOn,
      asOf: p.asOf,
      opening: p.openingBalanceMinor,
      closing: p.statementBalanceMinor,
    );
    if (fingerprint != prepared.fingerprint)
      throw StateError(
        'Transactions changed since preview. Recheck the statement before verifying.',
      );
    if (!current.balancesMatch)
      throw StateError(
        'The statement difference must be exactly zero before verification.',
      );
    final id = _id();
    db.execute(
      '''INSERT INTO statement_reconciliations(id,account_id,start_on,as_of,opening_minor,closing_minor,fingerprint,verified_at,note)
      VALUES(?,?,?,?,?,?,?,?,?)''',
      [
        id,
        p.accountId,
        _date(p.startOn),
        _date(p.asOf),
        p.openingBalanceMinor,
        p.statementBalanceMinor,
        fingerprint,
        _utcTime(DateTime.now()),
        _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
      ],
    );
    _reconciliationPreviews.remove(p.id);
    _auditEvent('reconciliation', 'Verified statement balance', 0);
    return id;
  });

  List<SavedReconciliation> _reconciliations(Map<String, Object?> args) {
    final limit = args['limit'] as int, offset = args['offset'] as int;
    _pageBounds(limit, offset);
    final account = args['accountId'] as String?;
    if (account != null) _requireAccount(account);
    db.execute('BEGIN');
    try {
      final rows = db.select(
        'SELECT * FROM statement_reconciliations ${account == null ? '' : 'WHERE account_id=?'} ORDER BY verified_at DESC,id DESC LIMIT ? OFFSET ?',
        [if (account != null) account, limit, offset],
      );
      final result = <SavedReconciliation>[];
      for (final row in rows) {
        final (statement, fingerprint) = _savedStatementState(row);
        result.add(
          SavedReconciliation(
            id: row['id'] as String,
            statement: statement,
            verifiedAt: DateTime.parse(row['verified_at'] as String),
            isCurrent: fingerprint == row['fingerprint'],
            note: row['note'] as String,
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

  (ReconciliationPreview, String) _savedStatementState(Row row) =>
      _statementState(
        accountId: row['account_id'] as String,
        startOn: DateTime.parse(row['start_on'] as String),
        asOf: DateTime.parse(row['as_of'] as String),
        opening: row['opening_minor'] as int,
        closing: row['closing_minor'] as int,
        id: row['id'] as String,
      );
}
