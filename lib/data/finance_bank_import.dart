part of 'finance_repository.dart';

DateTime? _optionalTime(Object? value) =>
    value == null ? null : DateTime.parse(value as String);
String _utcTime(DateTime value) => value.toUtc().toIso8601String();

final _loanProceedsEvidence = RegExp(
  r'\b(loan\s+(proceeds|disbursements?|advances?)|cash\s+advances?)\b',
  caseSensitive: false,
);

void _validateBankDate(DateTime date) {
  // A provider supplies an institution's calendar date, not a device-local
  // instant. Keep its date intact and allow UTC tomorrow for institutions ahead
  // of UTC. Manual entries retain the separate device-local today restriction.
  final now = DateTime.now().toUtc();
  final latest = DateTime.utc(now.year, now.month, now.day + 1);
  final calendar = DateTime.utc(date.year, date.month, date.day);
  if (date.year < 1900 || calendar.isAfter(latest)) {
    throw ArgumentError('The bank returned an out-of-range transaction date.');
  }
}

void _validateLegacyDatabase(Database database) {
  final version =
      database.select('PRAGMA user_version').first['user_version'] as int;
  final identity =
      database.select('PRAGMA application_id').first['application_id'] as int;
  final tables = database
      .select(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
      )
      .map((row) => row['name'] as String)
      .toSet();
  if (version == 0 && identity == 0 && tables.isEmpty) return;
  if (identity != 1128680535 ||
      version < 1 ||
      version > currentFinanceSchemaVersion) {
    throw StateError(
      'This file is not a supported Lantern database. It has not been changed.',
    );
  }
  if (version >= 4 &&
      !tables.containsAll({
        'csv_import_rows',
        'scheduled_items',
        'skipped_occurrences',
      })) {
    throw StateError(
      'This database is missing required planning/import tables. It was not changed.',
    );
  }
  if (version >= 5 &&
      !tables.containsAll({'category_rules', 'ledger_category_state'}))
    throw StateError(
      'This database is missing category-rule tables. It was not changed.',
    );
  if (version >= 6) _validateIntegritySchema(database);
  if (version >= 7) _validateSpendingGoalsSchema(database);
  if (version >= 8) _validateBankRecoverySchema(database);
  if (version >= 9) _validateTaxSchema(database);
  final columns = {
    'accounts': {
      'id',
      'name',
      'institution',
      'kind',
      'currency',
      'opening_minor',
    },
    'ledger': {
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
    },
    if (version >= 4)
      'csv_import_rows': {
        'account_id',
        'content_hash',
        'record_number',
        'ledger_id',
        'imported_at',
      },
    if (version >= 4)
      'scheduled_items': {
        'id',
        'name',
        'account_id',
        'kind',
        'amount_minor',
        'frequency',
        'first_due_on',
        'ends_on',
        'enabled',
        'note',
      },
    if (version >= 4) 'skipped_occurrences': {'scheduled_id', 'occurred_on'},
    if (version >= 5)
      'category_rules': {
        'id',
        'name',
        'merchant_text',
        'category',
        'match_mode',
        'account_id',
        'enabled',
        'priority',
        'revision',
      },
    if (version >= 5)
      'ledger_category_state': {
        'ledger_id',
        'origin',
        'rule_id',
        'rule_revision',
        'category_revision',
      },
  };
  for (final table in columns.entries) {
    final actual = database
        .select('PRAGMA table_info(${table.key})')
        .map((row) => row['name'])
        .toSet();
    if (!actual.containsAll(table.value)) {
      throw StateError(
        'The Lantern database schema is incomplete. It has not been changed.',
      );
    }
  }
  if (version >= 2 &&
      !tables.containsAll({
        'bank_connections',
        'bank_accounts',
        'bank_transactions',
        'bank_transaction_ids',
      })) {
    throw StateError(
      'The Lantern bank data schema is incomplete. It has not been changed.',
    );
  }
  if (database.select('PRAGMA foreign_key_check').isNotEmpty ||
      database.select('PRAGMA quick_check').first.values.first != 'ok') {
    throw StateError(
      'The database needs repair before it can be migrated. It has not been changed.',
    );
  }
}

extension _BankOperations on _Database {
  void _requireBankKind(AccountKind? kind) {
    if (kind == AccountKind.asset) {
      throw ArgumentError(
        'Manual asset valuations are not a supported bank account type.',
      );
    }
  }

  void _migrateBankSchema() {
    final version =
        db.select('PRAGMA user_version').first['user_version'] as int;
    if (version >= 2) return;
    if (version != 1) throw StateError('Unsupported database migration.');
    _atomic(() {
      final current =
          db.select('PRAGMA user_version').single['user_version'] as int;
      if (current >= 2) return; // A concurrent opener already migrated.
      if (current != 1) throw StateError('The database version changed.');
      // Bank authorizations can be zero dollars or pending transfers. The
      // manual-entry API continues enforcing its stricter existing rules.
      db.execute('''
        ALTER TABLE ledger RENAME TO ledger_v1;
        CREATE TABLE ledger (
          id TEXT PRIMARY KEY,
          account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
          occurred_on TEXT NOT NULL,
          payee TEXT NOT NULL CHECK(length(trim(payee)) BETWEEN 1 AND 200),
          category TEXT NOT NULL,
          kind TEXT NOT NULL CHECK(kind IN ('income', 'expense', 'transfer')),
          amount_minor INTEGER NOT NULL CHECK(amount_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor),
          note TEXT NOT NULL DEFAULT '',
          is_pending INTEGER NOT NULL DEFAULT 0 CHECK(is_pending IN (0, 1)),
          transfer_group TEXT,
          CHECK((kind = 'transfer' AND transfer_group IS NOT NULL) OR (kind != 'transfer' AND transfer_group IS NULL))
        );
        INSERT INTO ledger SELECT * FROM ledger_v1;
        DROP TABLE ledger_v1;
        CREATE INDEX ledger_date ON ledger(occurred_on DESC, id DESC);
        CREATE INDEX ledger_account_date ON ledger(account_id, occurred_on DESC, id DESC);
        CREATE INDEX ledger_transfer ON ledger(transfer_group) WHERE transfer_group IS NOT NULL;
        CREATE TABLE bank_connections (
          id TEXT PRIMARY KEY,
          enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0,1)),
          selected_accounts TEXT NOT NULL DEFAULT '[]',
          selected_kinds TEXT NOT NULL DEFAULT '{}',
          last_attempt_at TEXT,
          last_success_at TEXT,
          last_error TEXT,
          cursor TEXT,
          warnings TEXT NOT NULL DEFAULT '[]'
        );
        CREATE TABLE bank_accounts (
          account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE RESTRICT,
          connection_id TEXT NOT NULL REFERENCES bank_connections(id) ON DELETE RESTRICT,
          provider_connection_id TEXT NOT NULL,
          provider_account_id TEXT NOT NULL,
          account_key TEXT NOT NULL,
          reported_balance_minor INTEGER NOT NULL CHECK(reported_balance_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor),
          available_balance_minor INTEGER CHECK(available_balance_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor),
          balance_at TEXT NOT NULL,
          last_synced_at TEXT NOT NULL,
          kind_confirmed INTEGER NOT NULL CHECK(kind_confirmed IN (0,1)),
          UNIQUE(connection_id, account_key)
        );
        CREATE TABLE bank_transactions (
          ledger_id TEXT PRIMARY KEY REFERENCES ledger(id) ON DELETE RESTRICT,
          account_id TEXT NOT NULL REFERENCES bank_accounts(account_id) ON DELETE RESTRICT,
          current_provider_id TEXT NOT NULL,
          active INTEGER NOT NULL DEFAULT 1 CHECK(active IN (0,1)),
          user_classified INTEGER NOT NULL DEFAULT 0 CHECK(user_classified IN (0,1)),
          needs_review INTEGER NOT NULL DEFAULT 0 CHECK(needs_review IN (0,1)),
          kind_hint TEXT,
          category_hint TEXT,
          last_seen_at TEXT NOT NULL,
          UNIQUE(account_id, current_provider_id)
        );
        CREATE TABLE bank_transaction_ids (
          account_id TEXT NOT NULL REFERENCES bank_accounts(account_id) ON DELETE RESTRICT,
          provider_id TEXT NOT NULL,
          ledger_id TEXT NOT NULL REFERENCES bank_transactions(ledger_id) ON DELETE RESTRICT,
          PRIMARY KEY(account_id, provider_id)
        );
        CREATE INDEX bank_transactions_account ON bank_transactions(account_id, active);
        CREATE VIEW ledger_read AS
          SELECT l.*, CASE WHEN b.ledger_id IS NULL THEN 0 ELSE 1 END AS is_imported,
            COALESCE(b.needs_review, 0) AS needs_review
          FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id = l.id
          WHERE COALESCE(b.active, 1) = 1;
        PRAGMA user_version = 2;
      ''');
    });
  }

  String _providerId(String value, String label) {
    if (value.isEmpty || value.length > 500 || value.contains('\u0000')) {
      throw ArgumentError('$label is missing or invalid.');
    }
    return value;
  }

  BankSyncState _bankState(String connectionId) {
    _providerId(connectionId, 'Connection ID');
    final rows = db.select('SELECT * FROM bank_connections WHERE id = ?', [
      connectionId,
    ]);
    if (rows.isEmpty) return BankSyncState(connectionId: connectionId);
    final row = rows.first;
    return BankSyncState(
      connectionId: connectionId,
      enabled: row['enabled'] == 1,
      excluded: db.userVersion >= 8 && _bankExcluded(connectionId),
      selectedAccountKeys: (jsonDecode(
        row['selected_accounts'] as String,
      ) as List).cast<String>().toSet(),
      selectedAccountKinds:
          (jsonDecode(row['selected_kinds'] as String) as Map<String, dynamic>)
              .map(
                (key, value) =>
                    MapEntry(key, AccountKind.values.byName(value as String)),
              ),
      lastAttemptAt: _optionalTime(row['last_attempt_at']),
      lastSuccessAt: _optionalTime(row['last_success_at']),
      lastError: row['last_error'] as String?,
      cursor: row['cursor'] as String?,
      warnings: (jsonDecode(row['warnings'] as String) as List).cast<String>(),
    );
  }

  List<BankSyncState> _bankStates() => db
      .select('SELECT id FROM bank_connections ORDER BY id')
      .map((row) => _bankState(row['id'] as String))
      .toList(growable: false);

  Null _saveBankSelection(Map<String, Object?> args) {
    final id = _providerId(args['connectionId'] as String, 'Connection ID');
    if (db.userVersion >= 8 && _bankExcluded(id)) {
      throw StateError(
        'This duplicate connection is excluded. Restore it explicitly in Manage bank connections before importing.',
      );
    }
    final keys = args['accountKeys'] as Set<String>;
    final kinds = args['accountKinds'] as Map<String, AccountKind>;
    for (final kind in kinds.values) {
      _requireBankKind(kind);
    }
    if (keys.isEmpty ||
        keys.length > 100 ||
        kinds.keys.any((key) => !keys.contains(key))) {
      throw ArgumentError(
        'Select at least one account and use valid account type selections.',
      );
    }
    for (final key in keys) {
      final parts = jsonDecode(key);
      if (parts is! List ||
          parts.length != 2 ||
          parts.any((value) => value is! String) ||
          key.length > 1200) {
        throw ArgumentError('Invalid bank account key.');
      }
    }
    final old = _bankState(id);
    final selectionChanged =
        keys.length != old.selectedAccountKeys.length ||
        !keys.containsAll(old.selectedAccountKeys);
    db.execute(
      '''
      INSERT INTO bank_connections(id, enabled, selected_accounts, selected_kinds) VALUES (?,1,?,?)
      ON CONFLICT(id) DO UPDATE SET enabled = 1, selected_accounts = excluded.selected_accounts,
        selected_kinds = excluded.selected_kinds, last_error = NULL,
        cursor = CASE WHEN ? THEN NULL ELSE bank_connections.cursor END
    ''',
      [
        id,
        jsonEncode(keys.toList()..sort()),
        jsonEncode(kinds.map((key, value) => MapEntry(key, value.name))),
        selectionChanged ? 1 : 0,
      ],
    );
    return null;
  }

  Null _bankAttempt(String id, DateTime at) {
    _providerId(id, 'Connection ID');
    db.execute(
      'INSERT INTO bank_connections(id, last_attempt_at) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET last_attempt_at = excluded.last_attempt_at',
      [id, _utcTime(at)],
    );
    return null;
  }

  Null _bankFailure(String id, String message) {
    _providerId(id, 'Connection ID');
    final safe = _text(message, 'Sync status', 500, allowEmpty: true);
    db.execute(
      'INSERT INTO bank_connections(id, last_error) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET last_error = excluded.last_error',
      [id, safe],
    );
    return null;
  }

  Null _bankDisconnect(String id) {
    db.execute(
      'UPDATE bank_connections SET enabled = 0, last_error = NULL WHERE id = ?',
      [id],
    );
    return null;
  }

  void _requireManualAccount(String id) {
    if (db.select('SELECT 1 FROM bank_accounts WHERE account_id = ?', [
      id,
    ]).isNotEmpty) {
      throw StateError(
        'Bank-linked accounts use bank records. Add manual entries to a separate manual account.',
      );
    }
  }

  bool _isImported(String id) => db.select(
    'SELECT 1 FROM bank_transactions WHERE ledger_id = ?',
    [id],
  ).isNotEmpty;

  (FlowKind, String, bool) _bankClassification(
    BankTransactionSnapshot transaction,
    AccountKind? kind,
  ) {
    if (transaction.kindHint != null) {
      return (
        transaction.kindHint!,
        transaction.categoryHint?.trim().isNotEmpty == true
            ? transaction.categoryHint!.trim()
            : 'Uncategorized',
        false,
      );
    }
    final ambiguous =
        kind == null ||
        (kind == AccountKind.creditCard && transaction.amountMinor > 0) ||
        RegExp(
          r'\b(transfer|xfer|refund|reversal|reversed|reimbursement|zelle|venmo|cash\s*app)\b|credit\s*(card|crd)|payment\s*(received|thank|to)|autopay|payoff',
          caseSensitive: false,
        ).hasMatch(transaction.description) ||
        _loanProceedsEvidence.hasMatch(
          '${transaction.description} ${transaction.categoryHint ?? ''}',
        );
    return (
      transaction.amountMinor >= 0 ? FlowKind.income : FlowKind.expense,
      transaction.categoryHint?.trim().isNotEmpty == true
          ? transaction.categoryHint!.trim()
          : 'Uncategorized',
      ambiguous,
    );
  }

  BankImportResult _importBank(BankSyncBatch batch) => _atomic(() {
    final state = _bankState(batch.connectionId);
    final categoryRules = CategoryRuleMatcher(_categoryRules());
    if (!state.enabled || state.selectedAccountKeys.isEmpty)
      throw StateError('Choose bank accounts before importing.');
    if (!batch.requestedFrom.isBefore(batch.requestedTo))
      throw ArgumentError('Invalid bank import date window.');
    if (batch.fetchedAt.year < 1900 ||
        batch.fetchedAt.isAfter(
          DateTime.now().add(const Duration(minutes: 5)),
        )) {
      throw ArgumentError('Invalid bank snapshot timestamp.');
    }
    if (batch.balanceOnly) {
      if (state.cursor != batch.expectedCursor ||
          batch.nextCursor != state.cursor ||
          batch.accounts.any(
            (a) =>
                a.transactions.isNotEmpty ||
                a.removedTransactionIds.isNotEmpty ||
                a.transactionsComplete,
          )) {
        throw StateError(
          'A balance-only update cannot change transaction history or its sync position.',
        );
      }
    }
    if (batch.nextCursor != null && !batch.balanceOnly) {
      if (batch.nextCursor!.isEmpty || batch.nextCursor!.length > 20000)
        throw ArgumentError('Invalid bank sync cursor.');
      if (state.cursor != batch.expectedCursor &&
          state.cursor == batch.nextCursor &&
          state.lastSuccessAt != null) {
        return BankImportResult(
          importedAccounts: 0,
          insertedEntries: 0,
          updatedEntries: 0,
          retiredPending: 0,
          reviewCount: _connectionReviewCount(batch.connectionId),
          lastSuccessAt: state.lastSuccessAt!,
        );
      }
      if (state.cursor != batch.expectedCursor) {
        throw StateError(
          'The bank sync cursor changed while this response was in flight. Refresh again.',
        );
      }
    }
    if (state.lastSuccessAt != null &&
        batch.fetchedAt.isBefore(state.lastSuccessAt!)) {
      throw StateError(
        'This bank snapshot is older than the last successful sync.',
      );
    }
    final chosen = batch.accounts
        .where((a) => state.selectedAccountKeys.contains(a.accountKey))
        .toList();
    if (chosen.map((a) => a.accountKey).toSet().length != chosen.length ||
        !chosen
            .map((a) => a.accountKey)
            .toSet()
            .containsAll(state.selectedAccountKeys)) {
      throw StateError(
        'The bank response omitted or duplicated a selected account. Nothing was imported.',
      );
    }
    var inserted = 0;
    var updated = 0;
    var retired = 0;
    var removedEntries = 0;
    final seenAt = _utcTime(batch.fetchedAt);
    for (final snapshot in chosen) {
      _providerId(snapshot.id, 'Bank account ID');
      if (snapshot.providerConnectionId.length > 500 ||
          snapshot.providerConnectionId.contains('\u0000'))
        throw ArgumentError('Invalid institution connection ID.');
      if (snapshot.currency != 'USD')
        throw StateError(
          'Only USD accounts are supported; no account balances were combined.',
        );
      _amount(snapshot.balanceMinor, allowZero: true);
      if (snapshot.balanceAt.year < 1900 ||
          snapshot.balanceAt.isAfter(
            batch.fetchedAt.add(const Duration(minutes: 5)),
          )) {
        throw ArgumentError('Invalid bank balance timestamp.');
      }
      if (snapshot.availableBalanceMinor != null)
        _amount(snapshot.availableBalanceMinor!, allowZero: true);
      final name = _text(snapshot.name, 'Account name', 100);
      final institution = _text(
        snapshot.institution,
        'Institution',
        100,
        allowEmpty: true,
      );
      final existingAccounts = db.select(
        'SELECT * FROM bank_accounts WHERE connection_id = ? AND account_key = ?',
        [batch.connectionId, snapshot.accountKey],
      );
      late final String accountId;
      AccountKind? kind =
          state.selectedAccountKinds[snapshot.accountKey] ?? snapshot.kind;
      _requireBankKind(kind);
      if (existingAccounts.isEmpty) {
        accountId = _id();
        db.execute(
          'INSERT INTO accounts(id,name,institution,kind,currency,opening_minor) VALUES (?,?,?,?,?,0)',
          [
            accountId,
            name,
            institution,
            (kind ?? AccountKind.checking).name,
            'USD',
          ],
        );
        db.execute(
          '''INSERT INTO bank_accounts(account_id,connection_id,provider_connection_id,provider_account_id,account_key,
          reported_balance_minor,available_balance_minor,balance_at,last_synced_at,kind_confirmed) VALUES (?,?,?,?,?,?,?,?,?,?)''',
          [
            accountId,
            batch.connectionId,
            snapshot.providerConnectionId,
            snapshot.id,
            snapshot.accountKey,
            snapshot.balanceMinor,
            snapshot.availableBalanceMinor,
            _utcTime(snapshot.balanceAt),
            seenAt,
            kind == null ? 0 : 1,
          ],
        );
      } else {
        final existing = existingAccounts.single;
        accountId = existing['account_id'] as String;
        final oldKind =
            db.select('SELECT kind FROM accounts WHERE id = ?', [
                  accountId,
                ]).single['kind']
                as String;
        if (snapshot.balanceAt.isBefore(
          DateTime.parse(existing['balance_at'] as String),
        )) {
          throw StateError(
            'The bank returned an older account balance. The previous complete sync was kept.',
          );
        }
        if (existing['kind_confirmed'] == 1 &&
            !state.selectedAccountKinds.containsKey(snapshot.accountKey)) {
          kind = AccountKind.values.byName(oldKind);
        }
        db.execute(
          'UPDATE accounts SET name = ?, institution = ?, kind = ? WHERE id = ?',
          [name, institution, (kind ?? AccountKind.checking).name, accountId],
        );
        db.execute(
          'UPDATE bank_accounts SET reported_balance_minor = ?, available_balance_minor = ?, balance_at = ?, last_synced_at = ?, kind_confirmed = ? WHERE account_id = ?',
          [
            snapshot.balanceMinor,
            snapshot.availableBalanceMinor,
            _utcTime(snapshot.balanceAt),
            seenAt,
            kind == null ? 0 : 1,
            accountId,
          ],
        );
        if (existing['kind_confirmed'] != (kind == null ? 0 : 1) ||
            oldKind != (kind ?? AccountKind.checking).name) {
          _reclassifyBankEntries(accountId, kind);
        }
      }
      final transactionIds = snapshot.transactions.map((t) => t.id).toSet();
      if (transactionIds.length != snapshot.transactions.length)
        throw StateError(
          'The bank returned duplicate transaction IDs. Nothing was imported.',
        );
      // Pending entries first ensures an explicit replacement wins when the
      // response happens to include both versions, regardless of array order.
      final ordered = snapshot.transactions.toList()
        ..sort(
          (a, b) => a.isPending == b.isPending
              ? a.id.compareTo(b.id)
              : (a.isPending ? -1 : 1),
        );
      for (final transaction in ordered) {
        _providerId(transaction.id, 'Bank transaction ID');
        _amount(transaction.amountMinor, allowZero: true);
        _validateBankDate(transaction.occurredOn);
        final payee = _text(transaction.description, 'Bank description', 200);
        if (transaction.categoryHint != null)
          _text(
            transaction.categoryHint!,
            'Bank category',
            80,
            allowEmpty: true,
          );
        var existing = _bankTransaction(accountId, transaction.id);
        if (existing != null &&
            existing['current_provider_id'] != transaction.id) {
          // A provider can mention the former pending ID again; it must not
          // overwrite the explicitly linked posted transaction.
          continue;
        }
        if (existing == null &&
            transaction.replacesPendingId != null &&
            !transaction.isPending) {
          final pending = _bankTransaction(
            accountId,
            transaction.replacesPendingId!,
          );
          if (pending != null && pending['is_pending'] != 1) {
            throw StateError(
              'The bank returned conflicting pending-to-posted identifiers. Nothing was imported.',
            );
          }
          if (pending != null && pending['is_pending'] == 1) existing = pending;
        }
        final classification = _bankClassification(transaction, kind);
        final ledgerId = existing?['ledger_id'] as String? ?? _id();
        final userClassified = existing?['user_classified'] == 1;
        final flow = userClassified
            ? FlowKind.values.byName(existing!['kind'] as String)
            : classification.$1;
        var category = userClassified
            ? existing!['category'] as String
            : classification.$2;
        final preserveCategory =
            existing != null &&
            [
              'manual',
              'file',
              'rule',
              'unlocked',
            ].contains(existing['category_origin']);
        if (preserveCategory) category = existing['category'] as String;
        final categoryOrigin = category == 'Uncategorized'
            ? CategoryOrigin.uncategorized
            : CategoryOrigin.provider;
        final choice = existing == null
            ? _chooseCategory(
                categoryRules,
                accountId,
                payee,
                category,
                categoryOrigin,
              )
            : null;
        if (choice != null) category = choice.category;
        final review = userClassified ? false : classification.$3;
        final existingGroup = existing?['transfer_group'] as String?;
        final group = flow == FlowKind.transfer
            ? (existingGroup?.startsWith('match:') == true
                  ? existingGroup
                  : 'bank:$ledgerId')
            : null;
        if (existing == null) {
          _insertEntry(
            id: ledgerId,
            accountId: accountId,
            date: transaction.occurredOn,
            payee: payee,
            category: category,
            kind: flow,
            amount: transaction.amountMinor,
            pending: transaction.isPending,
            transferGroup: group,
            categoryOrigin: choice!.origin,
            categoryRuleId: choice.ruleId,
            categoryRuleRevision: choice.ruleRevision,
          );
          db.execute(
            'INSERT INTO bank_transactions(ledger_id,account_id,current_provider_id,needs_review,kind_hint,category_hint,last_seen_at) VALUES (?,?,?,?,?,?,?)',
            [
              ledgerId,
              accountId,
              transaction.id,
              review ? 1 : 0,
              transaction.kindHint?.name,
              transaction.categoryHint,
              seenAt,
            ],
          );
          inserted++;
        } else {
          final oldValues = [
            existing['occurred_on'],
            existing['payee'],
            existing['category'],
            existing['kind'],
            existing['amount_minor'],
            existing['is_pending'],
            existing['transfer_group'],
            existing['active'],
            existing['needs_review'],
            existing['kind_hint'],
            existing['category_hint'],
          ];
          final newValues = [
            _date(transaction.occurredOn),
            payee,
            category,
            flow.name,
            transaction.amountMinor,
            transaction.isPending ? 1 : 0,
            group,
            1,
            review ? 1 : 0,
            transaction.kindHint?.name,
            transaction.categoryHint,
          ];
          final changed = oldValues.asMap().entries.any(
            (e) => e.value != newValues[e.key],
          );
          db.execute(
            'UPDATE ledger SET occurred_on = ?, payee = ?, category = ?, kind = ?, amount_minor = ?, is_pending = ?, transfer_group = ? WHERE id = ?',
            [
              _date(transaction.occurredOn),
              payee,
              category,
              flow.name,
              transaction.amountMinor,
              transaction.isPending ? 1 : 0,
              group,
              ledgerId,
            ],
          );
          db.execute(
            'UPDATE bank_transactions SET current_provider_id = ?, active = 1, needs_review = ?, kind_hint = ?, category_hint = ?, last_seen_at = ? WHERE ledger_id = ?',
            [
              transaction.id,
              review ? 1 : 0,
              transaction.kindHint?.name,
              transaction.categoryHint,
              seenAt,
              ledgerId,
            ],
          );
          if (!preserveCategory && category != existing['category'])
            _recordCategory(ledgerId, categoryOrigin);
          if (changed) updated++;
        }
        db.execute(
          'INSERT INTO bank_transaction_ids(account_id,provider_id,ledger_id) VALUES (?,?,?) ON CONFLICT(account_id,provider_id) DO NOTHING',
          [accountId, transaction.id, ledgerId],
        );
      }
      for (final removedId in snapshot.removedTransactionIds) {
        _providerId(removedId, 'Removed bank transaction ID');
        if (transactionIds.contains(removedId))
          throw StateError(
            'A bank transaction was both updated and removed. Nothing was imported.',
          );
        db.execute(
          'UPDATE bank_transactions SET active = 0 WHERE account_id = ? AND current_provider_id = ? AND active=1',
          [accountId, removedId],
        );
        removedEntries += db.updatedRows;
      }
      if (batch.includesPending && snapshot.transactionsComplete) {
        db.execute(
          '''UPDATE bank_transactions SET active = 0 WHERE account_id = ? AND active = 1 AND last_seen_at != ?
          AND ledger_id IN (SELECT id FROM ledger WHERE is_pending = 1 AND occurred_on >= ? AND occurred_on < ?)''',
          [
            accountId,
            seenAt,
            _date(batch.requestedFrom.toLocal()),
            _date(batch.requestedTo.toLocal()),
          ],
        );
        retired += db.updatedRows;
      }
    }
    _invalidateChangedTransferMatches();
    if (inserted + updated + retired + removedEntries > 0)
      _auditEvent(
        'bankSync',
        'Updated bank transactions',
        inserted + updated + retired + removedEntries,
      );
    final warnings = batch.warnings
        .map((message) => _text(message, 'Bank warning', 500, allowEmpty: true))
        .toList();
    db.execute(
      'UPDATE bank_connections SET last_success_at = ?, last_error = NULL, warnings = ?, cursor = ? WHERE id = ?',
      [
        seenAt,
        jsonEncode(warnings),
        batch.nextCursor ?? state.cursor,
        batch.connectionId,
      ],
    );
    final reviewCount = _connectionReviewCount(batch.connectionId);
    return BankImportResult(
      importedAccounts: chosen.length,
      insertedEntries: inserted,
      updatedEntries: updated,
      retiredPending: retired,
      reviewCount: reviewCount,
      lastSuccessAt: batch.fetchedAt.toUtc(),
    );
  });

  int _connectionReviewCount(String connectionId) =>
      db
              .select(
                '''SELECT COUNT(*) AS n FROM bank_transactions t
    JOIN bank_accounts a ON a.account_id = t.account_id
    WHERE a.connection_id = ? AND t.active = 1 AND t.needs_review = 1''',
                [connectionId],
              )
              .single['n']
          as int;

  Row? _bankTransaction(String accountId, String providerId) {
    final rows = db.select(
      '''SELECT b.*, l.*,COALESCE(s.origin,'manual') AS category_origin FROM bank_transaction_ids i
      JOIN bank_transactions b ON b.ledger_id = i.ledger_id JOIN ledger l ON l.id = b.ledger_id
      LEFT JOIN ledger_category_state s ON s.ledger_id=l.id
      WHERE i.account_id = ? AND i.provider_id = ?''',
      [accountId, providerId],
    );
    return rows.isEmpty ? null : rows.single;
  }

  Null _classifyImported(Map<String, Object?> args) {
    _atomic(() {
      final id = args['id'] as String;
      final rows = db.select(
        'SELECT active FROM bank_transactions WHERE ledger_id = ?',
        [id],
      );
      if (rows.isEmpty || rows.single['active'] != 1)
        throw StateError('Choose an active bank-imported transaction.');
      final kind = args['kind'] as FlowKind;
      _requireUnmatched(id);
      final amount =
          db.select('SELECT amount_minor FROM ledger WHERE id=?', [
                id,
              ]).single['amount_minor']
              as int;
      _guardSplitFinancialEdit(id, amount, kind);
      _historyTouch(id);
      db.execute(
        'UPDATE ledger SET kind = ?, category = ?, note = ?, transfer_group = ? WHERE id = ?',
        [
          kind.name,
          _text(args['category'] as String, 'Category', 80),
          _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
          kind == FlowKind.transfer ? 'bank:$id' : null,
          id,
        ],
      );
      db.execute(
        'UPDATE bank_transactions SET user_classified = 1, needs_review = 0 WHERE ledger_id = ?',
        [id],
      );
      _recordCategory(id, CategoryOrigin.manual);
      db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    });
    return null;
  }

  Null _setBankAccountKind(String accountId, AccountKind kind) {
    _requireBankKind(kind);
    _atomic(() {
      final rows = db.select(
        'SELECT * FROM bank_accounts WHERE account_id = ?',
        [accountId],
      );
      if (rows.isEmpty) throw StateError('Choose a bank-linked account.');
      db.execute('UPDATE accounts SET kind = ? WHERE id = ?', [
        kind.name,
        accountId,
      ]);
      db.execute(
        'UPDATE bank_accounts SET kind_confirmed = 1 WHERE account_id = ?',
        [accountId],
      );
      final metadata = rows.single;
      final state = _bankState(metadata['connection_id'] as String);
      final kinds = {
        ...state.selectedAccountKinds,
        metadata['account_key'] as String: kind,
      };
      db.execute(
        'UPDATE bank_connections SET selected_kinds = ? WHERE id = ?',
        [
          jsonEncode(kinds.map((key, value) => MapEntry(key, value.name))),
          state.connectionId,
        ],
      );
      _reclassifyBankEntries(accountId, kind);
    });
    return null;
  }

  void _reclassifyBankEntries(String accountId, AccountKind? kind) {
    final entries = db.select(
      '''SELECT b.*, l.*,COALESCE(s.origin,'manual') AS category_origin FROM bank_transactions b JOIN ledger l ON l.id = b.ledger_id
        LEFT JOIN ledger_category_state s ON s.ledger_id=l.id
        WHERE b.account_id = ? AND b.user_classified = 0''',
      [accountId],
    );
    for (final row in entries) {
      final snapshot = BankTransactionSnapshot(
        id: row['current_provider_id'] as String,
        occurredOn: DateTime.parse(row['occurred_on'] as String),
        amountMinor: row['amount_minor'] as int,
        description: row['payee'] as String,
        isPending: row['is_pending'] == 1,
        kindHint: row['kind_hint'] == null
            ? null
            : FlowKind.values.byName(row['kind_hint'] as String),
        categoryHint: row['category_hint'] as String?,
      );
      final classification = _bankClassification(snapshot, kind);
      final id = row['ledger_id'] as String;
      final preserveCategory = [
        'manual',
        'file',
        'rule',
        'unlocked',
      ].contains(row['category_origin']);
      final category = preserveCategory
          ? row['category'] as String
          : classification.$2;
      db.execute(
        'UPDATE ledger SET kind = ?, category = ?, transfer_group = ? WHERE id = ?',
        [
          classification.$1.name,
          category,
          classification.$1 == FlowKind.transfer ? 'bank:$id' : null,
          id,
        ],
      );
      if (!preserveCategory && category != row['category'])
        _recordCategory(
          id,
          category == 'Uncategorized'
              ? CategoryOrigin.uncategorized
              : CategoryOrigin.provider,
        );
      db.execute(
        'UPDATE bank_transactions SET needs_review = ? WHERE ledger_id = ?',
        [classification.$3 ? 1 : 0, id],
      );
    }
  }
}

extension _LegacyLoanReview on _Database {
  /// Older connectors had no trusted kind for Plaid v2 loan disbursements.
  /// Preserve the underlying money and all human decisions; only request review
  /// where raw provider hints are the sole basis for the existing classification.
  int _reviewLegacyLoanProceeds() {
    var count = 0;
    final candidates = db.select("""
      SELECT b.ledger_id,l.payee,b.category_hint
      FROM bank_transactions b JOIN ledger l ON l.id=b.ledger_id
      JOIN ledger_category_state s ON s.ledger_id=l.id
      WHERE b.active=1 AND b.needs_review=0 AND b.user_classified=0
        AND b.kind_hint IS NULL AND l.kind!='transfer' AND l.is_pending=0
        AND s.origin IN ('provider','uncategorized')
        AND NOT EXISTS(SELECT 1 FROM transaction_split_sets x WHERE x.ledger_id=l.id)
    """);
    for (final row in candidates) {
      if (!_loanProceedsEvidence.hasMatch(
        '${row['payee']} ${row['category_hint'] ?? ''}',
      ))
        continue;
      db.execute(
        'UPDATE bank_transactions SET needs_review=1 WHERE ledger_id=?',
        [row['ledger_id']],
      );
      count++;
    }
    return count;
  }
}
