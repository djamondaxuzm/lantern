import 'csv_models.dart';

class OfxTransaction {
  const OfxTransaction({
    required this.number,
    required this.fitId,
    required this.date,
    required this.amountMinor,
    required this.payee,
    required this.memo,
    required this.type,
    this.errors = const [],
  });
  final int number;
  final String fitId, payee, memo, type;
  final DateTime date;
  final int amountMinor;
  final List<String> errors;
}

class OfxStatement {
  const OfxStatement({
    required this.id,
    required this.sourceAccount,
    required this.label,
    required this.isCreditCard,
    required this.transactions,
  });
  final String id, sourceAccount, label;
  final bool isCreditCard;
  final List<OfxTransaction> transactions;
}

class OfxDocument {
  const OfxDocument({required this.id, required this.statements});
  final String id;
  final List<OfxStatement> statements;
}

class OfxImportPreview extends CsvImportPreview {
  const OfxImportPreview({
    required super.id,
    required super.accountId,
    required super.rows,
    required this.statementId,
  });
  final String statementId;
}
