import 'csv_models.dart';

/// Mapping choices only: no statement data or account IDs. Profiles live inside
/// the workspace's encrypted SQLite database and travel with its backup.
class CsvMappingProfile {
  const CsvMappingProfile({
    this.id = '',
    required this.name,
    required this.delimiter,
    required this.dateFormat,
    required this.fields,
    this.invertSignedAmounts = false,
  });
  final String id, name, delimiter;
  final CsvDateFormat dateFormat;
  final Map<String, String> fields;
  final bool invertSignedAmounts;

  factory CsvMappingProfile.capture({
    String id = '',
    required String name,
    required String delimiter,
    required List<String> headers,
    required CsvColumnMapping mapping,
  }) {
    final normalized = headers.map((h) => h.trim()).toList();
    if (normalized.toSet().length != normalized.length ||
        normalized.any((h) => h.isEmpty))
      throw const FormatException(
        'Saved mappings require distinct, nonempty column names.',
      );
    String column(int n) {
      if (n < 0 || n >= headers.length)
        throw const FormatException(
          'Choose valid columns before saving the mapping.',
        );
      return normalized[n];
    }

    final profile = CsvMappingProfile(
      id: id,
      name: name.trim(),
      delimiter: delimiter,
      dateFormat: mapping.dateFormat,
      invertSignedAmounts: mapping.invertSignedAmounts,
      fields: {
        'date': column(mapping.dateColumn),
        'payee': column(mapping.payeeColumn),
        if (mapping.amountColumn != null)
          'amount': column(mapping.amountColumn!),
        if (mapping.debitColumn != null) 'debit': column(mapping.debitColumn!),
        if (mapping.creditColumn != null)
          'credit': column(mapping.creditColumn!),
        if (mapping.categoryColumn != null)
          'category': column(mapping.categoryColumn!),
        if (mapping.noteColumn != null) 'note': column(mapping.noteColumn!),
        if (mapping.kindColumn != null) 'kind': column(mapping.kindColumn!),
        if (mapping.statusColumn != null)
          'status': column(mapping.statusColumn!),
      },
    );
    profile.validate();
    return profile;
  }
  void validate() {
    const allowed = {
      'date',
      'payee',
      'amount',
      'debit',
      'credit',
      'category',
      'note',
      'kind',
      'status',
    };
    if (id.length > 100 ||
        name.trim().isEmpty ||
        name != name.trim() ||
        name.length > 60 ||
        ![',', ';', '\t'].contains(delimiter) ||
        !fields.keys.every(allowed.contains) ||
        !fields.containsKey('date') ||
        !fields.containsKey('payee') ||
        fields.values.any(
          (v) =>
              v.trim().isEmpty ||
              v != v.trim() ||
              v.length > 200 ||
              v.contains('\u0000'),
        ) ||
        fields.values.toSet().length != fields.length ||
        (fields.containsKey('amount')
            ? fields.containsKey('debit') || fields.containsKey('credit')
            : !fields.containsKey('debit') ||
                  !fields.containsKey('credit') ||
                  invertSignedAmounts)) {
      throw const FormatException(
        'This saved CSV mapping is invalid. Choose distinct columns and one amount format.',
      );
    }
  }

  CsvColumnMapping resolve(List<String> headers) {
    validate();
    final normalized = headers.map((h) => h.trim()).toList();
    if (normalized.toSet().length != normalized.length ||
        fields.values.any((name) => !normalized.contains(name)))
      throw const FormatException(
        'This file’s column names do not match that profile. Map the columns manually; no data was imported.',
      );
    int? column(String field) =>
        fields[field] == null ? null : normalized.indexOf(fields[field]!);
    return CsvColumnMapping(
      dateColumn: column('date')!,
      payeeColumn: column('payee')!,
      dateFormat: dateFormat,
      amountColumn: column('amount'),
      debitColumn: column('debit'),
      creditColumn: column('credit'),
      invertSignedAmounts: invertSignedAmounts,
      categoryColumn: column('category'),
      noteColumn: column('note'),
      kindColumn: column('kind'),
      statusColumn: column('status'),
    );
  }

  Map<String, Object?> toJson() {
    validate();
    return {
      'version': 1,
      'id': id,
      'name': name,
      'delimiter': delimiter,
      'dateFormat': dateFormat.name,
      'fields': fields,
      'invert': invertSignedAmounts,
    };
  }

  factory CsvMappingProfile.fromJson(Object? data) {
    try {
      if (data is! Map || data['version'] != 1 || data['invert'] is! bool)
        throw const FormatException();
      final profile = CsvMappingProfile(
        id: data['id'] as String,
        name: data['name'] as String,
        delimiter: data['delimiter'] as String,
        dateFormat: CsvDateFormat.values.byName(data['dateFormat'] as String),
        fields: Map<String, String>.from(data['fields'] as Map),
        invertSignedAmounts: data['invert'] as bool,
      );
      profile.validate();
      return profile;
    } catch (_) {
      throw const FormatException(
        'The saved CSV mapping cannot be read. Existing mappings were preserved.',
      );
    }
  }
}
