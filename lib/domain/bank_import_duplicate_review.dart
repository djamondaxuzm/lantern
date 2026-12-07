import 'bank_connection_review.dart';

/// Display-only review of saved accounts that may match a new authorization.
/// The controller binds this exact object to one preview and account selection;
/// constructing another instance cannot authorize an import.
class BankImportDuplicateReview {
  BankImportDuplicateReview({
    required this.connectionId,
    required List<BankStoredConnection> matches,
  }) : matches = List.unmodifiable(matches);

  final String connectionId;
  final List<BankStoredConnection> matches;
}
