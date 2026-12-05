part of 'finance_repository.dart';

extension _Splits on _Database {
  TransactionSplitDetail _transactionSplits(String id) {
    db.execute('BEGIN');
    try {
      final entry = _integrityEntry(id);
      final set = db.select(
        'SELECT * FROM transaction_split_sets WHERE ledger_id=?',
        [id],
      );
      final rows = db.select(
        'SELECT category,amount_minor FROM transaction_splits WHERE ledger_id=? ORDER BY position',
        [id],
      );
      final splits = rows
          .map(
            (r) => TransactionSplit(
              category: r['category'] as String,
              amountMinor: r['amount_minor'] as int,
            ),
          )
          .toList(growable: false);
      final current =
          set.isEmpty ||
          (set.single['parent_amount'] == entry.amountMinor &&
              set.single['parent_kind'] == entry.kind.name &&
              splits.length >= 2 &&
              splits.fold<int>(0, (sum, s) => sum + s.amountMinor) ==
                  entry.amountMinor);
      db.execute('COMMIT');
      return TransactionSplitDetail(
        entry: entry,
        splits: splits,
        isCurrent: current,
      );
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  Null _setTransactionSplits(Map<String, Object?> args) {
    _atomic(() {
      final id = args['id'] as String;
      final entry = _integrityEntry(id);
      _requireUnmatched(id);
      if (entry.amountMinor == 0 ||
          entry.kind == FlowKind.transfer ||
          entry.isPending ||
          entry.needsReview)
        throw StateError(
          'Split a posted income or expense after reviewing its classification.',
        );
      final splits = args['splits'] as List<TransactionSplit>;
      if (splits.length < 2 || splits.length > 50)
        throw ArgumentError('Use between 2 and 50 split categories.');
      var total = 0;
      final normalized = <TransactionSplit>[];
      for (final split in splits) {
        _amount(split.amountMinor);
        if (split.amountMinor.sign != entry.amountMinor.sign)
          throw ArgumentError(
            'Every split must have the same sign as its parent transaction.',
          );
        total += split.amountMinor;
        normalized.add(
          TransactionSplit(
            category: _text(split.category, 'Category', 80),
            amountMinor: split.amountMinor,
          ),
        );
      }
      if (total != entry.amountMinor)
        throw ArgumentError(
          'Split amounts must add up exactly to the transaction amount.',
        );
      _historyTouch(id);
      db.execute('DELETE FROM transaction_split_sets WHERE ledger_id=?', [id]);
      db.execute(
        'INSERT INTO transaction_split_sets(ledger_id,parent_amount,parent_kind) VALUES(?,?,?)',
        [id, entry.amountMinor, entry.kind.name],
      );
      final insert = db.prepare(
        'INSERT INTO transaction_splits(ledger_id,position,category,amount_minor) VALUES(?,?,?,?)',
      );
      try {
        for (var i = 0; i < normalized.length; i++) {
          insert.execute([
            id,
            i,
            normalized[i].category,
            normalized[i].amountMinor,
          ]);
        }
      } finally {
        insert.close();
      }
      _recordCategory(id, CategoryOrigin.manual);
    });
    return null;
  }

  Null _clearTransactionSplits(String id) {
    _atomic(() {
      _integrityEntry(id);
      _historyTouch(id);
      db.execute('DELETE FROM transaction_split_sets WHERE ledger_id=?', [id]);
    });
    return null;
  }

  void _guardSplitFinancialEdit(String id, int amount, FlowKind kind) {
    final set = db.select(
      'SELECT parent_amount,parent_kind FROM transaction_split_sets WHERE ledger_id=?',
      [id],
    );
    if (set.isEmpty) return;
    final current = db.select(
      'SELECT amount_minor,kind FROM ledger WHERE id=?',
      [id],
    ).single;
    final wasValid =
        set.single['parent_amount'] == current['amount_minor'] &&
        set.single['parent_kind'] == current['kind'];
    if (wasValid &&
        (set.single['parent_amount'] != amount ||
            set.single['parent_kind'] != kind.name)) {
      throw StateError(
        'Clear or replace this transaction’s split before changing its amount or income/expense classification.',
      );
    }
  }
}
