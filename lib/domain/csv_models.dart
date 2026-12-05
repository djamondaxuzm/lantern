import 'models.dart';
import 'category_rule_models.dart';

enum CsvDateFormat { iso, us, eu }

/// An inspected document retained in the database worker for preview/commit.
class CsvDocument {
  const CsvDocument({
    required this.id,
    required this.contentHash,
    required this.headers,
    required this.sampleRows,
    required this.rowCount,
  });
  final String id;
  final String contentHash;
  final List<String> headers;
  final List<List<String>> sampleRows;
  final int rowCount;
}

class CsvColumnMapping {
  const CsvColumnMapping({
    required this.dateColumn,
    required this.payeeColumn,
    required this.dateFormat,
    this.amountColumn,
    this.debitColumn,
    this.creditColumn,
    this.invertSignedAmounts = false,
    this.categoryColumn,
    this.noteColumn,
    this.kindColumn,
    this.statusColumn,
  });
  final int dateColumn, payeeColumn;
  final CsvDateFormat dateFormat;
  final int? amountColumn, debitColumn, creditColumn;
  final bool invertSignedAmounts;
  final int? categoryColumn, noteColumn, kindColumn, statusColumn;
}

/// Explicit user classification takes precedence over a source-file hint.
class CsvRowClassification {
  const CsvRowClassification({required this.kind, this.category, this.note});
  final FlowKind kind;
  final String? category, note;
}

class CsvPreviewRow {
  const CsvPreviewRow({
    required this.recordNumber,
    this.occurredOn,
    this.payee = '',
    this.amountMinor,
    this.kind,
    this.category = 'Uncategorized',
    this.note = '',
    this.isPending = false,
    this.needsReview = false,
    this.errors = const [],
    this.exactReplay = false,
    this.duplicateCandidateCount = 0,
    this.categoryOrigin = CategoryOrigin.uncategorized,
    this.categoryRuleId,
    this.categoryRuleRevision,
  });

  /// CSV record ordinal including the header (first data record is 2).
  /// A quoted multiline field still belongs to one record.
  final int recordNumber;
  final DateTime? occurredOn;
  final String payee, category, note;
  final int? amountMinor;
  final FlowKind? kind;
  final bool isPending, needsReview, exactReplay;
  final List<String> errors;
  final int duplicateCandidateCount;
  final CategoryOrigin categoryOrigin;
  final String? categoryRuleId;
  final int? categoryRuleRevision;
  bool get canImport => errors.isEmpty && !needsReview && !exactReplay;

  CsvPreviewRow withDuplicateInfo({
    required bool exactReplay,
    required int candidates,
  }) => CsvPreviewRow(
    recordNumber: recordNumber,
    occurredOn: occurredOn,
    payee: payee,
    amountMinor: amountMinor,
    kind: kind,
    category: category,
    note: note,
    isPending: isPending,
    needsReview: needsReview,
    errors: errors,
    exactReplay: exactReplay,
    duplicateCandidateCount: candidates,
    categoryOrigin: categoryOrigin,
    categoryRuleId: categoryRuleId,
    categoryRuleRevision: categoryRuleRevision,
  );
}

class CsvImportPreview {
  const CsvImportPreview({
    required this.id,
    required this.accountId,
    required this.rows,
  });
  final String id, accountId;
  final List<CsvPreviewRow> rows;
  int get validCount => rows.where((row) => row.canImport).length;
  int get replayCount => rows.where((row) => row.exactReplay).length;
  int get reviewCount =>
      rows.where((row) => !row.exactReplay && row.needsReview).length;
  int get errorCount =>
      rows.where((row) => !row.exactReplay && row.errors.isNotEmpty).length;
}

class CsvImportResult {
  const CsvImportResult({required this.inserted, required this.skippedReplay});
  final int inserted, skippedReplay;
}
