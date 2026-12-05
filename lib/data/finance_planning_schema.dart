part of 'finance_repository.dart';

extension _PlanningSchema on _Database {
  void _migratePlanningSchema() {
    final version =
        db.select('PRAGMA user_version').single['user_version'] as int;
    if (version >= 4) return;
    if (version != 3) throw StateError('Unsupported planning migration.');
    _atomic(() {
      final current =
          db.select('PRAGMA user_version').single['user_version'] as int;
      if (current >= 4) return;
      if (current != 3) throw StateError('The database version changed.');
      // Receipts deliberately outlive a deleted imported row: importing the
      // same file again must not silently resurrect a user's deletion.
      db.execute('''
        CREATE TABLE csv_import_rows (
          account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
          content_hash TEXT NOT NULL CHECK(length(content_hash) = 64),
          record_number INTEGER NOT NULL CHECK(record_number >= 2),
          ledger_id TEXT UNIQUE REFERENCES ledger(id) ON DELETE SET NULL,
          imported_at TEXT NOT NULL,
          PRIMARY KEY(account_id, content_hash, record_number)
        );
        CREATE TABLE scheduled_items (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 120),
          account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
          kind TEXT NOT NULL CHECK(kind IN ('income','expense')),
          amount_minor INTEGER NOT NULL CHECK(amount_minor BETWEEN 1 AND $maxMoneyMinor),
          frequency TEXT NOT NULL CHECK(frequency IN ('weekly','fortnightly','monthly','yearly')),
          first_due_on TEXT NOT NULL,
          ends_on TEXT,
          enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1)),
          note TEXT NOT NULL DEFAULT '' CHECK(length(note) <= 2000)
        );
        CREATE TABLE skipped_occurrences (
          scheduled_id TEXT NOT NULL REFERENCES scheduled_items(id) ON DELETE CASCADE,
          occurred_on TEXT NOT NULL,
          PRIMARY KEY(scheduled_id, occurred_on)
        );
        CREATE INDEX scheduled_account ON scheduled_items(account_id);
        PRAGMA user_version = 4;
      ''');
      if (db.select('PRAGMA foreign_key_check').isNotEmpty)
        throw StateError('Planning migration failed a reference check.');
    });
  }
}
