import 'bank_models.dart';

class BankSavedAccount {
  const BankSavedAccount({
    required this.id,
    required this.name,
    required this.balanceMinor,
    required this.transactionCount,
  });
  final String id, name;
  final int balanceMinor, transactionCount;
}

/// No credentials are exposed to the connection-management UI.
class BankConnectionReview {
  const BankConnectionReview({
    required this.id,
    required this.institution,
    this.accounts = const [],
    this.savedAccounts = const [],
    this.enabled = false,
    this.excluded = false,
    this.authorizationPresent = false,
    this.duplicateConnectionIds = const [],
    this.error,
    this.lastSuccessAt,
  });
  final String id, institution;
  final List<BankAccountSnapshot> accounts;
  final List<BankSavedAccount> savedAccounts;
  final bool enabled, excluded, authorizationPresent;
  final List<String> duplicateConnectionIds;
  final String? error;
  final DateTime? lastSuccessAt;
}

class BankStoredConnection {
  const BankStoredConnection({
    required this.id,
    this.institution = 'Saved bank connection',
    required this.enabled,
    required this.excluded,
    required this.accounts,
    this.lastSuccessAt,
  });
  final String id, institution;
  final bool enabled, excluded;
  final List<BankSavedAccount> accounts;
  final DateTime? lastSuccessAt;
}
