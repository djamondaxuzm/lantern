part of 'finance_repository.dart';

class _CsvSource {
  const _CsvSource(this.document, this.records);
  final CsvDocument document;
  final List<List<String>> records;
}

class _CsvPrepared {
  const _CsvPrepared(
    this.preview,
    this.hash,
    this.existingIds,
    this.createdAt,
    this.documentId,
    this.ruleCatalog,
  );
  final CsvImportPreview preview;
  final String hash;
  final Map<String, Set<String>> existingIds;
  final DateTime createdAt;
  final String documentId;
  final String ruleCatalog;
}

const _csvExportHeaders = [
  'Date',
  'Payee',
  'Amount',
  'Category',
  'Kind',
  'Status',
  'Note',
  'Account',
  'Institution',
  'Source',
  'Needs review',
  'Lantern CSV version',
];
final _csvWhitespace = RegExp(r'\s+');

extension _CsvOperations on _Database {
  Null _classifyCsv(Map<String, Object?> args) {
    _atomic(() {
      final id = args['id'] as String;
      final rows = db.select(
        'SELECT l.* FROM ledger l JOIN csv_import_rows c ON c.ledger_id = l.id WHERE l.id = ?',
        [id],
      );
      if (rows.isEmpty || _isImported(id))
        throw StateError('Only CSV-imported entries can use this correction.');
      final existing = rows.single;
      _requireManualAccount(existing['account_id'] as String);
      if (existing['transfer_group'] != null &&
          existing['transfer_group'] != 'csv:$id')
        throw StateError('Paired transfers must be changed together.');
      final kind = args['kind'] as FlowKind;
      _requireUnmatched(id);
      _guardSplitFinancialEdit(id, existing['amount_minor'] as int, kind);
      _historyTouch(id);
      db.execute(
        'UPDATE ledger SET kind=?,category=?,note=?,transfer_group=? WHERE id=?',
        [
          kind.name,
          _text(args['category'] as String, 'Category', 80),
          _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
          kind == FlowKind.transfer ? 'csv:$id' : null,
          id,
        ],
      );
      _recordCategory(id, CategoryOrigin.manual);
      db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    });
    return null;
  }

  Null _discardCsv(String documentId) {
    _csvSources.remove(documentId);
    _csvPreviews.removeWhere((_, preview) => preview.documentId == documentId);
    return null;
  }

  CsvDocument _inspectCsv(Map<String, Object?> args) {
    final bytes = args['bytes'] as Uint8List;
    final records = decodeCsv(bytes, delimiter: args['delimiter'] as String);
    final hash = sha256.convert(bytes).toString();
    final document = CsvDocument(
      id: _id(),
      contentHash: hash,
      headers: List.unmodifiable(records.first),
      sampleRows: List.unmodifiable(records.skip(1).take(5)),
      rowCount: records.length - 1,
    );
    while (_csvSources.length >= 4) {
      _discardCsv(_csvSources.keys.first);
    }
    _csvSources[document.id] = _CsvSource(document, records);
    return document;
  }

  void _validateCsvMapping(CsvColumnMapping mapping, int columns) {
    final selected = [
      mapping.dateColumn,
      mapping.payeeColumn,
      mapping.amountColumn,
      mapping.debitColumn,
      mapping.creditColumn,
      mapping.categoryColumn,
      mapping.noteColumn,
      mapping.kindColumn,
      mapping.statusColumn,
    ].whereType<int>().toList();
    if (selected.any((value) => value < 0 || value >= columns) ||
        selected.toSet().length != selected.length) {
      throw ArgumentError(
        'Choose distinct valid columns for each mapped field.',
      );
    }
    if (mapping.amountColumn != null) {
      if (mapping.debitColumn != null || mapping.creditColumn != null)
        throw ArgumentError(
          'Choose signed amount or debit/credit columns, not both.',
        );
    } else if (mapping.debitColumn == null ||
        mapping.creditColumn == null ||
        mapping.invertSignedAmounts) {
      throw ArgumentError(
        'Choose a signed amount column or both debit and credit columns.',
      );
    }
  }

  bool _isLanternCsv(_CsvSource source) =>
      source.document.headers.length == _csvExportHeaders.length &&
      List.generate(
        _csvExportHeaders.length,
        (index) => source.document.headers[index] == _csvExportHeaders[index],
      ).every((value) => value);

  CsvPreviewRow _csvRow(
    List<String> row,
    int recordNumber,
    _CsvSource source,
    CsvColumnMapping mapping,
    AccountKind accountKind,
    CsvRowClassification? classification,
    bool isLanternExport,
    String accountId,
    CategoryRuleMatcher rules,
  ) {
    if (row.length != source.document.headers.length) {
      return CsvPreviewRow(
        recordNumber: recordNumber,
        errors: const ['Column count differs from the header.'],
      );
    }
    String cell(int? column) => column == null ? '' : row[column].trim();
    String freeText(int? column) {
      var text = cell(column);
      // Only the exact versioned Lantern schema opts into our reversible
      // spreadsheet-text escaping. A bank's literal apostrophe is preserved.
      if (column != null &&
          [1, 3, 6, 7, 8].contains(column) &&
          isLanternExport &&
          row.last == '1' &&
          text.startsWith("'") &&
          needsCsvTextEscape(text.substring(1))) {
        text = text.substring(1);
      }
      return text;
    }

    try {
      final date = parseCsvDate(cell(mapping.dateColumn), mapping.dateFormat);
      _validateBankDate(date);
      final payee = _text(freeText(mapping.payeeColumn), 'Description', 200);
      int amount;
      if (mapping.amountColumn != null) {
        amount = parseCsvMoney(cell(mapping.amountColumn));
        if (mapping.invertSignedAmounts) amount = -amount;
      } else {
        if (cell(mapping.debitColumn).isEmpty &&
            cell(mapping.creditColumn).isEmpty) {
          throw const FormatException('A debit or credit amount is required.');
        }
        final debit = cell(mapping.debitColumn).isEmpty
            ? 0
            : parseCsvMoney(cell(mapping.debitColumn));
        final credit = cell(mapping.creditColumn).isEmpty
            ? 0
            : parseCsvMoney(cell(mapping.creditColumn));
        if (debit < 0 || credit < 0 || (debit != 0 && credit != 0)) {
          throw const FormatException(
            'Use a nonnegative amount in either debit or credit, not both.',
          );
        }
        amount = credit - debit;
      }
      _amount(amount, allowZero: true);
      final status = cell(mapping.statusColumn).toLowerCase();
      if (!['', 'posted', 'cleared', 'completed', 'pending'].contains(status)) {
        throw const FormatException(
          'Status must be pending or posted/cleared/completed.',
        );
      }
      final kindText = cell(mapping.kindColumn).toLowerCase();
      final hint = switch (kindText) {
        '' => null,
        'income' || 'income reversal' => FlowKind.income,
        'expense' || 'refund' => FlowKind.expense,
        'transfer' => FlowKind.transfer,
        _ => throw const FormatException(
          'Kind must be income, expense, transfer, refund, or income reversal.',
        ),
      };
      if ((kindText == 'refund' && amount < 0) ||
          (kindText == 'income reversal' && amount > 0)) {
        throw const FormatException(
          'Refunds must be positive; income reversals must be negative.',
        );
      }
      final category = _text(
        classification?.category ??
            (cell(mapping.categoryColumn).isEmpty
                ? 'Uncategorized'
                : freeText(mapping.categoryColumn)),
        'Category',
        80,
      );
      final note = _text(
        classification?.note ?? freeText(mapping.noteColumn),
        'Note',
        2000,
        allowEmpty: true,
      );
      final (automatic, _, review) = _bankClassification(
        BankTransactionSnapshot(
          id: 'csv',
          occurredOn: date,
          amountMinor: amount,
          description: payee,
          kindHint: hint,
          categoryHint: category,
        ),
        accountKind == AccountKind.liability
            ? AccountKind.creditCard
            : accountKind,
      );
      final sourceReview =
          isLanternExport && row.last == '1' && row[10] == 'yes';
      final origin = classification?.category != null
          ? CategoryOrigin.manual
          : cell(mapping.categoryColumn).isNotEmpty
          ? CategoryOrigin.file
          : CategoryOrigin.uncategorized;
      final choice = _chooseCategory(rules, accountId, payee, category, origin);
      return CsvPreviewRow(
        recordNumber: recordNumber,
        occurredOn: date,
        payee: payee,
        amountMinor: amount,
        kind: classification?.kind ?? automatic,
        category: choice.category,
        categoryOrigin: choice.origin,
        categoryRuleId: choice.ruleId,
        categoryRuleRevision: choice.ruleRevision,
        note: note,
        isPending: status == 'pending',
        needsReview: classification == null && (review || sourceReview),
      );
    } catch (error) {
      final message = error is FormatException
          ? error.message
          : error is ArgumentError
          ? error.message.toString()
          : error.toString();
      final rawPayee = cell(mapping.payeeColumn);
      return CsvPreviewRow(
        recordNumber: recordNumber,
        payee: rawPayee.length > 200 ? rawPayee.substring(0, 200) : rawPayee,
        errors: [message],
      );
    }
  }

  String _csvSignature(String date, int amount, String payee) => jsonEncode([
    date,
    amount,
    payee.toLowerCase().trim().replaceAll(_csvWhitespace, ' '),
  ]);

  Map<String, Set<String>> _csvExisting(
    String accountId,
    List<CsvPreviewRow> rows,
  ) {
    final dates =
        rows
            .where((row) => row.occurredOn != null)
            .map((row) => _date(row.occurredOn!))
            .toList()
          ..sort();
    if (dates.isEmpty) return {};
    final result = <String, Set<String>>{};
    for (final row in db.select(
      'SELECT id, occurred_on, amount_minor, payee FROM ledger_read WHERE account_id = ? AND occurred_on >= ? AND occurred_on <= ?',
      [accountId, dates.first, dates.last],
    )) {
      final key = _csvSignature(
        row['occurred_on'] as String,
        row['amount_minor'] as int,
        row['payee'] as String,
      );
      (result[key] ??= {}).add(row['id'] as String);
    }
    return result;
  }

  Set<int> _csvImportedRows(String accountId, String hash) => db
      .select(
        'SELECT record_number FROM csv_import_rows WHERE account_id = ? AND content_hash = ?',
        [accountId, hash],
      )
      .map((row) => row['record_number'] as int)
      .toSet();

  CsvImportPreview _previewCsv(Map<String, Object?> args) {
    final source = _csvSources[(args['document'] as CsvDocument).id];
    if (source == null)
      throw StateError('This CSV preview expired. Choose the file again.');
    final accountId = args['accountId'] as String;
    _requireAccount(accountId);
    _requireManualAccount(accountId);
    final kind = AccountKind.values.byName(
      db.select('SELECT kind FROM accounts WHERE id = ?', [
            accountId,
          ]).single['kind']
          as String,
    );
    final mapping = args['mapping'] as CsvColumnMapping;
    _validateCsvMapping(mapping, source.document.headers.length);
    final classifications =
        args['classifications'] as Map<int, CsvRowClassification>;
    if (classifications.keys.any(
      (index) => index < 2 || index > source.records.length,
    ))
      throw ArgumentError('Unknown CSV record classification.');
    final isLanternExport = _isLanternCsv(source);
    final rules = _categoryRules();
    final matcher = CategoryRuleMatcher(rules);
    final parsed = [
      for (var index = 1; index < source.records.length; index++)
        _csvRow(
          source.records[index],
          index + 1,
          source,
          mapping,
          kind,
          classifications[index + 1],
          isLanternExport,
          accountId,
          matcher,
        ),
    ];
    final existing = _csvExisting(accountId, parsed);
    final replays = _csvImportedRows(accountId, source.document.contentHash);
    final counts = <String, int>{};
    for (final row in parsed.where(
      (row) => row.errors.isEmpty && !replays.contains(row.recordNumber),
    )) {
      final key = _csvSignature(
        _date(row.occurredOn!),
        row.amountMinor!,
        row.payee,
      );
      counts[key] = (counts[key] ?? 0) + 1;
    }
    final rows = parsed
        .map((row) {
          final replay = replays.contains(row.recordNumber);
          final key = row.errors.isEmpty
              ? _csvSignature(
                  _date(row.occurredOn!),
                  row.amountMinor!,
                  row.payee,
                )
              : '';
          final candidates = replay || row.errors.isNotEmpty
              ? 0
              : (existing[key]?.length ?? 0) + (counts[key] ?? 1) - 1;
          return row.withDuplicateInfo(
            exactReplay: replay,
            candidates: candidates,
          );
        })
        .toList(growable: false);
    final preview = CsvImportPreview(
      id: _id(),
      accountId: accountId,
      rows: List.unmodifiable(rows),
    );
    while (_csvPreviews.length >= 8) {
      _csvPreviews.remove(_csvPreviews.keys.first);
    }
    _csvPreviews[preview.id] = _CsvPrepared(
      preview,
      source.document.contentHash,
      existing,
      DateTime.now(),
      source.document.id,
      _ruleCatalog(rules),
    );
    return preview;
  }

  CsvImportResult _commitCsv(Map<String, Object?> args) => _atomic(() {
    final prepared = _csvPreviews[args['previewId'] as String];
    if (prepared == null ||
        DateTime.now().difference(prepared.createdAt) >
            const Duration(minutes: 30))
      throw StateError('This preview expired. Preview the CSV again.');
    final preview = prepared.preview;
    if (_ruleCatalog(_categoryRules()) != prepared.ruleCatalog)
      throw StateError(
        'Category rules changed. Preview the CSV again before importing.',
      );
    _requireAccount(preview.accountId);
    _requireManualAccount(preview.accountId);
    final selected = args['selectedRows'] as Set<int>;
    final accepted = args['acceptedDuplicateRows'] as Set<int>;
    if (selected.isEmpty ||
        selected.any(
          (number) => number < 2 || number > preview.rows.length + 1,
        ) ||
        !selected.containsAll(accepted))
      throw ArgumentError(
        'Select valid CSV rows and only confirm duplicates you selected.',
      );
    final existing = _csvExisting(preview.accountId, preview.rows);
    final replays = _csvImportedRows(preview.accountId, prepared.hash);
    var inserted = 0;
    var skipped = 0;
    // Reuse the identical SQL across the batch. All statements stay within the
    // existing atomic transaction; a row/trigger failure still rolls back all
    // ledger records, category provenance and exact-file import receipts.
    final statements = <PreparedStatement>[];
    try {
      final entryStatement = db.prepare(_insertLedgerSql);
      statements.add(entryStatement);
      final categoryStatement = db.prepare(_recordCategorySql);
      statements.add(categoryStatement);
      final receiptStatement = db.prepare(
        'INSERT INTO csv_import_rows(account_id, content_hash, record_number, ledger_id, imported_at) VALUES(?,?,?,?,?)',
      );
      statements.add(receiptStatement);
      for (final row in preview.rows.where(
        (row) => selected.contains(row.recordNumber),
      )) {
        if (replays.contains(row.recordNumber)) {
          skipped++;
          continue;
        }
        if (!row.canImport)
          throw StateError(
            'Resolve every selected row error and classification before importing.',
          );
        final key = _csvSignature(
          _date(row.occurredOn!),
          row.amountMinor!,
          row.payee,
        );
        final oldIds = prepared.existingIds[key] ?? <String>{};
        if ((existing[key] ?? <String>{}).any((id) => !oldIds.contains(id)))
          throw StateError(
            'Matching transactions changed since preview. Preview again before importing.',
          );
        if (row.duplicateCandidateCount > 0 &&
            !accepted.contains(row.recordNumber))
          throw StateError(
            'Confirm potential duplicates before importing selected rows.',
          );
        final id = _id();
        _insertEntry(
          id: id,
          accountId: preview.accountId,
          date: row.occurredOn!,
          payee: row.payee,
          category: row.category,
          kind: row.kind!,
          amount: row.amountMinor!,
          note: row.note,
          pending: row.isPending,
          transferGroup: row.kind == FlowKind.transfer ? 'csv:$id' : null,
          categoryOrigin: row.categoryOrigin,
          categoryRuleId: row.categoryRuleId,
          categoryRuleRevision: row.categoryRuleRevision,
          entryStatement: entryStatement,
          categoryStatement: categoryStatement,
        );
        receiptStatement.execute([
          preview.accountId,
          prepared.hash,
          row.recordNumber,
          id,
          _utcTime(DateTime.now()),
        ]);
        inserted++;
      }
      return CsvImportResult(inserted: inserted, skippedReplay: skipped);
    } finally {
      for (final statement in statements.reversed) {
        statement.close();
      }
    }
  });

  Uint8List _exportCsv(Map<String, Object?> args) {
    final range = args['range'] as DateRange;
    final accountId = args['accountId'] as String?;
    final clauses = <String>[];
    final parameters = <Object?>[];
    final search = (args['search'] as String).trim();
    if (search.length > 200)
      throw ArgumentError('Search is limited to 200 characters.');
    if (search.isNotEmpty) {
      final literal = search
          .replaceAll('\\', '\\\\')
          .replaceAll('%', '\\%')
          .replaceAll('_', '\\_');
      clauses.add(
        "(l.payee LIKE ? ESCAPE '\\' OR l.category LIKE ? ESCAPE '\\' OR l.note LIKE ? ESCAPE '\\')",
      );
      parameters.addAll(List.filled(3, '%$literal%'));
    }
    if (accountId != null) {
      _requireAccount(accountId);
      clauses.add('l.account_id = ?');
      parameters.add(accountId);
    }
    if (range.start != null) {
      clauses.add('l.occurred_on >= ?');
      parameters.add(_date(range.start!));
    }
    if (range.endExclusive != null) {
      clauses.add('l.occurred_on < ?');
      parameters.add(_date(range.endExclusive!));
    }
    final rows = db.select(
      '''SELECT l.*, a.name AS account_name, a.institution,
      CASE WHEN c.ledger_id IS NOT NULL THEN 'csv' WHEN EXISTS(SELECT 1 FROM ofx_import_rows o WHERE o.ledger_id=l.id) THEN 'ofx' WHEN l.is_imported = 1 THEN 'bank' ELSE 'manual' END AS source
      FROM ledger_read l JOIN accounts a ON a.id = l.account_id LEFT JOIN csv_import_rows c ON c.ledger_id = l.id
      ${clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}'} ORDER BY l.occurred_on, l.id LIMIT ${maxCsvRows + 1}''',
      parameters,
    );
    if (rows.length > maxCsvRows)
      throw StateError(
        'Export at most 50,000 transactions at once. Choose a shorter period.',
      );
    final output = StringBuffer(
      '\uFEFF${_csvExportHeaders.map(csvCell).join(',')}\r\n',
    );
    for (final row in rows) {
      final values = [
        row['occurred_on'],
        row['payee'],
        csvMoney(row['amount_minor'] as int),
        row['category'],
        row['kind'],
        row['is_pending'] == 1 ? 'pending' : 'posted',
        row['note'],
        row['account_name'],
        row['institution'],
        row['source'],
        row['needs_review'] == 1 ? 'yes' : 'no',
        '1',
      ];
      output.writeln(
        '${List.generate(values.length, (index) => csvCell(values[index] as String, trustedNumber: index == 2)).join(',')}\r',
      );
      if (output.length > maxCsvBytes)
        throw StateError('This CSV exceeds 10 MiB. Export a shorter period.');
    }
    final bytes = Uint8List.fromList(utf8.encode(output.toString()));
    if (bytes.length > maxCsvBytes)
      throw StateError('This CSV exceeds 10 MiB. Export a shorter period.');
    return bytes;
  }
}
