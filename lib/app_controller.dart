import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'data/finance_repository.dart';
import 'domain/models.dart';
import 'domain/bank_models.dart';
import 'domain/bank_connection_preview.dart';
import 'domain/csv_models.dart';
import 'domain/schedule_models.dart';
import 'domain/category_rule_models.dart';
import 'banking/bank_backend.dart';
import 'security/database_keys.dart';
import 'security/secure_vault.dart';
import 'security/portable_backup.dart';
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
  );

  final String _directory;
  FinanceRepository _repository;
  bool _isDemo;
  String? _recoveredWorkspaceId;
  String? _recoveredOrigin;
  final DateTime Function() _clock;
  final SecureVault _vault;
  BankBackend? _backend;
  Map<String, dynamic>? _backendConfig;
  String? _pendingBankSession;
  BankConnectionPreview? _bankPreview;
  List<String> _recoverableBankIds = [];
  List<BankSyncState> _bankStates = [];
  Map<String, String> _bankNames = {};
  List<BankSyncState> get bankConnections =>
      List.unmodifiable(_bankStates.where((state) => state.enabled));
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
  bool _disposed = false;
  bool _closed = false;
  Future<void>? _closeFuture;

  bool loading = false;
  bool saving = false;
  bool loadingMore = false;
  String? error;
  ReportPeriod period = ReportPeriod.last30Days;
  String? accountId;
  String search = '';
  List<Account> accounts = const [];
  CashflowReport report = const CashflowReport();
  List<LedgerEntry> entries = const [];
  List<ScheduledItem> scheduledItems = const [];
  List<CategoryRule> categoryRules = const [];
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
    SecureVault? vault,
  }) async {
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
      if (sample) await repository.seedDemo(now ?? DateTime.now());
      final controller = AppController._(
        directory,
        repository,
        sample,
        now == null ? DateTime.now : () => now,
        secureVault,
      );
      controller._recoveredWorkspaceId = recoveredId;
      controller._recoveredOrigin = recoveredOrigin;
      if (recoveredId == null) await controller._restoreBackend();
      await controller.refresh();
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

  Future<void> refresh() async {
    if (_closed) return;
    final generation = ++_generation;
    loading = true;
    loadingMore = false;
    error = null;
    _notify();
    final range = DateRange.forPeriod(period, now);
    try {
      final results = await Future.wait<Object>([
        _repository.getAccounts(),
        _repository.report(range, accountId: accountId),
        _repository.transactions(range, accountId: accountId, search: search),
        _repository.getBankSyncStates(),
        _repository.listScheduledItems(),
        _repository.listCategoryRules(),
      ]);
      if (_closed || generation != _generation) return;
      accounts = List.unmodifiable(results[0] as List<Account>);
      report = results[1] as CashflowReport;
      final page = results[2] as LedgerPage;
      entries = List.unmodifiable(page.entries);
      hasMore = page.hasMore;
      _bankStates = List.unmodifiable(results[3] as List<BankSyncState>);
      scheduledItems = List.unmodifiable(results[4] as List<ScheduledItem>);
      categoryRules = List.unmodifiable(results[5] as List<CategoryRule>);
    } catch (exception) {
      if (!_closed && generation == _generation) {
        error = _message(exception);
        // Never present a previous filter's figures as the failed query's data.
        report = const CashflowReport();
        entries = const [];
        hasMore = false;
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

  Future<void> setSearch(String value) async {
    if (search == value.trim()) return;
    search = value.trim();
    await refresh();
  }

  Future<void> loadMore() async {
    if (_closed || loading || loadingMore || !hasMore) return;
    final generation = _generation;
    loadingMore = true;
    _notify();
    try {
      final page = await _repository.transactions(
        DateRange.forPeriod(period, now),
        accountId: accountId,
        search: search,
        offset: entries.length,
      );
      if (_closed || generation != _generation) return;
      entries = List.unmodifiable([...entries, ...page.entries]);
      hasMore = page.hasMore;
    } catch (exception) {
      if (!_closed && generation == _generation) error = _message(exception);
    } finally {
      if (!_closed && generation == _generation) {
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
    final future = Future<void>.sync(operation);
    _writeOperation = future;
    try {
      await future;
      await refresh();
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
    accountId = null;
    search = '';
    accounts = const [];
    entries = const [];
    scheduledItems = const [];
    categoryRules = const [];
    report = const CashflowReport();
    hasMore = false;
    _bankStates = [];
    bankSyncError = null;
    syncWarnings = [];
  }

  Future<void> switchDataMode(bool demo) async {
    if (demo == _isDemo && !isRecoveredWorkspace) return;
    await _mutate(() async {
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
      _backendConfig = null;
      _pendingBankSession = null;
      bankSyncError = 'The saved backend configuration cannot be read. Re-enter its address and pairing key. Your financial records are unchanged.';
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

  Future<void> configureBankBackend(
    String url,
    String pairingKey,
  ) => _runBank(() async {
    final next = BankBackend(url, pairingKey.trim());
    FinanceRepository? stagedRepository;
    try {
      final environment = await next.check();
      _requirePersonal();
      if (next.endpoint != _backend?.endpoint &&
          (_pendingBankSession != null || _bankPreview != null)) {
        throw const BankConnectionException(
          'Complete or cancel the pending authorization before changing the backend.',
        );
      }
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
      final bindingKey = 'cashflow.bank_workspace.v1.$environment';
      final binding = await _vault.read(bindingKey);
      if (hasImportedHistory && binding != next.instanceId) {
        throw const BankConnectionException(
          'This workspace already has history from a different private backend. Reuse the original backend so duplicate account history cannot be mixed in.',
        );
      }
      _requirePersonal();
      await _vault.write(bindingKey, next.instanceId!);
      final settings = <String, dynamic>{
        'url': next.endpoint.toString(),
        'pairingKey': pairingKey.trim(),
        'environment': environment,
        'instanceId': next.instanceId,
        if (next.endpoint == _backend?.endpoint && _pendingBankSession != null)
          'pendingSession': _pendingBankSession,
      };
      await _vault.write(_backendSetting, jsonEncode(settings));
      _requirePersonal();
      if (stagedRepository != null) {
        final previous = _repository;
        _repository = stagedRepository;
        stagedRepository = null;
        ++_generation;
        accountId = null;
        search = '';
        accounts = const [];
        entries = const [];
        report = const CashflowReport();
        _bankStates = [];
        hasMore = false;
        await previous.close();
      }
      _backend?.close();
      _backend = next;
      _backendConfig = settings;
      _pendingBankSession = settings['pendingSession'];
      _bankPreview = null;
      _recoverableBankIds = [];
      syncWarnings = environment == 'sandbox'
          ? ['Sandbox connection: simulated bank data, not your real accounts.']
          : [];
      await refresh();
      await _discoverConnections();
    } catch (_) {
      await stagedRepository?.close();
      if (_backend != next) next.close();
      rethrow;
    }
  });

  Future<void> _persistBankSession(String? session) async {
    final settings = {..._backendConfig!}..remove('pendingSession');
    if (session != null) settings['pendingSession'] = session;
    await _vault.write(_backendSetting, jsonEncode(settings));
    _backendConfig = settings;
    _pendingBankSession = session;
  }

  Future<void> _discoverConnections() async {
    if (_backend == null || _isDemo || _closed) return;
    await _verifyBackend();
    final labels = await _backend!.connectionLabels();
    final ids = labels.keys;
    _requirePersonal();
    _bankNames = labels;
    syncWarnings = {
      if (bankEnvironment == 'sandbox')
        'Sandbox connection: simulated bank data, not your real accounts.',
      ..._backend!.connectionWarnings,
    }.toList();
    final known = (await _repository.getBankSyncStates())
        .where((s) => s.enabled)
        .map((s) => s.connectionId)
        .toSet();
    _recoverableBankIds = ids.where((id) => !known.contains(id)).toList();
    _notify();
  }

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
        !_bankStates.any((s) => s.enabled && s.connectionId == connectionId)) {
      throw const BankConnectionException(
        'Choose an existing connected bank to repair.',
      );
    }
    if (_pendingBankSession != null)
      throw const BankConnectionException(
        'Complete or cancel the existing authorization first.',
      );
    await _verifyBackend();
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
      result = await _backend!.completeLink(_pendingBankSession!);
    } else {
      await _discoverConnections();
      if (_recoverableBankIds.isNotEmpty)
        result = await _backend!.preview(_recoverableBankIds.first);
    }
    _requirePersonal();
    _bankPreview = result;
    return result;
  });

  Future<void> confirmBankConnection(
    Set<String> accountKeys, {
    Map<String, AccountKind> accountKinds = const {},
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
      if (!_closed) await refresh();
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
        await refresh();
        if (failures.isNotEmpty)
          throw BankConnectionException(failures.toSet().join(' '));
      });
    } catch (_) {
      // Error is surfaced in bankSyncError, while offline local records remain.
    }
  }

  Future<void> refreshFromSource() async {
    await refresh();
    await syncBanks(force: true);
  }

  Future<void> disconnectBank() => _runBank(() async {
    if (_backend == null) return;
    await _verifyBackend();
    try {
      final remoteIds = await _backend!.connections();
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
    } finally {
      if (!_closed) await refresh();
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
    await _repository.close();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(close());
    super.dispose();
  }
}
