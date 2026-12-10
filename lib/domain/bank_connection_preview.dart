import 'bank_models.dart';

/// Accounts available after authorization, before the user chooses imports.
/// Contains no provider credentials, setup tokens, or developer secrets.
class BankConnectionPreview {
  const BankConnectionPreview({
    required this.connectionId,
    required this.accounts,
    this.warnings = const [],
    this.providerName = 'Plaid',
    this.duplicateConnectionIds = const [],
  });

  final String connectionId;
  final List<BankAccountSnapshot> accounts;
  final List<String> warnings;
  final String providerName;
  final List<String> duplicateConnectionIds;
}
