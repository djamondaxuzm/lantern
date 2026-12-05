import 'models.dart';

class ReconciliationPreview {
  const ReconciliationPreview({
    required this.id,
    required this.accountId,
    required this.startOn,
    required this.asOf,
    required this.openingBalanceMinor,
    required this.statementBalanceMinor,
    required this.postedActivityMinor,
    required this.postedCount,
    required this.pendingCount,
    required this.reviewCount,
    required this.isLinked,
  });
  final String id, accountId;
  final DateTime startOn, asOf;
  final int openingBalanceMinor, statementBalanceMinor, postedActivityMinor;
  final int postedCount, pendingCount, reviewCount;
  final bool isLinked;
  int get expectedBalanceMinor => openingBalanceMinor + postedActivityMinor;
  int get differenceMinor => statementBalanceMinor - expectedBalanceMinor;
  bool get balancesMatch => differenceMinor == 0;
}

class SavedReconciliation {
  const SavedReconciliation({
    required this.id,
    required this.statement,
    required this.verifiedAt,
    required this.isCurrent,
    this.note = '',
  });
  final String id, note;

  /// Current comparison using the saved statement dates and opening/closing
  /// balances. isCurrent reports whether it still matches the verified facts.
  final ReconciliationPreview statement;
  final DateTime verifiedAt;
  final bool isCurrent;
}

class TransferCandidate {
  const TransferCandidate({required this.entry, required this.daysApart});
  final LedgerEntry entry;
  final int daysApart;
}

class TransferMatchPreview {
  const TransferMatchPreview({
    required this.id,
    required this.first,
    required this.second,
  });
  final String id;
  final LedgerEntry first, second;
}

class MatchedTransfer {
  const MatchedTransfer({
    required this.id,
    required this.firstEntryId,
    required this.secondEntryId,
    required this.matchedAt,
    required this.isCurrent,
    this.invalidReason,
    this.first,
    this.second,
    this.firstLabel = '',
    this.secondLabel = '',
    this.amountMinor = 0,
  });
  final String id, firstEntryId, secondEntryId;
  final DateTime matchedAt;
  final bool isCurrent;
  final String? invalidReason;
  final LedgerEntry? first, second;
  final String firstLabel, secondLabel;
  final int amountMinor;
}

class TransactionSplit {
  const TransactionSplit({required this.category, required this.amountMinor});
  final String category;
  final int amountMinor;
}

class TransactionSplitDetail {
  const TransactionSplitDetail({
    required this.entry,
    required this.splits,
    required this.isCurrent,
  });
  final LedgerEntry entry;
  final List<TransactionSplit> splits;
  final bool isCurrent;
}

class ChangeHistoryEntry {
  const ChangeHistoryEntry({
    required this.id,
    required this.action,
    required this.label,
    required this.createdAt,
    required this.entryCount,
    required this.undoAvailable,
    this.undoneAt,
  });
  final String id, action, label;
  final DateTime createdAt;
  final DateTime? undoneAt;
  final int entryCount;

  /// The action supports undo. Current dependencies/staleness are checked
  /// atomically when undo is requested, so this is not a promise of success.
  final bool undoAvailable;
}
