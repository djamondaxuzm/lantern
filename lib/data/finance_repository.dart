import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:crypto/crypto.dart';

import '../domain/models.dart';
import '../domain/bank_models.dart';
import '../domain/bank_connection_review.dart';
import '../domain/budget_models.dart';
import '../domain/csv_models.dart';
import '../domain/schedule_models.dart';
import '../domain/category_rule_models.dart';
import '../domain/integrity_models.dart';
import '../domain/insight_models.dart';
import '../domain/ofx_models.dart';
import '../domain/csv_profile.dart';
import '../domain/tax_models.dart';
import 'csv_codec.dart';
import 'ofx_codec.dart';
import 'finance_allocation_sql.dart';
import '../security/encrypted_database.dart';
import '../security/portable_backup.dart' as portable;

part 'finance_bank_import.dart';
part 'finance_bank_recovery.dart';
part 'finance_budgets.dart';
part 'finance_account_valuation.dart';
part 'finance_csv.dart';
part 'finance_planning_schema.dart';
part 'finance_schedules.dart';
part 'finance_category_rules.dart';
part 'finance_integrity_schema.dart';
part 'finance_reconciliation.dart';
part 'finance_splits.dart';
part 'finance_history.dart';
part 'finance_transfer_matching.dart';
part 'finance_insights.dart';
part 'finance_ofx.dart';
part 'finance_csv_profiles.dart';
part 'finance_taxes.dart';

const currentFinanceSchemaVersion = 9;

const _insertLedgerSql = '''
  INSERT INTO ledger (id, account_id, occurred_on, payee, category, kind, amount_minor, note, is_pending, transfer_group)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
''';

/// A single background isolate owns each connection, including all SQL work.
/// The UI never opens or queries SQLite synchronously.
class FinanceRepository {
  FinanceRepository._();

  final _events = ReceivePort();
  final _ready = Completer<void>();
  final _pending = <int, Completer<Object?>>{};
  late final StreamSubscription<Object?> _subscription;
  SendPort? _worker;
  int _sequence = 0;
  bool _closed = false;
  bool _closing = false;
  Future<void>? _closeFuture;

  static Future<FinanceRepository> open(
    String path, {
    Uint8List? encryptionKey,
    bool allowPlaintextForTesting = false,
  }) async {
    if (path.trim().isEmpty) {
      throw ArgumentError('A database file path is required.');
    }
    if (encryptionKey == null && !allowPlaintextForTesting) {
      throw StateError(
        'An encryption key is required to open a personal database.',
      );
    }
    final repository = FinanceRepository._();
    repository._subscription = repository._events.listen(repository._receive);
    try {
      await Future.wait<void>([
        Isolate.spawn(
          _databaseWorker,
          (
            repository._events.sendPort,
            path,
            encryptionKey,
            allowPlaintextForTesting,
          ),
          onError: repository._events.sendPort,
          onExit: repository._events.sendPort,
          errorsAreFatal: true,
          debugName: 'cashflow-sqlite',
        ).then((_) {}),
        repository._ready.future,
      ], eagerError: true);
      return repository;
    } catch (_) {
      await repository._subscription.cancel();
      repository._events.close();
      rethrow;
    }
  }

  void _receive(Object? message) {
    if (message is SendPort) {
      _worker = message;
      _ready.complete();
      return;
    }
    if (message is Map) {
      final error = message['error'];
      if (message['id'] == null) {
        _fail(StateError('$error'));
        return;
      }
      final completion = _pending.remove(message['id']);
      if (completion == null) return;
      if (error != null) {
        completion.completeError(StateError('$error'));
      } else {
        completion.complete(message['result']);
      }
      return;
    }
    if (!_closed && (!_closing || _pending.isNotEmpty)) {
      _fail(
        StateError(
          'The local database stopped responding. Please reopen the app.',
        ),
      );
    }
  }

  void _fail(Object error) {
    _closed = true;
    if (!_ready.isCompleted) _ready.completeError(error);
    for (final request in _pending.values) {
      request.completeError(error);
    }
    _pending.clear();
    unawaited(_subscription.cancel());
    _events.close();
  }

  Future<T> _request<T>(String method, [Map<String, Object?> args = const {}]) {
    if (_closed || (_closing && method != 'close')) {
      return Future<T>.error(StateError('This database is closed.'));
    }
    final id = ++_sequence;
    final completion = Completer<Object?>();
    _pending[id] = completion;
    _worker!.send({'id': id, 'method': method, 'args': args});
    return completion.future.then((result) => result as T);
  }

  Future<List<Account>> getAccounts() => _request('accounts');

  Future<List<CategoryRule>> listCategoryRules() => _request('categoryRules');
  Future<String> saveCategoryRule(CategoryRule rule) =>
      _request('saveCategoryRule', {'rule': rule});
  Future<void> deleteCategoryRule(String id) =>
      _request('deleteCategoryRule', {'id': id});
  Future<void> reorderCategoryRules(List<String> ids) =>
      _request('reorderCategoryRules', {'ids': ids});
  Future<CategoryRulePreview> previewCategoryRules({
    DateRange? range,
    String? accountId,
  }) => _request('previewCategoryRules', {
    'range': range,
    'accountId': accountId,
  });
  Future<int> commitCategoryRulePreview(
    String previewId, {
    required Set<String> entryIds,
  }) => _request('commitCategoryRulePreview', {
    'previewId': previewId,
    'entryIds': entryIds,
  });
  Future<void> allowCategoryRules(String entryId) =>
      _request('allowCategoryRules', {'id': entryId});

  Future<portable.PortableBackupInfo> exportPortableBackup(
    String destination,
    String passphrase, {
    required String workspaceKind,
  }) => _request('exportPortableBackup', {
    'destination': destination,
    'passphrase': passphrase,
    'workspaceKind': workspaceKind,
  });

  static Future<portable.PortableBackupInfo> inspectBackup(
    String sourcePath,
    String passphrase,
  ) => Isolate.run(
    () => portable.inspectPortableBackup(
      sourcePath,
      passphrase,
      validateSchema: _validateLegacyDatabase,
    ),
  );

  static Future<portable.PortableBackupInfo> restoreToNewDatabase(
    String sourcePath,
    String passphrase,
    String destination,
    Uint8List newDeviceKey,
  ) async {
    final key = Uint8List.fromList(newDeviceKey);
    try {
      return await Isolate.run(() {
        try {
          return portable.restorePortableBackup(
            sourcePath,
            passphrase,
            destination,
            key,
            validateSchema: _validateLegacyDatabase,
          );
        } finally {
          key.fillRange(0, key.length, 0);
        }
      });
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<CsvDocument> inspectCsv(Uint8List bytes, {String delimiter = ','}) =>
      _request('csvInspect', {'bytes': bytes, 'delimiter': delimiter});
  Future<void> discardCsvDocument(String documentId) =>
      _request('csvDiscard', {'documentId': documentId});
  Future<void> classifyCsvEntry(
    String id, {
    required FlowKind kind,
    required String category,
    String note = '',
  }) => _request('csvClassify', {
    'id': id,
    'kind': kind,
    'category': category,
    'note': note,
  });

  Future<List<ScheduledItem>> listScheduledItems() =>
      _request('scheduledItems');
  Future<String> saveScheduledItem(ScheduledItem item) =>
      _request('saveScheduledItem', {'item': item});
  Future<void> deleteScheduledItem(String id) =>
      _request('deleteScheduledItem', {'id': id});
  Future<void> skipScheduledOccurrence(String id, DateTime date) =>
      _request('skipScheduledOccurrence', {'id': id, 'date': date});
  Future<void> restoreSkippedOccurrence(String id, DateTime date) =>
      _request('restoreSkippedOccurrence', {'id': id, 'date': date});
  Future<CsvImportPreview> previewCsvImport(
    CsvDocument document, {
    required String accountId,
    required CsvColumnMapping mapping,
    Map<int, CsvRowClassification> classifications = const {},
  }) => _request('csvPreview', {
    'document': document,
    'accountId': accountId,
    'mapping': mapping,
    'classifications': classifications,
  });
  Future<CsvImportResult> commitCsvImport(
    String previewId, {
    required Set<int> selectedRows,
    Set<int> acceptedDuplicateRows = const {},
  }) => _request('csvCommit', {
    'previewId': previewId,
    'selectedRows': selectedRows,
    'acceptedDuplicateRows': acceptedDuplicateRows,
  });
  Future<Uint8List> exportCsv(
    DateRange range, {
    String? accountId,
    String search = '',
  }) => _request('csvExport', {
    'range': range,
    'accountId': accountId,
    'search': search,
  });

  Future<CashflowReport> report(DateRange range, {String? accountId}) =>
      _request('report', {'range': range, 'accountId': accountId});

  Future<LedgerPage> transactions(
    DateRange range, {
    String? accountId,
    String search = '',
    int offset = 0,
    int limit = 50,
  }) => _request('transactions', {
    'range': range,
    'accountId': accountId,
    'search': search,
    'offset': offset,
    'limit': limit,
  });

  Future<void> addAccount({
    required String name,
    required String institution,
    required AccountKind kind,
    required int openingBalanceMinor,
  }) => _request('addAccount', {
    'name': name,
    'institution': institution,
    'kind': kind,
    'openingBalanceMinor': openingBalanceMinor,
  });

  /// Sets a manual account's current value without inventing cashflow entries.
  Future<void> updateAccountBalance(String id, int balanceMinor) => _request(
    'updateAccountBalance',
    {'id': id, 'balanceMinor': balanceMinor},
  );

  Future<void> addEntry({
    required String accountId,
    required DateTime occurredOn,
    required String payee,
    required String category,
    required FlowKind kind,
    required int amountMinor,
    String note = '',
    bool isPending = false,
  }) => _request('addEntry', {
    'accountId': accountId,
    'occurredOn': occurredOn,
    'payee': payee,
    'category': category,
    'kind': kind,
    'amountMinor': amountMinor,
    'note': note,
    'isPending': isPending,
  });

  Future<void> addTransfer({
    required String fromAccountId,
    required String toAccountId,
    required DateTime occurredOn,
    required int amountMinor,
    String note = '',
  }) => _request('addTransfer', {
    'fromAccountId': fromAccountId,
    'toAccountId': toAccountId,
    'occurredOn': occurredOn,
    'amountMinor': amountMinor,
    'note': note,
  });

  Future<void> updateEntry(
    String id, {
    required String accountId,
    required DateTime occurredOn,
    required String payee,
    required String category,
    required FlowKind kind,
    required int amountMinor,
    String note = '',
    bool isPending = false,
  }) => _request('updateEntry', {
    'id': id,
    'accountId': accountId,
    'occurredOn': occurredOn,
    'payee': payee,
    'category': category,
    'kind': kind,
    'amountMinor': amountMinor,
    'note': note,
    'isPending': isPending,
  });

  Future<void> deleteEntry(String id) => _request('deleteEntry', {'id': id});

  Future<void> seedDemo(DateTime now) => _request('seedDemo', {'now': now});

  Future<BankSyncState> getBankSyncState(String connectionId) =>
      _request('bankState', {'connectionId': connectionId});

  Future<List<BankSyncState>> getBankSyncStates() => _request('bankStates');

  Future<void> saveBankConnectionSelection(
    String connectionId, {
    required Set<String> accountKeys,
    Map<String, AccountKind> accountKinds = const {},
  }) => _request('bankSelection', {
    'connectionId': connectionId,
    'accountKeys': accountKeys,
    'accountKinds': accountKinds,
  });

  Future<void> recordBankSyncAttempt(String connectionId, DateTime at) =>
      _request('bankAttempt', {'connectionId': connectionId, 'at': at});

  Future<void> recordBankSyncFailure(String connectionId, String message) =>
      _request('bankFailure', {
        'connectionId': connectionId,
        'message': message,
      });

  Future<void> disconnectBank(String connectionId) =>
      _request('bankDisconnect', {'connectionId': connectionId});

  Future<BankImportResult> importBankSnapshot(BankSyncBatch batch) =>
      _request('bankImport', {'batch': batch});

  Future<void> classifyImportedEntry(
    String entryId, {
    required FlowKind kind,
    required String category,
    String note = '',
  }) => _request('bankClassify', {
    'id': entryId,
    'kind': kind,
    'category': category,
    'note': note,
  });

  Future<void> setLinkedAccountKind(String accountId, AccountKind kind) =>
      _request('bankAccountKind', {'accountId': accountId, 'kind': kind});

  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    if (_closed || _closing) return;
    _closing = true;
    try {
      await _request<void>('close');
    } finally {
      _closed = true;
      await _subscription.cancel();
      _events.close();
    }
  }
}

void _databaseWorker((SendPort, String, Uint8List?, bool) initial) {
  final (client, path, key, allowPlaintext) = initial;
  late final _Database database;
  try {
    database = _Database(path, key, allowPlaintext);
  } catch (error) {
    client.send({'error': '$error'});
    return;
  } finally {
    // Isolate.spawn copies the byte buffer. SQLCipher now owns its native key;
    // do not retain this temporary Dart copy until a later garbage collection.
    if (key != null) key.fillRange(0, key.length, 0);
  }
  final db = database;
  final commands = ReceivePort();
  client.send(commands.sendPort);
  commands.listen((dynamic command) {
    final id = command['id'] as int;
    final method = command['method'] as String;
    final args = Map<String, Object?>.from(command['args'] as Map);
    try {
      final result = db.handle(method, args);
      client.send({'id': id, 'result': result});
    } catch (error) {
      client.send({'id': id, 'error': '$error'});
    }
    if (method == 'close') commands.close();
  });
}

class _Database {
  _Database(String path, Uint8List? key, bool allowPlaintext) {
    if (path != ':memory:') File(path).parent.createSync(recursive: true);
    if (key == null && !allowPlaintext) {
      throw StateError('A database encryption key is required.');
    }
    db = key == null
        ? sqlite3.open(path)
        : openEncryptedDatabase(
            path,
            key,
            validateLegacy: _validateLegacyDatabase,
          );
    try {
      db.execute('PRAGMA busy_timeout = 5000');
      db.execute('PRAGMA foreign_keys = ON');
      // Grow the main page cache lazily toward 16 MiB to avoid repeatedly
      // decrypting history/provenance index pages during large atomic imports.
      // This is a per-connection cache target, not an app-wide memory limit.
      db.execute('PRAGMA main.cache_size = -16384');
      _validateLegacyDatabase(db);
      final version =
          db.select('PRAGMA user_version').first['user_version'] as int;
      if (version > currentFinanceSchemaVersion) {
        throw StateError(
          'This database was created by a newer app. Update Lantern to open it.',
        );
      }
      final applicationId =
          db.select('PRAGMA application_id').first['application_id'] as int;
      if ((version != 0 || applicationId != 0) && applicationId != 1128680535) {
        throw StateError(
          'This file is not a Lantern database. It has not been changed.',
        );
      }
      if (version == 0) {
        final existing = db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
        );
        if (existing.isNotEmpty) {
          throw StateError(
            'This is not an empty Lantern database. It has not been changed.',
          );
        }
        _atomic(() {
          db.execute('''
            CREATE TABLE accounts (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 100),
              institution TEXT NOT NULL DEFAULT '',
              kind TEXT NOT NULL CHECK(kind IN ('checking', 'savings', 'creditCard', 'cash')),
              currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency = 'USD'),
              opening_minor INTEGER NOT NULL CHECK(opening_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor)
            );
            CREATE TABLE ledger (
              id TEXT PRIMARY KEY,
              account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE RESTRICT,
              occurred_on TEXT NOT NULL,
              payee TEXT NOT NULL CHECK(length(trim(payee)) BETWEEN 1 AND 200),
              category TEXT NOT NULL,
              kind TEXT NOT NULL CHECK(kind IN ('income', 'expense', 'transfer')),
              amount_minor INTEGER NOT NULL CHECK(amount_minor != 0 AND amount_minor BETWEEN -$maxMoneyMinor AND $maxMoneyMinor),
              note TEXT NOT NULL DEFAULT '',
              is_pending INTEGER NOT NULL DEFAULT 0 CHECK(is_pending IN (0, 1)),
              transfer_group TEXT,
              CHECK((kind = 'transfer' AND transfer_group IS NOT NULL AND is_pending = 0)
                OR (kind != 'transfer' AND transfer_group IS NULL))
            );
            CREATE INDEX ledger_date ON ledger(occurred_on DESC, id DESC);
            CREATE INDEX ledger_account_date ON ledger(account_id, occurred_on DESC, id DESC);
            CREATE INDEX ledger_transfer ON ledger(transfer_group) WHERE transfer_group IS NOT NULL;
            PRAGMA application_id = 1128680535;
            PRAGMA user_version = 1;
          ''');
        });
      }
      _migrateBankSchema();
      _migrateAccountKinds();
      _migratePlanningSchema();
      _migrateCategoryRules();
      _migrateIntegritySchema();
      // These additive migrations commit together. The earlier account table
      // rebuild needs its own transaction with foreign keys disabled outside it.
      _atomic(() {
        _migrateSpendingGoalsSchema();
        _migrateBankRecoverySchema();
        _migrateTaxSchema();
        _validateLegacyDatabase(db);
      });
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      // Additive indexes also cover existing v2 databases. They hold no cached
      // totals and stay consistent with every insert, correction and removal.
      db.execute('''
        CREATE INDEX IF NOT EXISTS ledger_posted_amount
          ON ledger(account_id, amount_minor) WHERE is_pending = 0;
        CREATE INDEX IF NOT EXISTS bank_retired_entries
          ON bank_transactions(ledger_id) WHERE active = 0;
      ''');
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  late final Database db;
  final Random _random = Random.secure();
  final Map<String, _CsvSource> _csvSources = {};
  final Map<String, _CsvPrepared> _csvPreviews = {};
  final Map<String, _CategoryPrepared> _categoryPreviews = {};
  final Map<String, _ReconciliationPrepared> _reconciliationPreviews = {};
  final Map<String, _MatchPrepared> _matchPreviews = {};
  final Map<String, _OfxSource> _ofxSources = {};
  final Map<String, _OfxPrepared> _ofxPreviews = {};
  _HistoryContext? _historyContext;
  int _transactionDepth = 0;

  Object? handle(String method, Map<String, Object?> args) => switch (method) {
    'accounts' => _accounts(),
    'taxProfile' => _getTaxProfile(args['year'] as int),
    'taxProfileSave' => _saveTaxProfile(args['profile'] as TaxProfile),
    'taxProfileDelete' => _deleteTaxProfile(args['year'] as int),
    'taxIncome' => _getTaxIncome(args['year'] as int),
    'spendingGoals' => _loadSpendingGoals(args['now'] as DateTime),
    'spendingGoalSave' => _saveSpendingGoal(args),
    'spendingGoalDelete' => _deleteSpendingGoal(args['category'] as String),
    'reconciliationPreview' => _previewReconciliation(args),
    'reconciliationSave' => _saveReconciliation(args),
    'reconciliations' => _reconciliations(args),
    'transferCandidates' => _transferCandidates(args),
    'transferMatchPreview' => _previewTransferMatch(args),
    'transferMatchConfirm' => _journalMutation(
      'transferMatch',
      'Matched existing transfer entries',
      () => _confirmTransferMatch(args['previewId'] as String),
      undoable: false,
    ),
    'transferMatches' => _transferMatches(args),
    'transferUnmatch' => _journalMutation(
      'transferUnmatch',
      'Unmatched transfer entries',
      () => _unmatchTransfer(args['id'] as String),
      undoable: false,
    ),
    'transactionSplits' => _transactionSplits(args['id'] as String),
    'transactionSplitsSet' => _journalMutation(
      'split',
      'Set transaction categories',
      () => _setTransactionSplits(args),
      undoable: !_isImported(args['id'] as String),
    ),
    'transactionSplitsClear' => _journalMutation(
      'splitClear',
      'Cleared transaction categories',
      () => _clearTransactionSplits(args['id'] as String),
      undoable: !_isImported(args['id'] as String),
    ),
    'changeHistory' => _changeHistory(args),
    'undoChange' => _undoChange(args['id'] as String),
    'insightCapture' => _captureNetWorthSnapshot(args['now'] as DateTime),
    'insightLoad' => _loadInsights(args),
    'insightTransactions' => _insightTransactions(args),
    'ofxInspect' => _inspectOfx(args),
    'ofxDiscard' => _discardOfx(args['documentId'] as String),
    'ofxPreview' => _previewOfx(args),
    'ofxCommit' => _journalMutation(
      'ofxImport',
      'Imported OFX statement',
      () => _commitOfx(args),
    ),
    'ofxClassify' => _journalMutation(
      'ofxClassify',
      'Changed OFX classification',
      () => _classifyOfx(args),
    ),
    'csvProfiles' => _listCsvProfiles(),
    'csvProfileSave' => _saveCsvProfile(args['profile'] as CsvMappingProfile),
    'csvProfileDelete' => _deleteCsvProfile(args['id'] as String),
    'categoryRules' => _categoryRules(),
    'saveCategoryRule' => _saveCategoryRule(args['rule'] as CategoryRule),
    'deleteCategoryRule' => _deleteCategoryRule(args['id'] as String),
    'reorderCategoryRules' => _reorderCategoryRules(
      args['ids'] as List<String>,
    ),
    'previewCategoryRules' => _previewCategoryRules(args),
    'commitCategoryRulePreview' => _journalMutation(
      'categoryRules',
      'Applied category rules',
      () => _commitCategoryPreview(args),
      undoable: false,
    ),
    'allowCategoryRules' => _allowCategoryRules(args['id'] as String),
    'exportPortableBackup' => portable.exportPortableBackup(
      db,
      args['destination'] as String,
      args['passphrase'] as String,
      workspaceKind: args['workspaceKind'] as String,
      validateSchema: _validateLegacyDatabase,
    ),
    'csvInspect' => _inspectCsv(args),
    'csvDiscard' => _discardCsv(args['documentId'] as String),
    'csvClassify' => _journalMutation(
      'csvClassify',
      'Changed CSV classification',
      () => _classifyCsv(args),
    ),
    'scheduledItems' => _scheduledItems(),
    'saveScheduledItem' => _saveScheduled(args['item'] as ScheduledItem),
    'deleteScheduledItem' => _deleteScheduled(args['id'] as String),
    'skipScheduledOccurrence' => _skipScheduled(
      args['id'] as String,
      args['date'] as DateTime,
      false,
    ),
    'restoreSkippedOccurrence' => _skipScheduled(
      args['id'] as String,
      args['date'] as DateTime,
      true,
    ),
    'csvPreview' => _previewCsv(args),
    'csvCommit' => _journalMutation(
      'csvImport',
      'Imported CSV statement',
      () => _commitCsv(args),
    ),
    'csvExport' => _exportCsv(args),
    'updateAccountBalance' => _updateAccountBalance(args),
    'report' => _report(
      args['range'] as DateRange,
      args['accountId'] as String?,
    ),
    'transactions' => _transactions(args),
    'addAccount' => _addAccount(args),
    'addEntry' => _journalMutation(
      'manualAdd',
      'Added transaction',
      () => _addEntry(args),
    ),
    'updateEntry' => _journalMutation(
      'manualEdit',
      'Edited transaction',
      () => _updateEntry(args),
    ),
    'addTransfer' => _journalMutation(
      'manualTransfer',
      'Created manual transfer',
      () => _addTransfer(args),
    ),
    'deleteEntry' => _journalMutation(
      'manualDelete',
      'Deleted transaction',
      () => _deleteEntry(args['id'] as String),
    ),
    'seedDemo' => _seedDemo(args['now'] as DateTime),
    'bankState' => _bankState(args['connectionId'] as String),
    'bankStates' => _bankStates(),
    'bankStoredConnections' => _storedBankConnections(),
    'bankExcludeDuplicate' => _excludeDuplicateBank(args),
    'bankReplaceConnection' => _replaceBankConnection(args),
    'bankRestoreExcluded' => _restoreExcludedBank(
      args['id'] as String,
      resumeSync: args['resumeSync'] as bool? ?? true,
    ),
    'bankSelection' => _saveBankSelection(args),
    'bankAttempt' => _bankAttempt(
      args['connectionId'] as String,
      args['at'] as DateTime,
    ),
    'bankFailure' => _bankFailure(
      args['connectionId'] as String,
      args['message'] as String,
    ),
    'bankDisconnect' => _bankDisconnect(args['connectionId'] as String),
    'bankImport' => _importBank(args['batch'] as BankSyncBatch),
    'bankClassify' => _journalMutation(
      'bankClassify',
      'Reviewed bank classification',
      () => _classifyImported(args),
      undoable: false,
    ),
    'bankAccountKind' => _setBankAccountKind(
      args['accountId'] as String,
      args['kind'] as AccountKind,
    ),
    'close' => _dispose(),
    _ => throw ArgumentError('Unknown database operation.'),
  };

  Null _dispose() {
    db.close();
    return null;
  }

  String _id() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  T _atomic<T>(T Function() body) {
    final depth = _transactionDepth++;
    final savepoint = 'lantern_nested_$depth';
    try {
      db.execute(depth == 0 ? 'BEGIN IMMEDIATE' : 'SAVEPOINT $savepoint');
    } catch (_) {
      _transactionDepth--;
      rethrow;
    }
    try {
      final result = body();
      db.execute(depth == 0 ? 'COMMIT' : 'RELEASE $savepoint');
      return result;
    } catch (_) {
      // A SQLite RAISE(ROLLBACK), I/O failure or interrupt may have already
      // rolled back the outer transaction. Preserve the original failure.
      if (db.autocommit) {
        rethrow;
      } else if (depth == 0) {
        db.execute('ROLLBACK');
      } else {
        db.execute('ROLLBACK TO $savepoint');
        db.execute('RELEASE $savepoint');
      }
      rethrow;
    } finally {
      _transactionDepth--;
    }
  }

  // Aggregate narrow posted amounts, then subtract explicitly retired bank
  // records. Joining ledger_read here materializes every transaction column.
  // CROSS JOIN makes the sparse retired index drive its lookup, instead of
  // letting SQLite scan the entire ledger to find a few removed bank records.
  List<Account> _accounts() => db
      .select('''
    SELECT a.*, a.opening_minor + COALESCE((
        SELECT SUM(l.amount_minor) FROM ledger l
        WHERE l.account_id = a.id AND l.is_pending = 0
      ), 0) - COALESCE(retired.amount_minor, 0) AS balance_minor,
      b.reported_balance_minor, b.available_balance_minor, b.balance_at, b.last_synced_at, b.kind_confirmed
    FROM accounts a LEFT JOIN bank_accounts b ON b.account_id = a.id
    LEFT JOIN (
      SELECT l.account_id, SUM(l.amount_minor) AS amount_minor
      FROM bank_transactions t CROSS JOIN ledger l ON l.id = t.ledger_id
      WHERE t.active = 0 AND l.is_pending = 0
      GROUP BY l.account_id
    ) retired ON retired.account_id = a.id
    WHERE NOT EXISTS(SELECT 1 FROM bank_connection_exclusions x WHERE x.connection_id=b.connection_id)
    ORDER BY a.name COLLATE NOCASE, a.id
  ''')
      .map(
        (row) => Account(
          id: row['id'] as String,
          name: row['name'] as String,
          institution: row['institution'] as String,
          kind: AccountKind.values.byName(row['kind'] as String),
          currency: row['currency'] as String,
          openingBalanceMinor: row['opening_minor'] as int,
          balanceMinor:
              (row['reported_balance_minor'] ?? row['balance_minor']) as int,
          ledgerBalanceMinor: row['balance_minor'] as int,
          reportedBalanceMinor: row['reported_balance_minor'] as int?,
          availableBalanceMinor: row['available_balance_minor'] as int?,
          reportedBalanceAt: _optionalTime(row['balance_at']),
          lastSyncedAt: _optionalTime(row['last_synced_at']),
          needsReview: row['kind_confirmed'] == 0,
        ),
      )
      .toList(growable: false);

  (String, List<Object?>) _filter(DateRange range, String? accountId) {
    final clauses = <String>[];
    final params = <Object?>[];
    if (range.start != null) {
      clauses.add('occurred_on >= ?');
      params.add(_date(range.start!));
    }
    if (range.endExclusive != null) {
      clauses.add('occurred_on < ?');
      params.add(_date(range.endExclusive!));
    }
    if (accountId != null) {
      clauses.add('account_id = ?');
      params.add(accountId);
    }
    return (clauses.isEmpty ? '1 = 1' : clauses.join(' AND '), params);
  }

  CashflowReport _report(DateRange range, String? accountId) {
    // All report queries share a read snapshot, even if another app window
    // commits a transaction between the totals and category queries.
    db.execute('BEGIN');
    try {
      final result = _readReport(range, accountId);
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  CashflowReport _readReport(DateRange range, String? accountId) {
    final (where, params) = _filter(range, accountId);
    final totals = db.select('''
      SELECT COALESCE(SUM(CASE WHEN kind = 'income' AND is_pending = 0 AND needs_review = 0 THEN amount_minor ELSE 0 END), 0) AS income,
        COALESCE(SUM(CASE WHEN kind = 'expense' AND is_pending = 0 AND needs_review = 0 THEN -amount_minor ELSE 0 END), 0) AS expense,
        COALESCE(SUM(is_pending), 0) AS pending,
        COALESCE(SUM(needs_review), 0) AS review,
        COUNT(DISTINCT transfer_group) AS transfers
      FROM ledger_read WHERE $where
    ''', params).first;
    final daily = db
        .select('''
      SELECT occurred_on,
        SUM(CASE WHEN kind = 'income' THEN amount_minor ELSE 0 END) AS income,
        SUM(CASE WHEN kind = 'expense' THEN -amount_minor ELSE 0 END) AS expense
      FROM ledger_read WHERE $where AND is_pending = 0 AND kind != 'transfer' AND needs_review = 0
      GROUP BY occurred_on ORDER BY occurred_on
    ''', params)
        .map(
          (row) => DailyFlow(
            date: DateTime.parse(row['occurred_on'] as String),
            incomeMinor: row['income'] as int,
            expenseMinor: row['expense'] as int,
          ),
        )
        .toList(growable: false);
    final allocation = allocationRead(db, where, params);
    final categories = db
        .select('''
      ${allocation.cte}
      SELECT category, SUM(-amount_minor) AS amount
      FROM ${allocation.source} WHERE ${allocation.filter} AND kind = 'expense' AND is_pending = 0 AND needs_review = 0
      GROUP BY category HAVING SUM(-amount_minor) != 0
      ORDER BY amount DESC, category COLLATE NOCASE
    ''', params)
        .map(
          (row) => CategoryTotal(
            category: row['category'] as String,
            amountMinor: row['amount'] as int,
          ),
        )
        .toList(growable: false);
    return CashflowReport(
      incomeMinor: totals['income'] as int,
      expenseMinor: totals['expense'] as int,
      pendingCount: totals['pending'] as int,
      transferCount: totals['transfers'] as int,
      reviewCount: totals['review'] as int,
      daily: daily,
      categories: categories,
    );
  }

  LedgerPage _transactions(Map<String, Object?> args) {
    final offset = args['offset'] as int;
    final limit = args['limit'] as int;
    if (offset < 0 || limit < 1 || limit > 500) {
      throw ArgumentError('Invalid transaction page.');
    }
    final (baseWhere, params) = _filter(
      args['range'] as DateRange,
      args['accountId'] as String?,
    );
    var where = baseWhere;
    final search = (args['search'] as String).trim();
    if (search.length > 200) {
      throw ArgumentError('Search is limited to 200 characters.');
    }
    if (search.isNotEmpty) {
      final literal = search
          .replaceAll('\\', '\\\\')
          .replaceAll('%', '\\%')
          .replaceAll('_', '\\_');
      where += " AND (payee LIKE ? ESCAPE '\\' OR category LIKE ? ESCAPE '\\' OR note LIKE ? ESCAPE '\\')";
      params.addAll(List.filled(3, '%$literal%'));
    }
    params.addAll([limit + 1, offset]);
    final rows = db.select('''
      SELECT *, ${_entryColumns('ledger_read')}
      FROM ledger_read WHERE $where ORDER BY occurred_on DESC, id DESC LIMIT ? OFFSET ?
    ''', params);
    return LedgerPage(
      entries: rows.take(limit).map(_entry).toList(growable: false),
      hasMore: rows.length > limit,
    );
  }

  LedgerEntry _entry(Row row) => LedgerEntry(
    id: row['id'] as String,
    accountId: row['account_id'] as String,
    occurredOn: DateTime.parse(row['occurred_on'] as String),
    payee: row['payee'] as String,
    category: row['category'] as String,
    amountMinor: row['amount_minor'] as int,
    kind: FlowKind.values.byName(row['kind'] as String),
    note: row['note'] as String,
    isPending: row['is_pending'] == 1,
    transferGroupId: row['transfer_group'] as String?,
    isImported: row['is_imported'] == 1,
    isCsvImported: row['is_csv_imported'] == 1,
    isOfxImported: row['is_ofx_imported'] == 1,
    categoryLocked: row['category_locked'] == 1,
    needsReview: row['needs_review'] == 1,
    splitCount: row['split_count'] as int? ?? 0,
    isSplitCurrent: row['split_current'] != 0,
    matchedTransferId: row['matched_transfer_id'] as String?,
    integrityWarning: row['integrity_warning'] as String?,
  );

  Null _addAccount(Map<String, Object?> args) {
    final amount = args['openingBalanceMinor'] as int;
    _amount(amount, allowZero: true);
    db.execute(
      "INSERT INTO accounts (id, name, institution, kind, currency, opening_minor) VALUES (?, ?, ?, ?, 'USD', ?)",
      [
        _id(),
        _text(args['name'] as String, 'Account name', 100),
        _text(
          args['institution'] as String,
          'Institution',
          100,
          allowEmpty: true,
        ),
        (args['kind'] as AccountKind).name,
        amount,
      ],
    );
    return null;
  }

  Null _addEntry(Map<String, Object?> args) => _atomic(() {
    final kind = args['kind'] as FlowKind;
    if (kind == FlowKind.transfer) {
      throw ArgumentError('Use Transfer to move money between accounts.');
    }
    final amount = args['amountMinor'] as int;
    _amount(amount);
    final date = args['occurredOn'] as DateTime;
    _validateDate(date);
    _requireAccount(args['accountId'] as String);
    _requireManualAccount(args['accountId'] as String);
    _insertEntry(
      id: _id(),
      accountId: args['accountId'] as String,
      date: date,
      payee: _text(args['payee'] as String, 'Payee', 200),
      category: _text(args['category'] as String, 'Category', 80),
      kind: kind,
      amount: amount,
      note: _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
      pending: args['isPending'] as bool,
    );
    return null;
  });

  void _insertEntry({
    required String id,
    required String accountId,
    required DateTime date,
    required String payee,
    required String category,
    required FlowKind kind,
    required int amount,
    String note = '',
    bool pending = false,
    String? transferGroup,
    CategoryOrigin categoryOrigin = CategoryOrigin.manual,
    String? categoryRuleId,
    int? categoryRuleRevision,
    PreparedStatement? entryStatement,
    PreparedStatement? categoryStatement,
  }) {
    _historyTouch(id, isNew: true);
    final values = <Object?>[
      id,
      accountId,
      _date(date),
      payee,
      category,
      kind.name,
      amount,
      note,
      pending ? 1 : 0,
      transferGroup,
    ];
    if (entryStatement == null) {
      db.execute(_insertLedgerSql, values);
    } else {
      entryStatement.execute(values);
    }
    _recordCategory(
      id,
      categoryOrigin,
      ruleId: categoryRuleId,
      ruleRevision: categoryRuleRevision,
      statement: categoryStatement,
    );
  }

  Null _updateEntry(Map<String, Object?> args) {
    _atomic(() {
      final id = args['id'] as String;
      if (_isImported(id)) {
        throw StateError(
          'Bank transaction amounts and dates are read-only. Change its classification instead.',
        );
      }
      if (db.select('SELECT 1 FROM ofx_import_rows WHERE ledger_id=?', [
        id,
      ]).isNotEmpty)
        throw StateError(
          'OFX financial facts are read-only. Change the classification instead.',
        );
      final existing = db.select('SELECT kind FROM ledger WHERE id = ?', [id]);
      if (existing.isEmpty) {
        throw StateError(
          'This transaction no longer exists. Refresh the list.',
        );
      }
      final kind = args['kind'] as FlowKind;
      _requireUnmatched(id);
      if (existing.first['kind'] == 'transfer' || kind == FlowKind.transfer) {
        throw ArgumentError(
          'Delete and recreate a transfer so both accounts stay in balance.',
        );
      }
      final amount = args['amountMinor'] as int;
      _guardSplitFinancialEdit(id, amount, kind);
      _amount(amount);
      final date = args['occurredOn'] as DateTime;
      _validateDate(date);
      _requireAccount(args['accountId'] as String);
      _requireManualAccount(args['accountId'] as String);
      _historyTouch(id);
      db.execute(
        '''
        UPDATE ledger SET account_id = ?, occurred_on = ?, payee = ?, category = ?,
          kind = ?, amount_minor = ?, note = ?, is_pending = ? WHERE id = ?
      ''',
        [
          args['accountId'],
          _date(date),
          _text(args['payee'] as String, 'Payee', 200),
          _text(args['category'] as String, 'Category', 80),
          kind.name,
          amount,
          _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
          args['isPending'] == true ? 1 : 0,
          id,
        ],
      );
      _recordCategory(id, CategoryOrigin.manual);
      db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    });
    return null;
  }

  Null _addTransfer(Map<String, Object?> args) {
    final from = args['fromAccountId'] as String;
    final to = args['toAccountId'] as String;
    if (from == to) throw ArgumentError('Choose two different accounts.');
    final amount = args['amountMinor'] as int;
    _amount(amount);
    if (amount < 0) throw ArgumentError('Transfer amount must be positive.');
    final date = args['occurredOn'] as DateTime;
    _validateDate(date);
    final note = _text(args['note'] as String, 'Note', 2000, allowEmpty: true);
    _atomic(() {
      final fromName = _requireAccount(from);
      final toName = _requireAccount(to);
      _requireManualAccount(from);
      _requireManualAccount(to);
      final group = _id();
      _insertEntry(
        id: _id(),
        accountId: from,
        date: date,
        payee: 'To $toName',
        category: 'Transfer',
        kind: FlowKind.transfer,
        amount: -amount,
        note: note,
        transferGroup: group,
      );
      _insertEntry(
        id: _id(),
        accountId: to,
        date: date,
        payee: 'From $fromName',
        category: 'Transfer',
        kind: FlowKind.transfer,
        amount: amount,
        note: note,
        transferGroup: group,
      );
    });
    return null;
  }

  Null _deleteEntry(String id) {
    _atomic(() {
      _requireUnmatched(id);
      if (_isImported(id)) {
        throw StateError(
          'Bank-imported transactions cannot be deleted locally. Correct the classification instead.',
        );
      }
      final rows = db.select('SELECT transfer_group FROM ledger WHERE id = ?', [
        id,
      ]);
      if (rows.isEmpty) {
        throw StateError(
          'This transaction no longer exists. Refresh the list.',
        );
      }
      final group = rows.first['transfer_group'];
      final touched = group == null
          ? [id]
          : db
                .select('SELECT id FROM ledger WHERE transfer_group=?', [group])
                .map((r) => r['id'] as String)
                .toList();
      for (final entryId in touched) {
        _requireUnmatched(entryId);
        if (_isImported(entryId))
          throw StateError(
            'A bank-owned transfer side cannot be deleted locally.',
          );
        _historyTouch(entryId);
      }
      if (group == null) {
        db.execute('DELETE FROM ledger WHERE id = ?', [id]);
      } else {
        db.execute('DELETE FROM ledger WHERE transfer_group = ?', [group]);
      }
    });
    return null;
  }

  String _requireAccount(String id) {
    final rows = db.select('SELECT name FROM accounts WHERE id = ?', [id]);
    if (rows.isEmpty) throw ArgumentError('Choose an existing account.');
    return rows.first['name'] as String;
  }

  void _amount(int amount, {bool allowZero = false}) {
    if ((!allowZero && amount == 0) ||
        amount < -maxMoneyMinor ||
        amount > maxMoneyMinor) {
      throw ArgumentError(
        'Enter a valid ${allowZero ? '' : 'nonzero '}amount.',
      );
    }
  }

  String _text(String input, String label, int max, {bool allowEmpty = false}) {
    final value = input.trim();
    if ((!allowEmpty && value.isEmpty) ||
        value.length > max ||
        value.contains('\u0000')) {
      throw ArgumentError(
        '$label ${allowEmpty ? 'must be at most ' : 'must have 1–'}$max characters.',
      );
    }
    return value;
  }

  void _validateDate(DateTime date) {
    if (date.year < 1900 ||
        calendarDate(date).isAfter(calendarDate(DateTime.now()))) {
      throw ArgumentError('Choose a date between 01/01/1900 and today.');
    }
  }

  String _date(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Null _seedDemo(DateTime now) {
    _atomic(() {
      if ((db.select('SELECT COUNT(*) AS n FROM accounts').first['n'] as int) !=
          0) {
        return;
      }
      db.execute('''
        INSERT INTO accounts (id, name, institution, kind, currency, opening_minor) VALUES
          ('sample-checking', 'Everyday checking', 'Sample bank', 'checking', 'USD', 452000),
          ('sample-savings', 'Rainy day fund', 'Sample bank', 'savings', 'USD', 840000),
          ('sample-card', 'Everyday card', 'Sample card', 'creditCard', 'USD', -68350)
      ''');
      final today = calendarDate(now);
      var sequence = 0;
      void entry(
        int daysAgo,
        String account,
        String payee,
        String category,
        FlowKind kind,
        int amount, {
        bool pending = false,
      }) {
        _insertEntry(
          id: 'sample-${(++sequence).toString().padLeft(4, '0')}',
          accountId: account,
          date: DateTime(today.year, today.month, today.day - daysAgo),
          payee: payee,
          category: category,
          kind: kind,
          amount: amount,
          pending: pending,
        );
      }

      for (var cycle = 0; cycle < 3; cycle++) {
        final ago = cycle * 30;
        entry(
          ago,
          'sample-checking',
          'Northstar Studio',
          'Salary',
          FlowKind.income,
          286500,
        );
        entry(
          ago + 2,
          'sample-card',
          'Neighborhood Market',
          'Groceries',
          FlowKind.expense,
          -8245,
        );
        entry(
          ago + 3,
          'sample-checking',
          'Oak Street Apartments',
          'Housing',
          FlowKind.expense,
          -145000,
        );
        entry(
          ago + 5,
          'sample-card',
          'Corner Coffee',
          'Food & drink',
          FlowKind.expense,
          -1650,
        );
        entry(
          ago + 7,
          'sample-checking',
          'City Utilities',
          'Utilities',
          FlowKind.expense,
          -12480,
        );
        entry(
          ago + 9,
          'sample-card',
          'Weekend dinner',
          'Food & drink',
          FlowKind.expense,
          -6800,
        );
        entry(
          ago + 11,
          'sample-card',
          'Metro Transit',
          'Transport',
          FlowKind.expense,
          -4250,
        );
        entry(
          ago + 14,
          'sample-checking',
          'Northstar Studio',
          'Salary',
          FlowKind.income,
          286500,
        );
        entry(
          ago + 16,
          'sample-card',
          'Neighborhood Market',
          'Groceries',
          FlowKind.expense,
          -10632,
        );
        entry(
          ago + 19,
          'sample-card',
          'Bookshop',
          'Shopping',
          FlowKind.expense,
          -3495,
        );
        entry(
          ago + 22,
          'sample-checking',
          'Freelance project',
          'Freelance',
          FlowKind.income,
          45000,
        );
        entry(
          ago + 25,
          'sample-card',
          'Music membership',
          'Subscriptions',
          FlowKind.expense,
          -1099,
        );
        entry(
          ago + 27,
          'sample-card',
          'Outdoor supplies',
          'Shopping',
          FlowKind.expense,
          -7400,
        );
      }
      entry(
        1,
        'sample-card',
        'Outdoor supplies · refund',
        'Shopping',
        FlowKind.expense,
        2400,
      );
      entry(
        0,
        'sample-card',
        'Neighborhood Market',
        'Groceries',
        FlowKind.expense,
        -4630,
        pending: true,
      );
      final transferDate = DateTime(today.year, today.month, today.day - 1);
      _insertEntry(
        id: 'sample-transfer-out',
        accountId: 'sample-checking',
        date: transferDate,
        payee: 'To Rainy day fund',
        category: 'Transfer',
        kind: FlowKind.transfer,
        amount: -40000,
        transferGroup: 'sample-transfer',
      );
      _insertEntry(
        id: 'sample-transfer-in',
        accountId: 'sample-savings',
        date: transferDate,
        payee: 'From Everyday checking',
        category: 'Transfer',
        kind: FlowKind.transfer,
        amount: 40000,
        transferGroup: 'sample-transfer',
      );
    });
    return null;
  }
}
