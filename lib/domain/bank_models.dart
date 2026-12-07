import 'dart:convert';

import 'models.dart';

/// Normalized provider data. Credentials and URLs never belong in these types.
class BankTransactionSnapshot {
  const BankTransactionSnapshot({
    required this.id,
    required this.occurredOn,
    required this.amountMinor,
    required this.description,
    this.isPending = false,
    this.replacesPendingId,
    this.kindHint,
    this.categoryHint,
  });

  final String id;
  final DateTime occurredOn;
  final int amountMinor;
  final String description;
  final bool isPending;

  /// Only populate when the provider explicitly links the pending record.
  final String? replacesPendingId;
  final FlowKind? kindHint;
  final String? categoryHint;
}

class BankAccountSnapshot {
  const BankAccountSnapshot({
    required this.id,
    this.providerConnectionId = '',
    required this.name,
    required this.institution,
    required this.currency,
    this.kind,
    required this.balanceMinor,
    this.availableBalanceMinor,
    required this.balanceAt,
    required this.transactions,
    this.transactionsComplete = true,
    this.removedTransactionIds = const [],
    this.supportsTransactions = true,
  });

  final String id;
  final String providerConnectionId;
  final String name;
  final String institution;
  final String currency;
  final AccountKind? kind;
  final int balanceMinor;
  final int? availableBalanceMinor;
  final DateTime balanceAt;
  final List<BankTransactionSnapshot> transactions;

  /// False for delta responses or incomplete listings: absence then means nothing.
  final bool transactionsComplete;

  /// Explicit provider removals only; never synthesize this list from absence.
  final List<String> removedTransactionIds;
  final bool supportsTransactions;

  String get accountKey => jsonEncode([providerConnectionId, id]);
}

class BankSyncBatch {
  const BankSyncBatch({
    required this.connectionId,
    required this.accounts,
    required this.requestedFrom,
    required this.requestedTo,
    required this.fetchedAt,
    this.includesPending = true,
    this.warnings = const [],
    this.nextCursor,
    this.expectedCursor,
    this.balanceOnly = false,
  });

  final String connectionId;
  final List<BankAccountSnapshot> accounts;
  final DateTime requestedFrom;
  final DateTime requestedTo;
  final DateTime fetchedAt;
  final bool includesPending;
  final List<String> warnings;
  final String? nextCursor;

  /// Cursor used to fetch this delta. Prevents concurrent stale responses from
  /// overwriting a more recent committed provider cursor.
  final String? expectedCursor;

  /// Current balances without a complete transaction delta. Preserve the cursor.
  final bool balanceOnly;
}

class BankSyncState {
  const BankSyncState({
    required this.connectionId,
    this.enabled = false,
    this.selectedAccountKeys = const {},
    this.selectedAccountKinds = const {},
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.lastError,
    this.warnings = const [],
    this.cursor,
    this.excluded = false,
  });

  final String connectionId;
  final bool enabled;
  final bool excluded;
  final Set<String> selectedAccountKeys;
  final Map<String, AccountKind> selectedAccountKinds;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final String? lastError;
  final List<String> warnings;
  final String? cursor;
}

class BankImportResult {
  const BankImportResult({
    required this.importedAccounts,
    required this.insertedEntries,
    required this.updatedEntries,
    required this.retiredPending,
    required this.reviewCount,
    required this.lastSuccessAt,
  });

  final int importedAccounts;
  final int insertedEntries;
  final int updatedEntries;
  final int retiredPending;
  final int reviewCount;
  final DateTime lastSuccessAt;
}
