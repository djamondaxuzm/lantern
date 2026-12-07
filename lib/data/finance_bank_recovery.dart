part of 'finance_repository.dart';

const _bankExclusionsSql = '''CREATE TABLE bank_connection_exclusions(
  connection_id TEXT PRIMARY KEY NOT NULL REFERENCES bank_connections(id) ON DELETE RESTRICT,
  keep_connection_id TEXT NOT NULL REFERENCES bank_connections(id) ON DELETE RESTRICT,
  excluded_at TEXT NOT NULL,
  CHECK(connection_id<>keep_connection_id))''';

String get _deduplicatedLedgerView =>
    "${_integrityViews['ledger_read']} AND NOT EXISTS(SELECT 1 FROM bank_accounts ba JOIN bank_connection_exclusions x ON x.connection_id=ba.connection_id WHERE ba.account_id=l.account_id)";

void _validateBankRecoverySchema(Database database) {
  final table = database.select(
    "SELECT sql FROM sqlite_master WHERE type='table' AND name='bank_connection_exclusions'",
  );
  if (table.length != 1 ||
      _normalizedIntegritySql(table.single['sql'] as String? ?? '') !=
          _normalizedIntegritySql(_bankExclusionsSql)) {
    throw StateError(
      'Duplicate-bank recovery metadata is missing or altered. The database was not changed.',
    );
  }
}

extension FinanceBankRecovery on FinanceRepository {
  Future<List<BankStoredConnection>> getStoredBankConnections() =>
      _request('bankStoredConnections');
  Future<void> excludeDuplicateBankConnection({
    required String duplicateId,
    required String keepId,
  }) => _request('bankExcludeDuplicate', {
    'duplicate': duplicateId,
    'keep': keepId,
  });

  /// Fetch the replacement before calling this; all local changes commit together.
  Future<BankImportResult> replaceBankConnection({
    required String previousId,
    required BankSyncBatch batch,
    required Set<String> accountKeys,
    Map<String, AccountKind> accountKinds = const {},
  }) => _request('bankReplaceConnection', {
    'previous': previousId,
    'batch': batch,
    'accountKeys': accountKeys,
    'accountKinds': accountKinds,
  });

  Future<void> restoreExcludedBankConnection(
    String id, {
    bool resumeSync = true,
  }) => _request('bankRestoreExcluded', {'id': id, 'resumeSync': resumeSync});
}

extension _BankRecoveryOperations on _Database {
  void _migrateBankRecoverySchema() {
    final version = db.userVersion;
    if (version >= 8) return;
    _atomic(() {
      if (db.userVersion >= 8) return;
      if (db.userVersion != 7)
        throw StateError('Unsupported bank-recovery migration.');
      if (db
          .select(
            "SELECT 1 FROM sqlite_master WHERE name='bank_connection_exclusions'",
          )
          .isNotEmpty) {
        throw StateError(
          'A reserved bank-recovery object already exists. No data was replaced.',
        );
      }
      db.execute(_bankExclusionsSql);
      db.execute('DROP VIEW ledger_read');
      db.execute(_deduplicatedLedgerView);
      _reviewLegacyLoanProceeds();
      db.userVersion = 8;
      _validateBankRecoverySchema(db);
    });
  }

  bool _bankExcluded(String id) => db.select(
    'SELECT 1 FROM bank_connection_exclusions WHERE connection_id=?',
    [id],
  ).isNotEmpty;

  List<BankStoredConnection> _storedBankConnections() {
    return _bankStates().map((state) {
      final saved = db.select(
        '''SELECT a.id,a.name,a.institution,b.reported_balance_minor,
        (SELECT COUNT(*) FROM bank_transactions t WHERE t.account_id=a.id) AS transaction_count
        FROM bank_accounts b JOIN accounts a ON a.id=b.account_id
        WHERE b.connection_id=? ORDER BY a.name COLLATE NOCASE,a.id''',
        [state.connectionId],
      );
      final institutions = saved
          .map((row) => (row['institution'] as String).trim())
          .where((name) => name.isNotEmpty);
      return BankStoredConnection(
        id: state.connectionId,
        institution: institutions.isEmpty
            ? 'Saved bank connection'
            : institutions.first,
        enabled: state.enabled,
        excluded: _bankExcluded(state.connectionId),
        lastSuccessAt: state.lastSuccessAt,
        accounts: saved
            .map(
              (row) => BankSavedAccount(
                id: row['id'] as String,
                name: row['name'] as String,
                balanceMinor: row['reported_balance_minor'] as int,
                transactionCount: row['transaction_count'] as int,
              ),
            )
            .toList(),
      );
    }).toList();
  }

  Null _excludeDuplicateBank(Map<String, Object?> args) => _atomic(() {
    final duplicate = _providerId(
          args['duplicate'] as String,
          'Duplicate connection',
        ),
        keep = _providerId(args['keep'] as String, 'Kept connection');
    if (duplicate == keep || _bankExcluded(keep)) {
      throw StateError('Choose a different included connection to keep.');
    }
    if (db.select(
      'SELECT 1 FROM bank_connection_exclusions WHERE keep_connection_id=? LIMIT 1',
      [duplicate],
    ).isNotEmpty) {
      throw StateError(
        'This connection is already keeping another duplicate out of totals. Restore that excluded connection before changing which connection to keep.',
      );
    }
    final keeper = _bankState(keep);
    if (!keeper.enabled ||
        keeper.lastSuccessAt == null ||
        db.select('SELECT 1 FROM bank_accounts WHERE connection_id=? LIMIT 1', [
          keep,
        ]).isEmpty) {
      throw StateError(
        'Import and verify the connection you want to keep before excluding its duplicate.',
      );
    }
    // The duplicate can be an unimported authorization. Create only a disabled
    // selection record; its remote token stays in the encrypted connector vault.
    db.execute(
      'INSERT INTO bank_connections(id,enabled) VALUES (?,0) ON CONFLICT(id) DO UPDATE SET enabled=0',
      [duplicate],
    );
    db.execute(
      '''INSERT INTO bank_connection_exclusions(connection_id,keep_connection_id,excluded_at)
      VALUES (?,?,?) ON CONFLICT(connection_id) DO UPDATE SET keep_connection_id=excluded.keep_connection_id,
      excluded_at=excluded.excluded_at''',
      [duplicate, keep, _utcTime(DateTime.now())],
    );
    return null;
  });

  BankImportResult _replaceBankConnection(
    Map<String, Object?> args,
  ) => _atomic(() {
    final previous = _providerId(
      args['previous'] as String,
      'Previous connection',
    );
    final batch = args['batch'] as BankSyncBatch;
    final replacement = _providerId(
      batch.connectionId,
      'Replacement connection',
    );
    final old = _bankState(previous), fresh = _bankState(replacement);
    if (previous == replacement ||
        !old.enabled ||
        old.excluded ||
        fresh.excluded ||
        fresh.lastSuccessAt != null ||
        db.select('SELECT 1 FROM bank_accounts WHERE connection_id=? LIMIT 1', [
          previous,
        ]).isEmpty ||
        db.select('SELECT 1 FROM bank_accounts WHERE connection_id=? LIMIT 1', [
          replacement,
        ]).isNotEmpty) {
      throw StateError(
        'Review an included saved connection and a new unimported replacement.',
      );
    }
    if (batch.expectedCursor != null ||
        (batch.balanceOnly &&
            batch.accounts.any((account) => account.supportsTransactions)) ||
        (!batch.balanceOnly && batch.nextCursor == null)) {
      throw StateError(
        'The replacement needs its first complete transaction refresh. The previous connection remains included.',
      );
    }
    _saveBankSelection({
      'connectionId': replacement,
      'accountKeys': args['accountKeys'],
      'accountKinds': args['accountKinds'],
    });
    final result = _importBank(batch);
    _excludeDuplicateBank({'duplicate': previous, 'keep': replacement});
    return result;
  });

  Null _restoreExcludedBank(String id, {bool resumeSync = true}) => _atomic(() {
    _providerId(id, 'Bank connection');
    if (!_bankExcluded(id)) return null;
    db.execute('DELETE FROM bank_connection_exclusions WHERE connection_id=?', [
      id,
    ]);
    final state = _bankState(id);
    db.execute('UPDATE bank_connections SET enabled=? WHERE id=?', [
      resumeSync && state.selectedAccountKeys.isNotEmpty ? 1 : 0,
      id,
    ]);
    return null;
  });
}
