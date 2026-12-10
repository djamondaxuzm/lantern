import 'package:sqlite3/sqlite3.dart';

/// Reporting projection of ledger_allocations, with split validation limited to the
/// caller's date/account scope. Predicates and parameters are supplied by the
/// repository, never by user-written SQL. Existing database views are unchanged.
/// Regression tests compare this projection with the canonical view, including
/// invalid and stale split sets. Keep their validation/fallback rules in sync.
/// Split-category predicates must stay downstream: the parent category does not
/// determine which allocated categories a transaction contributes to.
String scopedAllocationCte(String where) {
  if (where == '1 = 1') {
    // All-time/all-account reads gain nothing from copying the whole ledger.
    return '''WITH scoped_allocations AS (
      SELECT ledger_id,split_position,account_id,occurred_on,category,kind,
        amount_minor,is_pending,needs_review FROM ledger_allocations WHERE $where)''';
  }
  return '''
WITH allocation_scope AS MATERIALIZED (
  SELECT id,account_id,occurred_on,category,kind,amount_minor,is_pending,needs_review
  FROM ledger_read WHERE $where
),
valid_scoped_splits AS (
  SELECT s.ledger_id,s.parent_amount,s.parent_kind
  FROM allocation_scope l
  CROSS JOIN transaction_split_sets s ON s.ledger_id=l.id
  CROSS JOIN transaction_splits p ON p.ledger_id=s.ledger_id
  GROUP BY s.ledger_id
  HAVING COUNT(*) BETWEEN 2 AND 50 AND SUM(p.amount_minor)=s.parent_amount
    AND((s.parent_amount>0 AND MIN(p.amount_minor)>0)
      OR(s.parent_amount<0 AND MAX(p.amount_minor)<0))
),
scoped_allocations AS (
  SELECT l.id AS ledger_id,p.position AS split_position,l.account_id,l.occurred_on,
    p.category,l.kind,p.amount_minor,l.is_pending,l.needs_review
  FROM allocation_scope l
  JOIN valid_scoped_splits v ON v.ledger_id=l.id
    AND v.parent_amount=l.amount_minor AND v.parent_kind=l.kind
  JOIN transaction_splits p ON p.ledger_id=l.id
  UNION ALL
  SELECT l.id,NULL,l.account_id,l.occurred_on,l.category,l.kind,l.amount_minor,
    l.is_pending,l.needs_review
  FROM allocation_scope l
  WHERE NOT EXISTS(
    SELECT 1 FROM valid_scoped_splits v WHERE v.ledger_id=l.id
      AND v.parent_amount=l.amount_minor AND v.parent_kind=l.kind
  )
)
''';
}

/// Avoid materializing a broad range or a split-free database. These indexed
/// counts select a read strategy only; all money still comes from the same
/// validated allocation query, with no cached counts or result reuse. Counting
/// raw parents is conservative: hidden rows can only favor the canonical path.
/// The canonical branch uses the original view directly to preserve its plan.
({String cte, String source, String filter}) allocationRead(
  Database database,
  String where,
  List<Object?> params,
) {
  final canonical = (cte: '', source: 'ledger_allocations', filter: where);
  if (where == '1 = 1') return canonical;
  final counts = database.select('''
    SELECT (SELECT COUNT(*) FROM transaction_split_sets) AS split_sets,
      (SELECT COUNT(*) FROM ledger WHERE $where) AS scoped_parents
  ''', params).single;
  if ((counts['scoped_parents'] as int) >= (counts['split_sets'] as int)) {
    return canonical;
  }
  return (
    cte: scopedAllocationCte(where),
    source: 'scoped_allocations',
    filter: '1 = 1',
  );
}
