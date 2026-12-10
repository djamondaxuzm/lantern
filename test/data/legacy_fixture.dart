import 'package:sqlite3/sqlite3.dart';

/// Tests only: remove new-release objects from an owned synthetic fixture so
/// lower-version migrations start from an actual old schema, not a false stamp.
void makeVersion5Fixture(Database db) {
  makeVersion6Fixture(db);
  for (final row in db.select(
    "SELECT name FROM sqlite_master WHERE type='trigger' AND name LIKE 'integrity_%'",
  )) {
    final name = row['name'] as String;
    if (!RegExp(r'^integrity_[a-z_]+$').hasMatch(name))
      throw StateError('Unexpected synthetic trigger name.');
    db.execute('DROP TRIGGER $name');
  }
  db.execute(
    '''DROP VIEW ledger_allocations; DROP VIEW ledger_read;
    CREATE VIEW ledger_read AS SELECT l.*,CASE WHEN b.ledger_id IS NULL THEN 0 ELSE 1 END AS is_imported,
      COALESCE(b.needs_review,0) AS needs_review FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id=l.id WHERE COALESCE(b.active,1)=1;''',
  );
  for (final table in [
    'change_items',
    'change_history',
    'integrity_flags',
    'transfer_matches',
    'transaction_splits',
    'transaction_split_sets',
    'statement_reconciliations',
    'ledger_revisions',
    'insight_snapshot_accounts',
    'insight_snapshots',
    'ofx_import_rows',
    'csv_mapping_profiles',
  ]) {
    db.execute('DROP TABLE $table');
  }
  db.execute('DROP INDEX ledger_match_candidate');
  db.execute('PRAGMA user_version=5');
}

/// Restore the exact pre-goals, pre-duplicate-exclusion schema in owned fixtures.
void makeVersion6Fixture(Database db) {
  makeVersion8Fixture(db);
  db.execute('DROP TABLE IF EXISTS bank_connection_exclusions');
  db.execute('DROP TABLE IF EXISTS spending_goals');
  db.execute('DROP VIEW ledger_read');
  db.execute(
    '''CREATE VIEW ledger_read AS SELECT l.*,CASE WHEN b.ledger_id IS NULL THEN 0 ELSE 1 END AS is_imported,
    CASE WHEN COALESCE(b.needs_review,0)=1 OR EXISTS(SELECT 1 FROM integrity_flags f WHERE f.ledger_id=l.id) THEN 1 ELSE 0 END AS needs_review
    FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id=l.id WHERE COALESCE(b.active,1)=1''',
  );
  db.userVersion = 6;
}

/// Remove only the additive tax profile table from owned synthetic fixtures.
void makeVersion8Fixture(Database db) {
  db.execute('DROP TABLE IF EXISTS tax_profiles');
  db.userVersion = 8;
}
