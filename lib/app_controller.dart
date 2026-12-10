import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'data/finance_repository.dart';
import 'domain/models.dart';
import 'domain/tax_models.dart';
import 'domain/bank_models.dart';
import 'domain/budget_models.dart';
import 'domain/bank_connection_preview.dart';
import 'domain/bank_connection_review.dart';
import 'domain/bank_import_duplicate_review.dart';
import 'domain/bank_connection_diagnostics.dart';
import 'domain/csv_models.dart';
import 'domain/schedule_models.dart';
import 'domain/category_rule_models.dart';
import 'domain/integrity_models.dart';
import 'domain/insight_models.dart';
import 'domain/ofx_models.dart';
import 'domain/csv_profile.dart';
import 'banking/bank_backend.dart';
import 'banking/managed_bank_service.dart';
import 'security/database_keys.dart';
import 'security/secure_vault.dart';
import 'security/portable_backup.dart';
import 'security/automatic_backup.dart';
import 'workspace_recovery.dart';

/// Coordinates views without letting old asynchronous queries overwrite a
/// newer filter, database choice or transaction edit.
class AppController extends ChangeNotifier {
  AppController._(
    this._directory,
    this._repository,
    this._isDemo,
    this._clock,
    this._vault,
    ManagedBankService? localBankService,
  ) : _localBankService =
          localBankService ??
          ManagedBankService(
            vault: _vault,
            directory: p.join(_directory, 'bank-connector'),
          );

  final String _directory;
  FinanceRepository _repository;
  bool _isDemo;
  String? _recoveredWorkspaceId;
  String? _recoveredOrigin;
  final DateTime Function() _clock;
  final SecureVault _vault;
  final ManagedBankService _localBankService;
  bool get usesLocalBankService => _backendConfig?['managed'] == true;
  Future<bool> get hasLocalBankSetup => _localBankService.configured;
  BankBackend? _backend;
  Map<String, dynamic>? _backendConfig;
  String? _pendingBankSession;
  BankConnectionPreview? _bankPreview;
  ({
    BankConnectionPreview preview,
    Set<String> keys,
    String signature,
    BankImportDuplicateReview review,
  })?
  _bankImportReview;
  List<String> _recoverableBankIds = [];
  List<BankConnectionReview> _connectionReview = [];
  List<BankSyncState> _bankStates = [];
  Map<String, String> _bankNames = {};
  Set<String> _authorizedBankIds = {};
  Map<String, String> get authorizedBankConnections => _isDemo
      ? const {}
      : Map.unmodifiable({
          for (final id in _authorizedBankIds) id: bankConnectionName(id),
        });
  List<BankSyncState> get bankConnections =>
      List.unmodifiable(_bankStates.where((state) => state.enabled));
  bool isBankConnectionExcluded(String id) =>
      _bankStates.any((state) => state.connectionId == id && state.excluded);
  String bankConnectionName(String id) =>
      _bankNames[id] ?? 'Saved bank connection';
  Future<Object?>? _bankOperation;
  Future<void>? _writeOperation;
  bool syncing = false;
  String? bankSyncError;
  List<String> syncWarnings = [];
  bool get backendConfigured => _backend != null;
  String? get backendUrl => _backend?.endpoint.toString();
  bool get databaseEncrypted => true;
  bool get bankLinked => !_isDemo && _bankStates.any((s) => s.enabled);
  bool isBankAccountSelectionPending(String id) =>
      _bankPreview?.connectionId == id;
  bool get hasPendingBankConnection =>
      !_isDemo &&
      (_pendingBankSession != null ||
          _recoverableBankIds.isNotEmpty ||
          _bankPreview != null);
  String? get bankEnvironment => _backendConfig?['environment'] as String?;
  DateTime? get lastBankSync {
    final enabled = _bankStates.where((s) => s.enabled).toList();
    if (enabled.isEmpty || enabled.any((s) => s.lastSuccessAt == null))
      return null;
    return enabled
        .map((s) => s.lastSuccessAt!)
        .reduce((a, b) => a.isBefore(b) ? a : b);
  }

  int _generation = 0;
  int _entriesGeneration = 0;
  DateTime? _lastRefreshDay;
  bool _disposed = false;
  bool _closed = false;
  Future<void>? _closeFuture;

  bool loading = false;
  bool saving = false;
  bool loadingMore = false;
  bool searching = false;
  String? error;
  ReportPeriod period = ReportPeriod.last30Days;
  String? accountId;
  String search = '';
  List<Account> accounts = const [];
  CashflowReport report = const CashflowReport();
  List<LedgerEntry> entries = const [];
  List<ScheduledItem> scheduledItems = const [];
  List<CategoryRule> categoryRules = const [];
  SpendingGoalsSummary? spendingGoals;
  bool spendingGoalsLoading = false;
  String? spendingGoalsError;
  int _spendingGoalsGeneration = 0;
  InsightsBundle? insights;
  bool insightsLoading = false;
  String? insightsError;
  String? balanceHistoryError;
  int _insightsGeneration = 0;
  bool _insightsRequested = false;
  int _insightsObservers = 0;
  AutomaticBackupService? _automaticBackupService;
  String? _automaticBackupWorkspace;
  String? automaticBackupError;
  bool hasMore = false;

  bool get isDemo => _isDemo;
  bool get isRecoveredWorkspace => _recoveredWorkspaceId != null;
  String get workspaceKind =>
      _recoveredOrigin ??
      (_isDemo
          ? 'sample'
          : bankEnvironment == 'sandbox'
          ? 'sandbox'
          : 'personal');
  NetWorthSummary get netWorth => NetWorthSummary.fromAccounts(accounts);
  DateTime get now => _clock();
  String get databasePath => _recoveredWorkspaceId != null
      ? recoveredWorkspacePath(_directory, _recoveredWorkspaceId!)
      : _pathFor(_directory, _isDemo, environment: bankEnvironment);
  AutomaticBackupService get automaticBackups {
    final path = databasePath;
    if (_automaticBackupService == null || _automaticBackupWorkspace != path) {
      final repository = _repository;
      final kind = workspaceKind;
      _automaticBackupWorkspace = path;
      _automaticBackupService = AutomaticBackupService(
        appDirectory: _directory,
        workspaceId: p.normalize(p.absolute(path)),
        workspaceKind: kind,
        vault: _vault,
        clock: _clock,
        exportBackup: (destination, passphrase) {
          if (_closed || !identical(repository, _repository))
            throw StateError('This workspace is no longer open.');
          return repository.exportPortableBackup(
            destination,
            passphrase,
            workspaceKind: kind,
          );
        },
        inspectBackup: FinanceRepository.inspectBackup,
      );
    }
    return _automaticBackupService!;
  }

  Future<void> checkAutomaticBackup() async {
    if (_closed) return;
    final repository = _repository;
    final result = await automaticBackups.runIfDue();
    if (!_closed && identical(repository, _repository)) {
      automaticBackupError = result.error;
      _notify();
    }
  }

  Future<void> _settleAutomaticBackups() async {
    await _automaticBackupService?.settle();
  }

  int get balanceMinor =>
      accounts.fold(0, (sum, account) => sum + account.balanceMinor);

  static String _pathFor(String directory, bool demo, {String? environment}) =>
      p.join(
        directory,
        demo
            ? 'sample.sqlite'
            : environment == 'sandbox'
            ? 'sandbox.sqlite'
            : 'personal.sqlite',
      );

  static Future<AppController> open({
    required String directory,
    bool? demo,
    DateTime? now,
    DateTime Function()? clock,
    SecureVault? vault,
    ManagedBankService? localBankService,
  }) async {
    if (now != null && clock != null) {
      throw ArgumentError('Provide either a fixed time or a clock, not both.');
    }
    final currentTime = clock ?? (now == null ? DateTime.now : () => now);
    await Directory(directory).create(recursive: true);
    final preferences = File(p.join(directory, 'preferences.json'));
    var sample = true;
    String? recoveredId;
    String? recoveredOrigin;
    if (demo != null) {
      sample = demo;
    } else if (await preferences.exists()) {
      if (await preferences.length() > 8192) {
        throw const FormatException(
          'The app settings file is too large to be valid. Your databases have not been changed.',
        );
      }
      final values = jsonDecode(await preferences.readAsString());
      if (values is! Map || values['sample'] is! bool) {
        throw const FormatException(
          'The app settings could not be read. Your databases have not been changed.',
        );
      }
      sample = values['sample'] as bool;
      if (values['recoveredWorkspace'] != null) {
        if (values['recoveredWorkspace'] is! String ||
            ![
              'sample',
              'sandbox',
              'personal',
            ].contains(values['recoveredOrigin'])) {
          throw const FormatException(
            'The recovered workspace settings cannot be read. No database was reset.',
          );
        }
        recoveredId = values['recoveredWorkspace'] as String;
        recoveredOrigin = values['recoveredOrigin'] as String;
        recoveredWorkspacePath(directory, recoveredId);
        sample = false;
      }
    } else if (await File(_pathFor(directory, false)).exists()) {
      sample = false;
    }
    final secureVault = vault ?? PlatformSecureVault();
    final savedBackend = recoveredId == null
        ? await secureVault.read(_backendSetting)
        : null;
    String? environment;
    if (savedBackend != null) {
      try {
        final settings = jsonDecode(savedBackend) as Map;
        environment = settings['environment'] as String;
        if (!['sandbox', 'production'].contains(environment))
          throw const FormatException();
      } catch (_) {
        throw const BankConnectionException(
          'The saved bank workspace settings cannot be read. No financial database was reset.',
        );
      }
    }
    final database = recoveredId == null
        ? _pathFor(directory, sample, environment: environment)
        : recoveredWorkspacePath(directory, recoveredId);
    if (recoveredId != null && !await File(database).exists()) {
      throw const FormatException(
        'The restored database is missing. Restore the backup again; no replacement was created.',
      );
    }
    final key = await DatabaseKeyManager(secureVault).keyForDatabase(
      database,
      databaseId:
          recoveredId ??
          (sample
              ? 'demo'
              : environment == 'sandbox'
              ? 'sandbox'
              : 'personal'),
    );
    late final FinanceRepository repository;
    try {
      repository = await FinanceRepository.open(database, encryptionKey: key);
    } finally {
      key.fillRange(0, key.length, 0);
    }
    try {
      if (sample) await repository.seedDemo(currentTime());
      final controller = AppController._(
        directory,
        repository,
        sample,
        currentTime,
        secureVault,
        localBankService,
      );
      controller._recoveredWorkspaceId = recoveredId;
      controller._recoveredOrigin = recoveredOrigin;
      if (recoveredId == null) await controller._restoreBackend();
      await controller.refresh(captureSnapshot: true);
      return controller;
    } catch (_) {
      await repository.close();
      rethrow;
    }
  }

  String accountName(String id) {
    for (final account in accounts) {
      if (account.id == id) return account.name;
    }
    return 'Unknown account';
  }

  void _notify() {
    if (!_disposed && !_closed) notifyListeners();
  }

  void clearError() {
    error = null;
    _notify();
  }

  Future<void> refresh({bool captureSnapshot = false}) async {
    if (_closed) return;
    final generation = ++_generation;
    final entryGeneration = ++_entriesGeneration;
    final refreshDay = calendarDate(now);
    final filterAccount = accountId, filterSearch = search;
    final repository = _repository;
    searching = false;
    loading = true;
    loadingMore = false;
    error = null;
    if (_insightsRequested) {
      ++_insightsGeneration;
      insights = null;
      insightsLoading = true;
      insightsError = null;
    }
    _notify();
    final range = DateRange.forPeriod(period, now);
    try {
      // Financial maintenance belongs to the saved workspace, not the current
      // search/filter request. A newer view must not cancel its history/backup.
      if (captureSnapshot) {
        try {
          await repository.captureNetWorthSnapshot(now);
          if (!_closed && identical(repository, _repository))
            balanceHistoryError = null;
        } catch (exception) {
          if (!_closed && identical(repository, _repository)) {
            balanceHistoryError =
                'Balance history could not be saved: ${_message(exception)}';
          }
        }
        if (!_closed && identical(repository, _repository))
          await checkAutomaticBackup();
      }
      if (_closed ||
          generation != _generation ||
          !identical(repository, _repository))
        return;
      final results = await Future.wait<Object>([
        repository.getAccounts(),
        repository.report(range, accountId: filterAccount),
        repository.transactions(
          range,
          accountId: filterAccount,
          search: filterSearch,
        ),
        repository.getBankSyncStates(),
        repository.listScheduledItems(),
        repository.listCategoryRules(),
      ]);
      if (_closed || generation != _generation) return;
      accounts = List.unmodifiable(results[0] as List<Account>);
      report = results[1] as CashflowReport;
      _lastRefreshDay = refreshDay;
      if (entryGeneration == _entriesGeneration) {
        final page = results[2] as LedgerPage;
        entries = List.unmodifiable(page.entries);
        hasMore = page.hasMore;
      }
      _bankStates = List.unmodifiable(results[3] as List<BankSyncState>);
      scheduledItems = List.unmodifiable(results[4] as List<ScheduledItem>);
      categoryRules = List.unmodifiable(results[5] as List<CategoryRule>);
      // Goals always use the whole current month across accounts. Search and
      // report-filter changes can reuse them until financial data or day changes.
      if (captureSnapshot ||
          spendingGoals == null ||
          spendingGoalsLoading ||
          calendarDate(spendingGoals!.throughDate) != calendarDate(now)) {
        await loadSpendingGoals();
      }
      if (!_closed && generation == _generation && _insightsRequested) {
        await loadInsights();
      }
    } catch (exception) {
      if (!_closed && generation == _generation) {
        error = _message(exception);
        // Never present a previous filter's figures as the failed query's data.
        report = const CashflowReport();
        _lastRefreshDay = null;
        if (entryGeneration == _entriesGeneration) {
          entries = const [];
          hasMore = false;
        }
        insights = null;
        insightsLoading = false;
        insightsError = _message(exception);
        ++_spendingGoalsGeneration;
        spendingGoals = null;
        spendingGoalsLoading = false;
        spendingGoalsError = _message(exception);
      }
    } finally {
      if (!_closed && generation == _generation) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> setPeriod(ReportPeriod value) async {
    if (period == value) return;
    period = value;
    await refresh();
  }

  Future<void> setAccount(String? value) async {
    if (accountId == value) return;
    accountId = value;
    await refresh();
  }

  bool _currentEntriesRequest(
    int view,
    int query,
    FinanceRepository repository,
  ) =>
      !_closed &&
      view == _generation &&
      query == _entriesGeneration &&
      identical(repository, _repository);

  Future<void> setSearch(String value) async {
    if (_closed || search == value.trim()) return;
    search = value.trim();
    // Date rollover can change report ranges and monthly goals. Keep the
    // ordinary full refresh for that boundary, not for each search keystroke.
    if (_lastRefreshDay != calendarDate(now)) {
      await refresh();
      return;
    }
    final view = _generation, query = ++_entriesGeneration;
    final repository = _repository;
    final range = DateRange.forPeriod(period, now);
    final filterAccount = accountId, filterSearch = search;
    searching = true;
    loadingMore = false;
    entries = const [];
    hasMore = false;
    error = null;
    _notify();
    try {
      final page = await repository.transactions(
        range,
        accountId: filterAccount,
        search: filterSearch,
      );
      if (!_currentEntriesRequest(view, query, repository)) return;
      entries = List.unmodifiable(page.entries);
      hasMore = page.hasMore;
    } catch (exception) {
      if (_currentEntriesRequest(view, query, repository)) {
        error = _message(exception);
        entries = const [];
        hasMore = false;
      }
    } finally {
      if (_currentEntriesRequest(view, query, repository)) {
        searching = false;
        _notify();
      }
    }
  }

  Future<void> loadMore() async {
    if (_closed || loading || searching || loadingMore || !hasMore) return;
    // A page offset belongs to one date window. Rebase after midnight rather
    // than appending a shifted window to yesterday's first page.
    if (_lastRefreshDay != calendarDate(now)) {
      await refresh();
      return;
    }
    final view = _generation, query = _entriesGeneration;
    final repository = _repository;
    loadingMore = true;
    _notify();
    try {
      final page = await repository.transactions(
        DateRange.forPeriod(period, now),
        accountId: accountId,
        search: search,
        offset: entries.length,
      );
      if (!_currentEntriesRequest(view, query, repository)) return;
      entries = List.unmodifiable([...entries, ...page.entries]);
      hasMore = page.hasMore;
    } catch (exception) {
      if (_currentEntriesRequest(view, query, repository))
        error = _message(exception);
    } finally {
      if (_currentEntriesRequest(view, query, repository)) {
        loadingMore = false;
        _notify();
      }
    }
  }

  Future<void> _mutate(Future<void> Function() operation) async {
    if (_closed) throw StateError('The database is closed.');
    if (saving) {
      throw StateError('A change is already being saved. Please wait.');
    }
    if (syncing)
      throw StateError(
        'Wait for the bank update to finish before changing records.',
      );
    saving = true;
    _notify();
    final future = Future<void>.sync(() async {
      await operation();
      if (!_closed) await refresh(captureSnapshot: true);
    });
    _writeOperation = future;
    try {
      await future;
    } finally {
      _writeOperation = null;
      saving = false;
      _notify();
    }
  }

  Future<void> addAccount({
    required String name,
    required String institution,
    required AccountKind kind,
    required int openingBalanceMinor,
  }) => _mutate(
    () => _repository.addAccount(
      name: name,
      institution: institution,
      kind: kind,
      openingBalanceMinor: openingBalanceMinor,
    ),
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
  }) => _mutate(
    () => _repository.addEntry(
      accountId: accountId,
      occurredOn: occurredOn,
      payee: payee,
      category: category,
      kind: kind,
      amountMinor: amountMinor,
      note: note,
      isPending: isPending,
    ),
  );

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
  }) => _mutate(
    () => _repository.updateEntry(
      id,
      accountId: accountId,
      occurredOn: occurredOn,
      payee: payee,
      category: category,
      kind: kind,
      amountMinor: amountMinor,
      note: note,
      isPending: isPending,
    ),
  );

  Future<void> addTransfer({
    required String fromAccountId,
    required String toAccountId,
    required DateTime occurredOn,
    required int amountMinor,
    String note = '',
  }) => _mutate(
    () => _repository.addTransfer(
      fromAccountId: fromAccountId,
      toAccountId: toAccountId,
      occurredOn: occurredOn,
      amountMinor: amountMinor,
      note: note,
    ),
  );

  Future<void> deleteEntry(String id) =>
      _mutate(() => _repository.deleteEntry(id));

  Future<T> _workspaceRead<T>(
    Future<T> Function(FinanceRepository) read,
  ) async {
    final repository = _repository;
    final result = await read(repository);
    if (_closed || !identical(repository, _repository)) {
      throw StateError(
        'The workspace changed. Reopen this view to use the current data.',
      );
    }
    return result;
  }

  Future<TaxProfile?> getTaxProfile(int year) =>
      _workspaceRead((repository) => repository.getTaxProfile(year));

  Future<TaxIncomeSummary> getTaxIncome(int year) =>
      _workspaceRead((repository) => repository.getTaxIncome(year));

  Future<void> saveTaxProfile(TaxProfile profile) {
    validateTaxProfile(profile);
    return _mutate(() => _repository.saveTaxProfile(profile));
  }

  Future<void> deleteTaxProfile(int year) =>
      _mutate(() => _repository.deleteTaxProfile(year));

  Future<void> loadSpendingGoals() async {
    if (_closed) return;
    final request = ++_spendingGoalsGeneration;
    final generation = _generation;
    spendingGoalsLoading = true;
    spendingGoalsError = null;
    _notify();
    try {
      final result = await _workspaceRead(
        (repository) => repository.loadSpendingGoals(now),
      );
      if (!_closed &&
          request == _spendingGoalsGeneration &&
          generation == _generation) {
        spendingGoals = result;
      }
    } catch (exception) {
      if (!_closed &&
          request == _spendingGoalsGeneration &&
          generation == _generation) {
        spendingGoals = null;
        spendingGoalsError = _message(exception);
      }
    } finally {
      if (!_closed && request == _spendingGoalsGeneration) {
        spendingGoalsLoading = false;
        _notify();
      }
    }
  }

  Future<void> saveSpendingGoal(String category, int limitMinor) => _mutate(
    () => _repository.saveSpendingGoal(
      category: category,
      limitMinor: limitMinor,
    ),
  );

  Future<void> deleteSpendingGoal(String category) =>
      _mutate(() => _repository.deleteSpendingGoal(category));

  void retainInsights() {
    ++_insightsObservers;
    _insightsRequested = true;
  }

  void releaseInsights() {
    if (_insightsObservers > 0) --_insightsObservers;
    if (_insightsObservers == 0) {
      _insightsRequested = false;
      ++_insightsGeneration;
      insightsLoading = false;
    }
  }

  Future<void> loadInsights() async {
    if (_closed) return;
    final request = ++_insightsGeneration;
    final generation = _generation;
    insightsLoading = true;
    insightsError = null;
    insights = null;
    _notify();
    try {
      final result = await _workspaceRead(
        (repository) => repository.loadInsights(
          DateRange.forPeriod(period, now),
          now: now,
          accountId: accountId,
        ),
      );
      if (!_closed &&
          request == _insightsGeneration &&
          generation == _generation)
        insights = result;
    } catch (exception) {
      if (!_closed &&
          request == _insightsGeneration &&
          generation == _generation)
        insightsError = _message(exception);
    } finally {
      if (!_closed && request == _insightsGeneration) {
        insightsLoading = false;
        _notify();
      }
    }
  }

  Future<InsightDetailPage> insightTransactions({
    required InsightDimension dimension,
    required String value,
    required DateRange range,
    required String? accountId,
    int offset = 0,
  }) => _workspaceRead(
    (repository) => repository.insightTransactions(
      range,
      dimension: dimension,
      value: value,
      accountId: accountId,
      offset: offset,
    ),
  );

  Future<ReconciliationPreview> previewReconciliation({
    required String accountId,
    required DateTime startOn,
    required DateTime asOf,
    required int openingBalanceMinor,
    required int statementBalanceMinor,
  }) => _workspaceRead(
    (repository) => repository.previewReconciliation(
      accountId: accountId,
      startOn: startOn,
      asOf: asOf,
      openingBalanceMinor: openingBalanceMinor,
      statementBalanceMinor: statementBalanceMinor,
    ),
  );
  Future<void> saveReconciliation(String previewId, {String note = ''}) =>
      _mutate(() async {
        await _repository.saveReconciliation(previewId, note: note);
      });
  Future<List<SavedReconciliation>> listReconciliations({
    String? accountId,
    int offset = 0,
  }) => _workspaceRead(
    (repository) =>
        repository.listReconciliations(accountId: accountId, offset: offset),
  );
  Future<List<TransferCandidate>> transferCandidates(String entryId) =>
      _workspaceRead((repository) => repository.transferCandidates(entryId));
  Future<TransferMatchPreview> previewTransferMatch(
    String firstId,
    String secondId,
  ) => _workspaceRead(
    (repository) => repository.previewTransferMatch(firstId, secondId),
  );
  Future<void> confirmTransferMatch(String previewId) => _mutate(() async {
    await _repository.confirmTransferMatch(previewId);
  });
  Future<List<MatchedTransfer>> listTransferMatches({int offset = 0}) =>
      _workspaceRead(
        (repository) => repository.listTransferMatches(offset: offset),
      );
  Future<void> unmatchTransfer(String id) =>
      _mutate(() => _repository.unmatchTransfer(id));
  Future<TransactionSplitDetail> getTransactionSplits(String id) =>
      _workspaceRead((repository) => repository.getTransactionSplits(id));
  Future<void> setTransactionSplits(String id, List<TransactionSplit> splits) =>
      _mutate(() => _repository.setTransactionSplits(id, splits));
  Future<void> clearTransactionSplits(String id) =>
      _mutate(() => _repository.clearTransactionSplits(id));
  Future<List<ChangeHistoryEntry>> listChangeHistory({int offset = 0}) =>
      _workspaceRead(
        (repository) => repository.listChangeHistory(offset: offset),
      );
  Future<int> undoChange(String id) async {
    late int count;
    await _mutate(() async {
      count = await _repository.undoChange(id);
    });
    return count;
  }

  Future<LedgerPage> integrityTransactions({
    String? accountId,
    String search = '',
    int offset = 0,
  }) => _workspaceRead(
    (repository) => repository.transactions(
      DateRange(),
      accountId: accountId,
      search: search,
      offset: offset,
    ),
  );

  Future<void> updateAccountBalance(String id, int balanceMinor) =>
      _mutate(() => _repository.updateAccountBalance(id, balanceMinor));

  Future<void> saveScheduledItem(ScheduledItem item) => _mutate(() async {
    await _repository.saveScheduledItem(item);
  });
  Future<void> deleteScheduledItem(String id) =>
      _mutate(() => _repository.deleteScheduledItem(id));
  Future<void> skipScheduledOccurrence(String id, DateTime date) =>
      _mutate(() => _repository.skipScheduledOccurrence(id, date));
  Future<void> restoreSkippedOccurrence(String id, DateTime date) =>
      _mutate(() => _repository.restoreSkippedOccurrence(id, date));

  Future<void> saveCategoryRule(CategoryRule rule) => _mutate(() async {
    await _repository.saveCategoryRule(rule);
  });
  Future<void> deleteCategoryRule(String id) =>
      _mutate(() => _repository.deleteCategoryRule(id));
  Future<void> reorderCategoryRules(List<String> ids) =>
      _mutate(() => _repository.reorderCategoryRules(ids));
  Future<void> allowCategoryRules(String entryId) =>
      _mutate(() => _repository.allowCategoryRules(entryId));
  Future<CategoryRulePreview> previewCategoryRules({
    bool currentFilters = false,
  }) => _repository.previewCategoryRules(
    range: currentFilters ? DateRange.forPeriod(period, now) : null,
    accountId: currentFilters ? accountId : null,
  );
  Future<int> commitCategoryRulePreview(
    String previewId, {
    required Set<String> entryIds,
  }) async {
    late int changed;
    await _mutate(() async {
      changed = await _repository.commitCategoryRulePreview(
        previewId,
        entryIds: entryIds,
      );
    });
    return changed;
  }

  Future<CsvDocument> inspectCsv(Uint8List bytes, {String delimiter = ','}) =>
      _repository.inspectCsv(bytes, delimiter: delimiter);
  Future<void> discardCsvDocument(String id) =>
      _repository.discardCsvDocument(id);
  Future<List<CsvMappingProfile>> listCsvProfiles() =>
      _workspaceRead((repository) => repository.listCsvProfiles());
  Future<void> saveCsvProfile(CsvMappingProfile profile) =>
      _mutate(() => _repository.saveCsvProfile(profile));
  Future<void> deleteCsvProfile(String id) =>
      _mutate(() => _repository.deleteCsvProfile(id));
  Future<OfxDocument> inspectOfx(Uint8List bytes) =>
      _workspaceRead((repository) => repository.inspectOfx(bytes));
  Future<void> discardOfxDocument(String id) =>
      _repository.discardOfxDocument(id);
  Future<OfxImportPreview> previewOfxImport(
    OfxDocument document, {
    required String statementId,
    required String accountId,
    Map<int, CsvRowClassification> classifications = const {},
  }) => _workspaceRead(
    (repository) => repository.previewOfxImport(
      document,
      statementId: statementId,
      accountId: accountId,
      classifications: classifications,
    ),
  );
  Future<CsvImportResult> commitOfxImport(
    String previewId, {
    required Set<int> selectedRows,
    Set<int> acceptedDuplicateRows = const {},
  }) async {
    late CsvImportResult result;
    await _mutate(() async {
      result = await _repository.commitOfxImport(
        previewId,
        selectedRows: selectedRows,
        acceptedDuplicateRows: acceptedDuplicateRows,
      );
    });
    return result;
  }

  Future<void> classifyOfxEntry(
    String id, {
    required FlowKind kind,
    required String category,
    String note = '',
  }) => _mutate(
    () => _repository.classifyOfxEntry(
      id,
      kind: kind,
      category: category,
      note: note,
    ),
  );
  Future<CsvImportPreview> previewCsvImport(
    CsvDocument document, {
    required String accountId,
    required CsvColumnMapping mapping,
    Map<int, CsvRowClassification> classifications = const {},
  }) => _repository.previewCsvImport(
    document,
    accountId: accountId,
    mapping: mapping,
    classifications: classifications,
  );
  Future<CsvImportResult> commitCsvImport(
    String previewId, {
    required Set<int> selectedRows,
    Set<int> acceptedDuplicateRows = const {},
  }) async {
    late CsvImportResult result;
    await _mutate(() async {
      result = await _repository.commitCsvImport(
        previewId,
        selectedRows: selectedRows,
        acceptedDuplicateRows: acceptedDuplicateRows,
      );
    });
    return result;
  }

  Future<Uint8List> exportCsv() => _repository.exportCsv(
    DateRange.forPeriod(period, now),
    accountId: accountId,
    search: search,
  );

  Future<void> classifyCsvEntry(
    String id, {
    required FlowKind kind,
    required String category,
    String note = '',
  }) => _mutate(
    () => _repository.classifyCsvEntry(
      id,
      kind: kind,
      category: category,
      note: note,
    ),
  );

  Future<Uint8List> exportBackup(String password) async {
    late Uint8List bytes;
    await _mutate(() async {
      final temporary = await Directory.systemTemp.createTemp(
        'lantern-export-',
      );
      final file = File(p.join(temporary.path, 'snapshot.lantern-backup'));
      try {
        await _repository.exportPortableBackup(
          file.path,
          password,
          workspaceKind: workspaceKind,
        );
        if (await file.length() > 64 * 1024 * 1024) {
          throw const FormatException(
            'This backup exceeds the 64 MB document-picker limit. No records were changed.',
          );
        }
        bytes = await file.readAsBytes();
      } finally {
        if (await file.exists()) await file.delete();
        if (await temporary.exists()) await temporary.delete();
      }
    });
    return bytes;
  }

  Future<PortableBackupInfo> restoreBackup(
    Uint8List bytes,
    String password,
  ) async {
    late RecoveredWorkspace restored;
    await _mutate(() async {
      restored = await withBackupFile(
        bytes,
        (source) => restoreWorkspace(
          directory: _directory,
          source: source,
          password: password,
          vault: _vault,
        ),
      );
      await _activateRecoveredWorkspace(restored);
    });
    return restored.info;
  }

  String? get recoveredWorkspaceId => _recoveredWorkspaceId;
  Future<List<StoredWorkspace>> getRecoveredWorkspaces() =>
      listRecoveredWorkspaces(_directory);
  Future<void> openRecoveredWorkspace(StoredWorkspace workspace) =>
      _mutate(() => _activateRecoveredWorkspace(workspace));

  Future<void> _activateRecoveredWorkspace(StoredWorkspace workspace) async {
    await _settleAutomaticBackups();
    final registered = await listRecoveredWorkspaces(_directory);
    if (!registered.any(
      (copy) =>
          copy.id == workspace.id &&
          copy.workspaceKind == workspace.workspaceKind &&
          copy.createdAt == workspace.createdAt,
    )) {
      throw const FormatException(
        'Choose a registered recovered workspace. No database was opened.',
      );
    }
    final path = recoveredWorkspacePath(_directory, workspace.id);
    if (!await File(path).exists())
      throw const FormatException(
        'The restored database is missing. Nothing was reset.',
      );
    final key = await DatabaseKeyManager(_vault)
        .keyForDatabase(path, databaseId: workspace.id);
    late FinanceRepository next;
    try {
      next = await FinanceRepository.open(path, encryptionKey: key);
    } finally {
      key.fillRange(0, key.length, 0);
    }
    try {
      if (_closed)
        throw StateError(
          'The app closed before the recovered copy could be selected. The original database is unchanged.',
        );
      await selectRecoveredWorkspace(_directory, workspace);
    } catch (_) {
      await next.close();
      rethrow;
    }
    final previous = _repository;
    _repository = next;
    _recoveredWorkspaceId = workspace.id;
    _recoveredOrigin = workspace.workspaceKind;
    _isDemo = false;
    _backend?.close();
    _backend = null;
    _backendConfig = null;
    _pendingBankSession = null;
    _bankPreview = null;
    _recoverableBankIds = [];
    _bankNames = {};
    _clearWorkspaceView();
    await previous.close();
  }

  void _clearWorkspaceView() {
    ++_generation;
    ++_entriesGeneration;
    _lastRefreshDay = null;
    searching = false;
    accountId = null;
    search = '';
    accounts = const [];
    entries = const [];
    scheduledItems = const [];
    categoryRules = const [];
    ++_spendingGoalsGeneration;
    spendingGoals = null;
    spendingGoalsLoading = false;
    spendingGoalsError = null;
    ++_insightsGeneration;
    insights = null;
    insightsLoading = false;
    insightsError = null;
    _automaticBackupService = null;
    balanceHistoryError = null;
    _automaticBackupWorkspace = null;
    automaticBackupError = null;
    report = const CashflowReport();
    hasMore = false;
    _bankStates = [];
    _authorizedBankIds = {};
    _connectionReview = [];
    _bankImportReview = null;
    bankSyncError = null;
    syncWarnings = [];
  }

  Future<void> switchDataMode(bool demo) async {
    if (demo == _isDemo && !isRecoveredWorkspace) return;
    await _mutate(() async {
      await _settleAutomaticBackups();
      final wasRecovered = isRecoveredWorkspace;
      final previousBackend = _backend;
      final previousConfig = _backendConfig;
      final previousSession = _pendingBankSession;
      final previousSyncError = bankSyncError;
      final previousWarnings = syncWarnings;
      var switched = false;
      try {
        if (wasRecovered) {
          await _restoreBackend();
          if (bankSyncError != null)
            throw BankConnectionException(bankSyncError!);
        }
        final path = _pathFor(_directory, demo, environment: bankEnvironment);
        final key = await DatabaseKeyManager(_vault).keyForDatabase(
          path,
          databaseId: demo
              ? 'demo'
              : bankEnvironment == 'sandbox'
              ? 'sandbox'
              : 'personal',
        );
        late final FinanceRepository next;
        try {
          next = await FinanceRepository.open(path, encryptionKey: key);
        } finally {
          key.fillRange(0, key.length, 0);
        }
        try {
          if (_closed) throw StateError('The database is closed.');
          if (demo) await next.seedDemo(now);
          await writeWorkspacePreferences(_directory, {'sample': demo});
          if (_closed) throw StateError('The database is closed.');
        } catch (_) {
          await next.close();
          rethrow;
        }
        ++_generation;
        final previous = _repository;
        _repository = next;
        _isDemo = demo;
        _recoveredWorkspaceId = null;
        _recoveredOrigin = null;
        _clearWorkspaceView();
        switched = true;
        // New connection is already usable; keep it even if closing the old one
        // reports an error. Neither database is deleted on a mode switch.
        await previous.close();
        // Opening in Sample mode intentionally does not launch the connector.
        // Start it when entering personal data and refresh its ephemeral port.
        if (!demo && usesLocalBankService) {
          _backend?.close();
          _backend = null;
          await _restoreBackend();
        }
      } finally {
        if (wasRecovered && !switched) {
          if (_backend != previousBackend) _backend?.close();
          _backend = previousBackend;
          _backendConfig = previousConfig;
          _pendingBankSession = previousSession;
          bankSyncError = previousSyncError;
          syncWarnings = previousWarnings;
        }
      }
    });
  }

  Future<void> classifyImportedEntry(
    String id, {
    required FlowKind kind,
    required String category,
    required String note,
  }) => _mutate(
    () => _repository.classifyImportedEntry(
      id,
      kind: kind,
      category: category,
      note: note,
    ),
  );

  static const _backendSetting = 'cashflow.bank_backend.v1';

  Future<void> _restoreBackend() async {
    final saved = await _vault.read(_backendSetting);
    if (saved == null) return;
    try {
      final values = jsonDecode(saved) as Map<String, dynamic>;
      if (!['sandbox', 'production'].contains(values['environment'])) {
        throw const FormatException('Invalid bank workspace.');
      }
      _backendConfig = values;
      if (values['managed'] == true && !_isDemo) {
        final endpoint = await _localBankService.start();
        if (endpoint.environment != values['environment'] ||
            endpoint.instanceId != values['instanceId'] ||
            endpoint.pairingKey != values['pairingKey']) {
          throw const BankConnectionException(
            'The local connector identity changed. Existing bank history was kept separate.',
          );
        }
        final updated = {...values, 'url': endpoint.url};
        await runVaultTransaction(_vault, (scoped) async {
          if (await scoped.read(_backendSetting) != saved) {
            throw const BankConnectionException(
              'Bank settings changed in another Lantern window. Restart to load them.',
            );
          }
          await scoped.write(_backendSetting, jsonEncode(updated));
        });
        values['url'] = endpoint.url;
      }
      _backend = BankBackend(
        values['url'] as String,
        values['pairingKey'] as String,
      );
      _backendConfig = values;
      _pendingBankSession = values['pendingSession'] as String?;
      if (values['environment'] == 'sandbox')
        syncWarnings = [
          'Sandbox connection: simulated bank data, not your real accounts.',
        ];
    } catch (_) {
      _backend?.close();
      _backend = null;
      if (!usesLocalBankService) _backendConfig = null;
      _pendingBankSession = _backendConfig?['pendingSession'] as String?;
      bankSyncError = usesLocalBankService
          ? 'Lantern could not start its local bank connector. Your saved bank connections and transactions were kept. Retry the connector from Bank sync.'
          : 'The saved connector settings cannot be read. Review Advanced connector settings. Your financial records are unchanged.';
    }
  }

  void _requirePersonal() {
    if (_closed) throw StateError('The database is closed.');
    if (_isDemo)
      throw const BankConnectionException(
        'Switch to your personal workspace before connecting banks.',
      );
    if (isRecoveredWorkspace) {
      throw const BankConnectionException(
        'This restored workspace is offline. Return to the main workspace to connect banks.',
      );
    }
    if (saving)
      throw const BankConnectionException(
        'Wait for the current save to finish.',
      );
  }

  Future<T> _runBank<T>(Future<T> Function() operation) async {
    _requirePersonal();
    if (syncing)
      throw const BankConnectionException(
        'A bank operation is already running.',
      );
    syncing = true;
    bankSyncError = null;
    _notify();
    final future = Future<T>.sync(operation);
    _bankOperation = future;
    try {
      return await future;
    } catch (exception) {
      bankSyncError = exception is BankConnectionException
          ? exception.message
          : exception is SecureStorageException
          ? exception.toString()
          : 'The bank operation could not complete. Your saved records have not been reset.';
      rethrow;
    } finally {
      syncing = false;
      _bankOperation = null;
      _notify();
    }
  }

  Future<void> configureBankBackend(String url, String pairingKey) =>
      _runBank(() => _configureBankBackend(url, pairingKey));

  Future<void> configureLocalBank({
    required String clientId,
    required String secret,
  }) => _runBank(() async {
    if (_backendConfig != null && !usesLocalBankService) {
      throw const BankConnectionException(
        'An existing connector is already configured. Keep using it to preserve its bank connections.',
      );
    }
    await _localBankService.configure(clientId: clientId, secret: secret);
    final endpoint = await _localBankService.start();
    _requirePersonal();
    await _configureBankBackend(
      endpoint.url,
      endpoint.pairingKey,
      managed: true,
    );
  });

  Future<void> retryLocalBank() => _runBank(() async {
    if (_backendConfig != null && !usesLocalBankService) {
      throw const BankConnectionException(
        'Keep using the connector already associated with this workspace.',
      );
    }
    final endpoint = await _localBankService.start();
    _requirePersonal();
    await _configureBankBackend(
      endpoint.url,
      endpoint.pairingKey,
      managed: true,
    );
  });

  Future<void> _configureBankBackend(
    String url,
    String pairingKey, {
    bool managed = false,
  }) async {
    final next = BankBackend(url, pairingKey.trim());
    FinanceRepository? stagedRepository;
    FinanceRepository? previousRepository;
    try {
      final environment = await next.check();
      final instanceId = next.instanceId!;
      _requirePersonal();
      final sameBackend =
          ((managed && usesLocalBankService) ||
              next.endpoint.toString() == _backendConfig?['url']) &&
          instanceId == _backendConfig?['instanceId'] &&
          environment == _backendConfig?['environment'];
      if (!sameBackend &&
          (_pendingBankSession != null || _bankPreview != null)) {
        throw const BankConnectionException(
          'Complete or cancel the pending authorization before changing the service address, identity or environment.',
          code: 'BACKEND_AUTHORIZATION_PENDING',
        );
      }
      // Preflight may recover an already-authorized remote connection, but does
      // not start a new Link session. Failure must preserve local settings.
      final labels = await next.connectionLabels();
      final checkedEnvironment = await next.check();
      if (checkedEnvironment != environment || next.instanceId != instanceId) {
        throw const BankConnectionException(
          'The private service changed during setup. No settings were saved. Check the service and try again.',
          code: 'BACKEND_IDENTITY_CHANGED',
        );
      }
      _requirePersonal();
      final targetPath = _pathFor(_directory, false, environment: environment);
      if (targetPath != databasePath) {
        final key = await DatabaseKeyManager(_vault).keyForDatabase(
          targetPath,
          databaseId: environment == 'sandbox' ? 'sandbox' : 'personal',
        );
        try {
          stagedRepository = await FinanceRepository.open(
            targetPath,
            encryptionKey: key,
          );
        } finally {
          key.fillRange(0, key.length, 0);
        }
      }
      final target = stagedRepository ?? _repository;
      final hasImportedHistory = (await target.getAccounts()).any(
        (a) => a.isLinked,
      );
      final known = (await target.getBankSyncStates())
          .where((state) => state.enabled)
          .map((state) => state.connectionId)
          .toSet();
      final bindingKey = 'cashflow.bank_workspace.v1.$environment';
      final binding = await _vault.read(bindingKey);
      if (hasImportedHistory && binding != instanceId) {
        throw const BankConnectionException(
          'This workspace already has history from a different private backend. Reuse the original backend so duplicate account history cannot be mixed in.',
          code: 'BACKEND_WORKSPACE_MISMATCH',
        );
      }
      if (stagedRepository != null) await _settleAutomaticBackups();
      _requirePersonal();
      final settings = <String, dynamic>{
        if (managed) 'managed': true,
        'url': next.endpoint.toString(),
        'pairingKey': pairingKey.trim(),
        'environment': environment,
        'instanceId': instanceId,
        if (sameBackend && _pendingBankSession != null)
          'pendingSession': _pendingBankSession,
      };
      await _commitBackendSettings(
        bindingKey: bindingKey,
        instanceId: instanceId,
        expectedBinding: binding,
        settings: settings,
        onCommitted: () {
          // No awaits between the final lifecycle check and adopting all state.
          // close() therefore cannot leave a persisted new service orphaned.
          if (stagedRepository != null) {
            previousRepository = _repository;
            _repository = stagedRepository!;
            stagedRepository = null;
            _clearWorkspaceView();
          }
          _backend?.close();
          _backend = next;
          _backendConfig = settings;
          _pendingBankSession = settings['pendingSession'];
          _bankPreview = null;
          _bankNames = {..._bankNames, ...labels};
          _authorizedBankIds = labels.keys.toSet();
          _recoverableBankIds = labels.keys
              .where((id) => !known.contains(id))
              .toList();
          syncWarnings = {
            if (environment == 'sandbox') 'Sandbox connection: simulated bank data, not your real accounts.',
            ...next.connectionWarnings,
          }.toList();
        },
      );
      // The save has committed. Cleanup/view errors must not claim that the old
      // settings are still active or prompt the user to repeat authorization.
      try {
        await previousRepository?.close();
      } catch (_) {
        syncWarnings = [
          ...syncWarnings,
          'Service settings were saved, but the previous workspace could not close cleanly. Restart Lantern before continuing.',
        ];
      }
      await refresh(captureSnapshot: true);
    } catch (_) {
      await stagedRepository?.close();
      if (_backend != next) next.close();
      rethrow;
    }
  }

  Future<void> _commitBackendSettings({
    required String bindingKey,
    required String instanceId,
    required String? expectedBinding,
    required Map<String, dynamic> settings,
    required void Function() onCommitted,
  }) => runVaultTransaction(_vault, (scopedVault) async {
    final previous = <String, String?>{
      bindingKey: await scopedVault.read(bindingKey),
      _backendSetting: await scopedVault.read(_backendSetting),
    };
    if (previous[bindingKey] != expectedBinding ||
        !_matchesSavedBackend(previous[_backendSetting])) {
      throw const BankConnectionException(
        'Bank settings changed in another Lantern window. Restart this window to load the saved connection before changing it.',
        code: 'BACKEND_SETTINGS_CHANGED',
      );
    }
    final desired = <String, String>{
      bindingKey: instanceId,
      _backendSetting: jsonEncode(settings),
    };
    final attempted = <String>[];
    try {
      for (final entry in desired.entries) {
        if (entry.value == previous[entry.key]) continue;
        attempted.add(entry.key); // A failed write may still have persisted.
        await scopedVault.write(entry.key, entry.value);
      }
      for (final entry in desired.entries) {
        if (await scopedVault.read(entry.key) != entry.value) {
          throw const SecureStorageException();
        }
      }
      _requirePersonal();
      onCommitted();
    } catch (_) {
      var restored = true;
      for (final key in attempted.reversed) {
        try {
          final current = await scopedVault.read(key);
          if (current == previous[key]) continue;
          if (current != desired[key]) {
            // Never overwrite a different setting written by another process.
            restored = false;
            continue;
          }
          final old = previous[key];
          if (old == null) {
            await scopedVault.delete(key);
          } else {
            await scopedVault.write(key, old);
          }
        } catch (_) {
          restored = false;
        }
      }
      for (final entry in previous.entries) {
        try {
          if (await scopedVault.read(entry.key) != entry.value)
            restored = false;
        } catch (_) {
          restored = false;
        }
      }
      if (!restored) {
        _backend?.close();
        _backend = null;
        throw const BankConnectionException(
          'Service settings could not be saved or fully restored in the device secure store. Bank sync is paused. Keep the existing secure-store files, unlock your device and resolve its storage problem before reconnecting. Your transaction records were not changed.',
          code: 'BACKEND_SETTINGS_RECOVERY_REQUIRED',
        );
      }
      rethrow;
    }
  });

  bool _matchesSavedBackend(String? saved) {
    if (saved == null) return _backendConfig == null;
    if (_backendConfig == null) return false;
    try {
      final decoded = jsonDecode(saved);
      return decoded is Map<String, dynamic> &&
          mapEquals(decoded, _backendConfig);
    } catch (_) {
      return false;
    }
  }

  Future<void> _persistBankSession(String? session) async {
    final config = _backendConfig!;
    final settings = {...config}..remove('pendingSession');
    if (session != null) settings['pendingSession'] = session;
    await _commitBackendSettings(
      bindingKey: 'cashflow.bank_workspace.v1.${config['environment']}',
      instanceId: config['instanceId'] as String,
      expectedBinding: config['instanceId'] as String,
      settings: settings,
      onCommitted: () {
        _backendConfig = settings;
        _pendingBankSession = session;
      },
    );
  }

  Future<void> _discoverConnections() async {
    if (_backend == null || _isDemo || _closed) return;
    await _verifyBackend();
    final labels = await _backend!.connectionLabels();
    final ids = labels.keys;
    _requirePersonal();
    _bankNames = {..._bankNames, ...labels};
    _authorizedBankIds = labels.keys.toSet();
    syncWarnings = {
      if (bankEnvironment == 'sandbox')
        'Sandbox connection: simulated bank data, not your real accounts.',
      ..._backend!.connectionWarnings,
    }.toList();
    final known = (await _repository.getBankSyncStates())
        .where((s) => s.enabled || s.excluded)
        .map((s) => s.connectionId)
        .toSet();
    _recoverableBankIds = ids.where((id) => !known.contains(id)).toList();
    _notify();
  }

  Future<List<BankConnectionReview>> reviewBankConnections() => _runBank(
    () async {
      if (_backend == null)
        throw const BankConnectionException('Set up bank sync first.');
      await _verifyBackend();
      final remote = await _backend!.reviewConnections();
      final local = {
        for (final state in await _repository.getStoredBankConnections())
          state.id: state,
      };
      _requirePersonal();
      final allIds = {...remote.map((row) => row.id), ...local.keys};
      final remoteById = {for (final row in remote) row.id: row};
      _authorizedBankIds = remoteById.keys.toSet();
      String institutionFor(String id) =>
          (remoteById[id]?.institution ??
                  local[id]?.institution ??
                  bankConnectionName(id))
              .trim()
              .toLowerCase();
      Set<String> namesFor(String id) => {
        ...?remoteById[id]?.accounts.map(
          (row) => row.name.trim().toLowerCase(),
        ),
        ...?local[id]?.accounts.map((row) => row.name.trim().toLowerCase()),
      }..remove('');
      _connectionReview = allIds.map((id) {
        final live = remoteById[id], saved = local[id];
        // Old releases did not save provider identity metadata. If a revoked
        // connection cannot refresh it, offer a manual comparison of matching
        // saved account names at the same named institution. Never auto-hide.
        final candidates = {
          ...?live?.duplicateConnectionIds,
          if (live == null || live.error != null)
            for (final other in allIds)
              if (other != id &&
                  institutionFor(id) != 'saved bank connection' &&
                  institutionFor(id) != 'connected bank' &&
                  institutionFor(id).isNotEmpty &&
                  institutionFor(id) == institutionFor(other) &&
                  namesFor(id).intersection(namesFor(other)).isNotEmpty)
                other,
        };
        return BankConnectionReview(
          id: id,
          institution:
              live?.institution ?? saved?.institution ?? bankConnectionName(id),
          accounts: live?.accounts ?? const [],
          savedAccounts: saved?.accounts ?? const [],
          enabled: saved?.enabled ?? false,
          authorizationPresent: live != null,
          excluded: saved?.excluded ?? false,
          lastSuccessAt: saved?.lastSuccessAt,
          duplicateConnectionIds: candidates.toList(),
          error:
              live?.error ??
              (live == null
                  ? 'This saved connection is unavailable in the connector. Its history remains on this device.'
                  : null),
        );
      }).toList();
      for (final row in remote) {
        _bankNames[row.id] = row.institution;
      }
      return List.unmodifiable(_connectionReview);
    },
  );

  Future<void> excludeDuplicateBank(String duplicateId, String keepId) =>
      _runBank(() async {
        final reviewed = _connectionReview.where(
          (row) => row.id == duplicateId,
        );
        if (reviewed.isEmpty ||
            !reviewed.single.duplicateConnectionIds.contains(keepId)) {
          throw const BankConnectionException(
            'Refresh and review the matching accounts before excluding a duplicate.',
          );
        }
        await _repository.excludeDuplicateBankConnection(
          duplicateId: duplicateId,
          keepId: keepId,
        );
        if (reviewed.single.savedAccounts.any((row) => row.id == accountId))
          accountId = null;
        _recoverableBankIds.remove(duplicateId);
        if (_bankPreview?.connectionId == duplicateId) _bankPreview = null;
        await refresh(captureSnapshot: true);
      });

  void _requireReviewedReplacement(String previousId, String replacementId) {
    final previous = _connectionReview.where((row) => row.id == previousId);
    final replacement = _connectionReview.where(
      (row) => row.id == replacementId,
    );
    if (previousId == replacementId ||
        previous.isEmpty ||
        replacement.isEmpty ||
        previous.single.excluded ||
        previous.single.savedAccounts.isEmpty ||
        !previous.single.duplicateConnectionIds.contains(replacementId) ||
        replacement.single.excluded ||
        replacement.single.savedAccounts.isNotEmpty) {
      throw const BankConnectionException(
        'Refresh Manage bank connections and review the old and replacement accounts first.',
      );
    }
  }

  Future<BankConnectionPreview> previewBankReplacement(
    String previousId,
    String replacementId,
  ) => _runBank(() async {
    _requireReviewedReplacement(previousId, replacementId);
    if (_backend == null)
      throw const BankConnectionException('Set up bank sync first.');
    await _verifyBackend();
    final preview = await _backend!.preview(replacementId);
    _requirePersonal();
    return preview;
  });

  Future<void> replaceBankConnection(
    String previousId,
    BankConnectionPreview preview,
    Set<String> accountKeys, {
    Map<String, AccountKind> accountKinds = const {},
  }) => _runBank(() async {
    _requireReviewedReplacement(previousId, preview.connectionId);
    if (_backend == null)
      throw const BankConnectionException('Set up bank sync first.');
    final allowed = preview.accounts
        .where((account) => account.currency == 'USD')
        .map((account) => account.accountKey)
        .toSet();
    if (accountKeys.isEmpty || !allowed.containsAll(accountKeys)) {
      throw const BankConnectionException(
        'Select at least one supported replacement account.',
      );
    }
    await _verifyBackend();
    // Fetch first, without enabling or importing the new Item locally. A
    // network failure cannot hide the old balances or leave two copies active.
    final batch = await _backend!.sync(
      BankSyncState(
        connectionId: preview.connectionId,
        enabled: true,
        selectedAccountKeys: Set.of(accountKeys),
        selectedAccountKinds: Map.of(accountKinds),
      ),
      now,
    );
    _requirePersonal();
    final ownsPending = _bankPreview?.connectionId == preview.connectionId;
    await _repository.replaceBankConnection(
      previousId: previousId,
      batch: batch,
      accountKeys: accountKeys,
      accountKinds: accountKinds,
    );
    _recoverableBankIds.remove(preview.connectionId);
    _recoverableBankIds.remove(previousId);
    if (_connectionReview.any(
      (row) =>
          row.id == previousId &&
          row.savedAccounts.any((saved) => saved.id == accountId),
    ))
      accountId = null;
    syncWarnings = {...syncWarnings, ...batch.warnings}.toList();
    try {
      if (ownsPending) {
        await _persistBankSession(null);
        _bankPreview = null;
      }
    } finally {
      if (!_closed) await refresh(captureSnapshot: true);
    }
  });

  Future<void> restoreExcludedBank(String id) => _runBank(() async {
    if (_backend == null)
      throw const BankConnectionException('Set up bank sync first.');
    await _verifyBackend();
    final remote = await _backend!.connections();
    _requirePersonal();
    await _repository.restoreExcludedBankConnection(
      id,
      resumeSync: remote.contains(id),
    );
    await refresh(captureSnapshot: true);
    await _discoverConnections();
  });

  Future<void> _verifyBackend() async {
    final environment = await _backend!.check();
    if (environment != _backendConfig?['environment'] ||
        _backend!.instanceId != _backendConfig?['instanceId']) {
      throw const BankConnectionException(
        'The backend identity or bank environment changed. Sync was stopped to protect this workspace from mixed account history.',
      );
    }
  }

  Future<Uri> beginBankLink() => _runBank(() async {
    final backend = _backend;
    if (backend == null)
      throw const BankConnectionException(
        'Configure your private bank backend first.',
      );
    if (_pendingBankSession != null) {
      throw const BankConnectionException(
        'Complete or cancel the existing authorization before starting another.',
      );
    }
    await _verifyBackend();
    final session = await backend.beginLink();
    _requirePersonal();
    await _persistBankSession(session.id);
    return session.url;
  });

  Future<Uri> beginBankReconnect(String connectionId) => _runBank(() async {
    if (_backend == null ||
        !(_bankStates.any(
              (s) => s.enabled && !s.excluded && s.connectionId == connectionId,
            ) ||
            _connectionReview.any(
              (s) => s.id == connectionId && !s.excluded,
            ))) {
      throw const BankConnectionException(
        'Choose an existing connected bank to repair.',
      );
    }
    if (_pendingBankSession != null)
      throw const BankConnectionException(
        'Complete or cancel the existing authorization first.',
      );
    await _verifyBackend();
    _bankPreview = null;
    final session = await _backend!.beginLink(reconnectId: connectionId);
    _requirePersonal();
    await _persistBankSession(session.id);
    return session.url;
  });

  Future<BankConnectionPreview?> completeBankLink() => _runBank(() async {
    if (_backend == null)
      throw const BankConnectionException(
        'Configure the private backend first.',
      );
    await _verifyBackend();
    if (_bankPreview != null) return _bankPreview;
    BankConnectionPreview? result;
    if (_pendingBankSession != null) {
      try {
        result = await _backend!.completeLink(_pendingBankSession!);
      } on BankConnectionException catch (error) {
        if (error.code != 'BANK_CONNECTION_REMOVED') rethrow;
        // A durable removal receipt proves this precise pending session belonged
        // to a removed Item, including after a lost DELETE reply or app restart.
        try {
          await _persistBankSession(null);
        } catch (_) {
          throw const BankConnectionException(
            'This bank was already disconnected, but unfinished setup could not be cleared from secure storage. Resolve the secure-storage problem and choose Cancel unfinished setup.',
            code: 'BANK_REMOVED_SETUP_CLEANUP_PENDING',
          );
        }
        _bankPreview = null;
        _bankImportReview = null;
        await _discoverConnections();
        throw const BankConnectionException(
          'This bank was already disconnected. Its unfinished setup has now been cleared; saved history and your other banks are unchanged.',
          code: 'BANK_CONNECTION_REMOVED',
        );
      }
    } else {
      await _discoverConnections();
      if (_recoverableBankIds.isNotEmpty)
        result = await _backend!.preview(_recoverableBankIds.first);
    }
    _requirePersonal();
    _bankPreview = result;
    if (result != null) _rememberAuthorizedBank(result);
    return result;
  });

  Future<List<BankStoredConnection>> _bankImportMatches(
    BankConnectionPreview preview,
    Set<String> accountKeys,
  ) async {
    final saved = await _repository.getStoredBankConnections();
    // Updating the selection of the very same already-imported Item is not a
    // new copy. An excluded Item still requires the explicit Restore workflow.
    if (saved.any(
      (row) =>
          row.id == preview.connectionId &&
          !row.excluded &&
          row.accounts.isNotEmpty,
    ))
      return const [];
    final selected = preview.accounts.where(
      (account) => accountKeys.contains(account.accountKey),
    );
    String normalize(String value) => value.trim().toLowerCase();
    bool named(String value) =>
        value.isNotEmpty &&
        value != 'connected bank' &&
        value != 'saved bank connection';
    return saved.where((row) {
      if (row.id == preview.connectionId || row.excluded) return false;
      if (preview.duplicateConnectionIds.contains(row.id) &&
          (row.enabled || row.accounts.isNotEmpty))
        return true;
      final institution = normalize(row.institution);
      if (!named(institution) || row.accounts.isEmpty) return false;
      final names =
          row.accounts.map((account) => normalize(account.name)).toSet()
            ..remove('');
      return selected.any(
        (account) =>
            normalize(account.institution) == institution &&
            names.contains(normalize(account.name)),
      );
    }).toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  String _bankImportSignature(List<BankStoredConnection> matches) => jsonEncode(
    matches
        .map(
          (row) => [
            row.id,
            row.institution,
            row.enabled,
            row.excluded,
            (row.accounts.map((account) => [account.id, account.name]).toList()
              ..sort((a, b) => a.first.compareTo(b.first))),
          ],
        )
        .toList(),
  );

  /// Returns a one-use, in-memory review for this preview and exact selection.
  /// Matching generic names only require human review; they never auto-exclude.
  Future<BankImportDuplicateReview?> reviewBankImport(
    Set<String> accountKeys,
  ) => _runBank(() async {
    _bankImportReview = null;
    final preview = _bankPreview;
    if (preview == null ||
        accountKeys.isEmpty ||
        !preview.accounts
            .map((a) => a.accountKey)
            .toSet()
            .containsAll(accountKeys)) {
      throw const BankConnectionException(
        'Load and select the authorized accounts first.',
      );
    }
    final matches = await _bankImportMatches(preview, accountKeys);
    _requirePersonal();
    if (matches.isEmpty) return null;
    final review = BankImportDuplicateReview(
      connectionId: preview.connectionId,
      matches: matches,
    );
    _bankImportReview = (
      preview: preview,
      keys: Set.unmodifiable(accountKeys),
      signature: _bankImportSignature(matches),
      review: review,
    );
    return review;
  });

  Future<void> confirmBankConnection(
    Set<String> accountKeys, {
    Map<String, AccountKind> accountKinds = const {},
    BankImportDuplicateReview? duplicateReview,
  }) => _runBank(() async {
    final preview = _bankPreview;
    if (preview == null || _backend == null)
      throw const BankConnectionException(
        'Load the authorized account list first.',
      );
    final allowed = preview.accounts
        .where((a) => a.currency == 'USD')
        .map((a) => a.accountKey)
        .toSet();
    if (accountKeys.isEmpty || !allowed.containsAll(accountKeys))
      throw const BankConnectionException(
        'Select at least one supported account.',
      );
    await _verifyBackend();
    final matches = await _bankImportMatches(preview, accountKeys);
    final binding = _bankImportReview;
    if (matches.isNotEmpty &&
        (binding == null ||
            !identical(duplicateReview, binding.review) ||
            !identical(preview, binding.preview) ||
            !setEquals(accountKeys, binding.keys) ||
            _bankImportSignature(matches) != binding.signature)) {
      throw const BankConnectionException(
        'These accounts may match saved bank accounts that still count in your totals, including disconnected banks. Review the matches and confirm they are separate accounts, or use Manage bank connections to replace the saved connection. Nothing new was imported.',
        code: 'DUPLICATE_REVIEW_REQUIRED',
      );
    }
    // An acknowledgment cannot become a persistent or reusable duplicate bypass.
    _bankImportReview = null;
    await _repository.saveBankConnectionSelection(
      preview.connectionId,
      accountKeys: accountKeys,
      accountKinds: accountKinds,
    );
    await _persistBankSession(null);
    _bankPreview = null;
    _recoverableBankIds.remove(preview.connectionId);
    try {
      await _syncConnection(
        await _repository.getBankSyncState(preview.connectionId),
      );
    } finally {
      if (!_closed) await refresh(captureSnapshot: true);
    }
  });

  Future<void> cancelBankConnection() => _runBank(() async {
    if (_pendingBankSession != null && _backend != null)
      await _backend!.cancelLink(_pendingBankSession!);
    if (_backendConfig != null) await _persistBankSession(null);
    _bankPreview = null;
    await _discoverConnections();
  });

  Future<void> _syncConnection(BankSyncState state) async {
    await _repository.recordBankSyncAttempt(state.connectionId, now);
    try {
      final batch = await _backend!.sync(state, now);
      _requirePersonal();
      await _repository.importBankSnapshot(batch);
      syncWarnings = {
        if (bankEnvironment == 'sandbox')
          'Sandbox connection: simulated bank data, not your real accounts.',
        ...syncWarnings,
        ...batch.warnings,
      }.toList();
    } catch (exception) {
      final message = exception is BankConnectionException
          ? exception.message
          : 'The bank update could not be saved. The previous successful sync remains available.';
      if (!_closed)
        await _repository.recordBankSyncFailure(state.connectionId, message);
      throw BankConnectionException(message);
    }
  }

  Future<void> syncBanks({bool force = false}) async {
    if (_closed ||
        _isDemo ||
        isRecoveredWorkspace ||
        _backend == null ||
        syncing ||
        saving)
      return;
    try {
      await _runBank(() async {
        await _discoverConnections();
        final states = await _repository.getBankSyncStates();
        final failures = <String>[];
        for (final state in states.where((s) => s.enabled)) {
          final elapsed = state.lastAttemptAt == null
              ? const Duration(days: 1)
              : now.difference(state.lastAttemptAt!);
          if (elapsed <
              (force
                  ? const Duration(seconds: 15)
                  : const Duration(minutes: 15)))
            continue;
          try {
            await _syncConnection(state);
          } on BankConnectionException catch (error) {
            failures.add(error.message);
          }
        }
        _requirePersonal();
        await refresh(captureSnapshot: true);
        if (failures.isNotEmpty)
          throw BankConnectionException(failures.toSet().join(' '));
      });
    } catch (_) {
      // Error is surfaced in bankSyncError, while offline local records remain.
    }
  }

  Future<void> refreshFromSource() async {
    await refresh(captureSnapshot: true);
    await syncBanks(force: true);
  }

  /// Stop just this bank locally before revoking access. Saved balances,
  /// transactions, cursors and duplicate exclusions remain intact.
  Future<void> disconnectBankConnection(String id) => _runBank(() async {
    final backend = _backend;
    if (backend == null)
      throw const BankConnectionException('Set up bank sync first.');
    if (!_authorizedBankIds.contains(id) &&
        !_bankStates.any((state) => state.connectionId == id) &&
        !_connectionReview.any((row) => row.id == id)) {
      throw const BankConnectionException(
        'Refresh the bank list before removing this connection.',
      );
    }
    await _verifyBackend();
    _requirePersonal();
    await _repository.disconnectBank(id);
    try {
      final removed = await backend.disconnect(id);
      _requirePersonal();
      _authorizedBankIds.remove(id);
      _recoverableBankIds.remove(id);
      final ownsPreview = _bankPreview?.connectionId == id;
      if (ownsPreview) _bankPreview = null;
      // Never cancel another bank's unfinished authorization.
      if (_pendingBankSession != null &&
          removed.removedSessionIds.contains(_pendingBankSession)) {
        try {
          await _persistBankSession(null);
        } catch (_) {
          throw const BankConnectionException(
            'Bank access was removed, but its unfinished setup could not be cleared from secure storage. Resolve the secure-storage problem, then choose Cancel unfinished setup. Other banks and saved records are unchanged.',
            code: 'BANK_REMOVED_SETUP_CLEANUP_PENDING',
          );
        }
      }
      _connectionReview = [];
    } on BankConnectionException catch (error) {
      if (error.code == 'BANK_REMOVED_SETUP_CLEANUP_PENDING') rethrow;
      throw BankConnectionException(
        'Updates for this bank are paused. ' + error.message + ' Retry Disconnect bank to finish removing its access. Your other banks and saved records are unchanged.',
        code: error.code,
      );
    } finally {
      if (!_closed) await refresh();
    }
  });

  Future<BankConnectionDiagnostics> diagnoseBankConnection(String id) =>
      _runBank(() async {
        final backend = _backend;
        if (backend == null)
          throw const BankConnectionException('Set up bank sync first.');
        await _verifyBackend();
        final result = await backend.diagnose(id);
        _requirePersonal();
        return result;
      });

  /// Reuse already-shared accounts without creating a second authorization.
  Future<BankConnectionPreview> previewExistingBankAccounts(String id) =>
      _runBank(() async {
        final backend = _backend;
        if (backend == null)
          throw const BankConnectionException('Set up bank sync first.');
        if (_pendingBankSession != null || _bankPreview != null)
          throw const BankConnectionException(
            'Complete or cancel the unfinished account selection first.',
          );
        await _verifyBackend();
        final preview = await backend.preview(id);
        _requirePersonal();
        _bankPreview = preview;
        _rememberAuthorizedBank(preview);
        return preview;
      });

  void _rememberAuthorizedBank(BankConnectionPreview preview) {
    _authorizedBankIds.add(preview.connectionId);
    final institution = preview.accounts.firstOrNull?.institution;
    if (institution != null && institution.trim().isNotEmpty) {
      _bankNames[preview.connectionId] = institution;
    }
  }

  Future<void> disconnectBank() => _runBank(() async {
    if (_backend == null) return;
    await _verifyBackend();
    try {
      final remoteIds = await _backend!.connections();
      if (_backend!.connectionWarnings.isNotEmpty) {
        throw const BankConnectionException(
          'Some unfinished bank authorization could not be checked. No banks were disconnected and the setup was kept. Complete or cancel the unfinished setup and retry; if recovery is still unresolved, disconnect the listed banks individually.',
          code: 'UNRESOLVED_BANK_AUTHORIZATION',
        );
      }
      for (final id in remoteIds) {
        await _backend!.disconnect(id);
        _requirePersonal();
        await _repository.disconnectBank(id);
      }
      for (final state in await _repository.getBankSyncStates()) {
        if (state.enabled) await _repository.disconnectBank(state.connectionId);
      }
      await _persistBankSession(null);
      _bankPreview = null;
      _recoverableBankIds = [];
      _authorizedBankIds = {};
      _connectionReview = [];
    } finally {
      if (!_closed) await refresh(captureSnapshot: true);
    }
  });

  static String _message(Object exception) => exception.toString().replaceFirst(
    RegExp(r'^(Bad state: |StateError: |FormatException: )'),
    '',
  );

  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _closed = true;
    ++_generation;
    ++_spendingGoalsGeneration;
    _backend?.close();
    try {
      await _bankOperation;
    } catch (_) {
      /* The operation already reports its safe error. */
    }
    try {
      await _writeOperation;
    } catch (_) {
      /* The caller receives the mutation failure; closing still releases SQL. */
    }
    await _settleAutomaticBackups();
    try {
      await _localBankService.close();
    } finally {
      await _repository.close();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(close());
    super.dispose();
  }
}
