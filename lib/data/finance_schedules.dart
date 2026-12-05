part of 'finance_repository.dart';

extension _ScheduleOperations on _Database {
  ScheduledItem _scheduleFromRow(Row row, List<DateTime> skipped) =>
      ScheduledItem(
        id: row['id'] as String,
        name: row['name'] as String,
        accountId: row['account_id'] as String,
        kind: FlowKind.values.byName(row['kind'] as String),
        amountMinor: row['amount_minor'] as int,
        frequency: ScheduleFrequency.values.byName(row['frequency'] as String),
        firstDueOn: DateTime.parse(row['first_due_on'] as String),
        endsOn: row['ends_on'] == null
            ? null
            : DateTime.parse(row['ends_on'] as String),
        enabled: row['enabled'] == 1,
        note: row['note'] as String,
        skippedOn: List.unmodifiable(skipped),
      );

  List<ScheduledItem> _scheduledItems() {
    db.execute('BEGIN');
    try {
      final items = _readScheduledItems();
      db.execute('COMMIT');
      return items;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  List<ScheduledItem> _readScheduledItems() {
    final skipped = <String, List<DateTime>>{};
    for (final row in db.select(
      'SELECT scheduled_id, occurred_on FROM skipped_occurrences ORDER BY occurred_on',
    )) {
      (skipped[row['scheduled_id'] as String] ??= []).add(
        DateTime.parse(row['occurred_on'] as String),
      );
    }
    return db
        .select(
          'SELECT * FROM scheduled_items ORDER BY name COLLATE NOCASE, id',
        )
        .map((row) => _scheduleFromRow(row, skipped[row['id']] ?? []))
        .toList(growable: false);
  }

  ScheduledItem _requireScheduled(String id) {
    final rows = db.select('SELECT * FROM scheduled_items WHERE id = ?', [id]);
    if (rows.isEmpty)
      throw StateError('This planned item no longer exists. Refresh the list.');
    final skipped = db
        .select(
          'SELECT occurred_on FROM skipped_occurrences WHERE scheduled_id = ? ORDER BY occurred_on',
          [id],
        )
        .map((row) => DateTime.parse(row['occurred_on'] as String))
        .toList();
    return _scheduleFromRow(rows.single, skipped);
  }

  String _saveScheduled(ScheduledItem item) => _atomic(() {
    validateScheduledItem(item);
    _requireAccount(item.accountId);
    final kind = db.select('SELECT kind FROM accounts WHERE id = ?', [
      item.accountId,
    ]).single['kind'];
    final id = item.id.isEmpty ? _id() : _text(item.id, 'Planned item ID', 100);
    final old = item.id.isEmpty ? null : _requireScheduled(id);
    if (!['checking', 'savings', 'cash'].contains(kind) &&
        (old == null || item.enabled || old.accountId != item.accountId))
      throw ArgumentError(
        'Plan income and bills against a checking, savings, or cash account.',
      );
    final skipped = {
      ...?old?.skippedOn,
      ...item.skippedOn,
    }.where((date) => isScheduledOccurrence(item, date)).map(_date).toSet();
    if (old == null) {
      db.execute(
        'INSERT INTO scheduled_items(id,name,account_id,kind,amount_minor,frequency,first_due_on,ends_on,enabled,note) VALUES(?,?,?,?,?,?,?,?,?,?)',
        [
          id,
          _text(item.name, 'Name', 120),
          item.accountId,
          item.kind.name,
          item.amountMinor,
          item.frequency.name,
          _date(item.firstDueOn),
          item.endsOn == null ? null : _date(item.endsOn!),
          item.enabled ? 1 : 0,
          _text(item.note, 'Note', 2000, allowEmpty: true),
        ],
      );
    } else {
      db.execute(
        'UPDATE scheduled_items SET name=?,account_id=?,kind=?,amount_minor=?,frequency=?,first_due_on=?,ends_on=?,enabled=?,note=? WHERE id=?',
        [
          _text(item.name, 'Name', 120),
          item.accountId,
          item.kind.name,
          item.amountMinor,
          item.frequency.name,
          _date(item.firstDueOn),
          item.endsOn == null ? null : _date(item.endsOn!),
          item.enabled ? 1 : 0,
          _text(item.note, 'Note', 2000, allowEmpty: true),
          id,
        ],
      );
      db.execute('DELETE FROM skipped_occurrences WHERE scheduled_id = ?', [
        id,
      ]);
    }
    for (final date in skipped) {
      db.execute(
        'INSERT INTO skipped_occurrences(scheduled_id,occurred_on) VALUES(?,?)',
        [id, date],
      );
    }
    return id;
  });

  Null _deleteScheduled(String id) {
    _atomic(() {
      _requireScheduled(id);
      db.execute('DELETE FROM scheduled_items WHERE id = ?', [id]);
    });
    return null;
  }

  Null _skipScheduled(String id, DateTime date, bool restore) {
    _atomic(() {
      final item = _requireScheduled(id);
      if (!isScheduledOccurrence(item, date))
        throw ArgumentError(
          'That date is not an occurrence of this planned item.',
        );
      if (restore) {
        db.execute(
          'DELETE FROM skipped_occurrences WHERE scheduled_id = ? AND occurred_on = ?',
          [id, _date(date)],
        );
      } else {
        db.execute(
          'INSERT OR IGNORE INTO skipped_occurrences(scheduled_id,occurred_on) VALUES(?,?)',
          [id, _date(date)],
        );
      }
    });
    return null;
  }
}
