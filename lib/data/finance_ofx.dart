part of 'finance_repository.dart';

extension OfxRepository on FinanceRepository {
  Future<void> classifyOfxEntry(
    String id, {
    required FlowKind kind,
    required String category,
    required String note,
  }) => _request('ofxClassify', {
    'id': id,
    'kind': kind,
    'category': category,
    'note': note,
  });
  Future<OfxDocument> inspectOfx(Uint8List bytes) =>
      _request('ofxInspect', {'bytes': bytes});
  Future<void> discardOfxDocument(String documentId) =>
      _request('ofxDiscard', {'documentId': documentId});
  Future<OfxImportPreview> previewOfxImport(
    OfxDocument document, {
    required String statementId,
    required String accountId,
    Map<int, CsvRowClassification> classifications = const {},
  }) => _request('ofxPreview', {
    'document': document,
    'statementId': statementId,
    'accountId': accountId,
    'classifications': classifications,
  });
  Future<CsvImportResult> commitOfxImport(
    String previewId, {
    required Set<int> selectedRows,
    Set<int> acceptedDuplicateRows = const {},
  }) => _request('ofxCommit', {
    'previewId': previewId,
    'selectedRows': selectedRows,
    'acceptedDuplicateRows': acceptedDuplicateRows,
  });
}

class _OfxSource {
  const _OfxSource(this.document);
  final OfxDocument document;
}

class _OfxPrepared {
  const _OfxPrepared(
    this.preview,
    this.statement,
    this.documentId,
    this.existingIds,
    this.ruleCatalog,
    this.createdAt,
  );
  final OfxImportPreview preview;
  final OfxStatement statement;
  final String documentId, ruleCatalog;
  final Map<String, Set<String>> existingIds;
  final DateTime createdAt;
}

extension _OfxOperations on _Database {
  Null _classifyOfx(Map<String, Object?> args) {
    _atomic(() {
      final id = args['id'] as String;
      final rows = db.select(
        'SELECT l.* FROM ledger l JOIN ofx_import_rows r ON r.ledger_id=l.id WHERE l.id=?',
        [id],
      );
      if (rows.length != 1)
        throw StateError('Choose an OFX-imported transaction.');
      final row = rows.single;
      _requireManualAccount(row['account_id'] as String);
      _requireUnmatched(id);
      final kind = args['kind'] as FlowKind;
      _guardSplitFinancialEdit(id, row['amount_minor'] as int, kind);
      _historyTouch(id);
      db.execute(
        'UPDATE ledger SET kind=?,category=?,note=?,transfer_group=? WHERE id=?',
        [
          kind.name,
          _text(args['category'] as String, 'Category', 80),
          _text(args['note'] as String, 'Note', 2000, allowEmpty: true),
          kind == FlowKind.transfer ? 'ofx:$id' : null,
          id,
        ],
      );
      _recordCategory(id, CategoryOrigin.manual);
      db.execute('DELETE FROM integrity_flags WHERE ledger_id=?', [id]);
    });
    return null;
  }

  void _migrateOfxSchema() {
    db.execute('''CREATE TABLE ofx_import_rows(
      source_account TEXT NOT NULL,fit_id TEXT NOT NULL,
      account_id TEXT NOT NULL REFERENCES accounts(id),
      ledger_id TEXT UNIQUE REFERENCES ledger(id) ON DELETE SET NULL,
      financial_fingerprint TEXT NOT NULL,
      PRIMARY KEY(source_account,fit_id))''');
  }

  Null _discardOfx(String documentId) {
    _ofxSources.remove(documentId);
    _ofxPreviews.removeWhere((_, p) => p.documentId == documentId);
    return null;
  }

  OfxDocument _inspectOfx(Map<String, Object?> args) {
    final document = OfxDocument(
      id: _id(),
      statements: decodeOfx(args['bytes'] as Uint8List),
    );
    while (_ofxSources.length >= 4) {
      _discardOfx(_ofxSources.keys.first);
    }
    _ofxSources[document.id] = _OfxSource(document);
    return document;
  }

  String _ofxFingerprint(OfxTransaction row) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            _date(row.date),
            row.amountMinor,
            row.payee,
            row.memo,
            row.type,
          ]),
        ),
      )
      .toString();
  Map<String, Row> _ofxReceipts(String sourceAccount, Iterable<String> fitIds) {
    final ids = fitIds.toSet().toList(), result = <String, Row>{};
    // Indexed bounded batches avoid loading an account's complete import
    // history whenever the user previews a short new statement.
    for (var offset = 0; offset < ids.length; offset += 400) {
      final batch = ids.skip(offset).take(400).toList();
      for (final row in db.select(
        'SELECT * FROM ofx_import_rows WHERE source_account=? AND fit_id IN (${List.filled(batch.length, '?').join(',')})',
        [sourceAccount, ...batch],
      )) {
        result[row['fit_id'] as String] = row;
      }
    }
    return result;
  }

  AccountKind _ofxDestination(String accountId, OfxStatement statement) {
    _requireAccount(accountId);
    _requireManualAccount(accountId);
    final kind = AccountKind.values.byName(
      db.select('SELECT kind FROM accounts WHERE id=?', [
            accountId,
          ]).single['kind']
          as String,
    );
    if (statement.isCreditCard != (kind == AccountKind.creditCard) ||
        (!statement.isCreditCard &&
            !{
              AccountKind.checking,
              AccountKind.savings,
              AccountKind.cash,
            }.contains(kind)))
      throw ArgumentError(
        'Choose a matching manual bank or credit-card account.',
      );
    return kind;
  }

  OfxImportPreview _previewOfx(Map<String, Object?> args) {
    final source = _ofxSources[(args['document'] as OfxDocument).id];
    if (source == null)
      throw StateError('This statement expired. Choose the file again.');
    final matches = source.document.statements
        .where((s) => s.id == args['statementId'])
        .toList();
    if (matches.length != 1)
      throw ArgumentError('Choose a valid statement account.');
    final statement = matches.single;
    final accountId = args['accountId'] as String;
    final accountKind = _ofxDestination(accountId, statement);
    final classifications =
        args['classifications'] as Map<int, CsvRowClassification>;
    if (classifications.keys.any(
      (n) => n < 1 || n > statement.transactions.length,
    ))
      throw ArgumentError('Unknown statement row classification.');
    final receipts = _ofxReceipts(
      statement.sourceAccount,
      statement.transactions.map((r) => r.fitId),
    );
    final fitCounts = <String, int>{};
    for (final row in statement.transactions) {
      fitCounts[row.fitId] = (fitCounts[row.fitId] ?? 0) + 1;
    }
    final rules = _categoryRules(),
        matcher = CategoryRuleMatcher(_categoryRules());
    final parsed = <CsvPreviewRow>[];
    for (final row in statement.transactions) {
      final errors = [...row.errors];
      final receipt = receipts[row.fitId];
      final replay =
          row.errors.isEmpty &&
          (fitCounts[row.fitId] ?? 0) == 1 &&
          receipt != null &&
          receipt['account_id'] == accountId &&
          receipt['financial_fingerprint'] == _ofxFingerprint(row);
      if ((fitCounts[row.fitId] ?? 0) > 1)
        errors.add(
          'This file repeats the bank transaction ID. Choose a corrected export.',
        );
      if (receipt != null && !replay)
        errors.add(
          'This bank transaction ID was already imported with different details or into another account. No existing entry will be replaced.',
        );
      final explicit = classifications[row.number];
      final automatic = _bankClassification(
        BankTransactionSnapshot(
          id: row.fitId,
          occurredOn: row.date,
          amountMinor: row.amountMinor,
          description: '${row.payee} ${row.memo}',
          kindHint: row.type == 'XFER' ? FlowKind.transfer : null,
        ),
        accountKind,
      );
      final knownTypes = {
        'CREDIT',
        'DEBIT',
        'INT',
        'DIV',
        'FEE',
        'SRVCHG',
        'DEP',
        'ATM',
        'POS',
        'XFER',
        'CHECK',
        'PAYMENT',
        'CASH',
        'DIRECTDEP',
        'DIRECTDEBIT',
        'REPEATPMT',
        'OTHER',
      };
      var category = explicit?.category ?? 'Uncategorized',
          note = explicit?.note ?? row.memo;
      try {
        _validateBankDate(row.date);
        _amount(row.amountMinor, allowZero: true);
        category = _text(category, 'Category', 80);
        note = _text(note, 'Note', 2000, allowEmpty: true);
      } catch (_) {
        errors.add(
          'The date, amount, category, or note is outside supported limits.',
        );
      }
      final choice = _chooseCategory(
        matcher,
        accountId,
        row.payee,
        category,
        explicit?.category != null
            ? CategoryOrigin.manual
            : CategoryOrigin.uncategorized,
      );
      parsed.add(
        CsvPreviewRow(
          recordNumber: row.number,
          occurredOn: row.date,
          payee: row.payee,
          amountMinor: row.amountMinor,
          kind: explicit?.kind ?? automatic.$1,
          category: choice.category,
          note: note,
          categoryOrigin: choice.origin,
          categoryRuleId: choice.ruleId,
          categoryRuleRevision: choice.ruleRevision,
          needsReview:
              explicit == null &&
              (automatic.$3 ||
                  !knownTypes.contains(row.type) ||
                  {'OTHER', 'PAYMENT', 'REPEATPMT'}.contains(row.type)),
          errors: List.unmodifiable(errors),
          exactReplay: replay,
        ),
      );
    }
    final existing = _csvExisting(accountId, parsed), counts = <String, int>{};
    for (final row in parsed.where((r) => r.errors.isEmpty && !r.exactReplay)) {
      final signature = _csvSignature(
        _date(row.occurredOn!),
        row.amountMinor!,
        row.payee,
      );
      counts[signature] = (counts[signature] ?? 0) + 1;
    }
    final rows = parsed
        .map((row) {
          final signature = _csvSignature(
            _date(row.occurredOn!),
            row.amountMinor!,
            row.payee,
          );
          return row.withDuplicateInfo(
            exactReplay: row.exactReplay,
            candidates: row.exactReplay || row.errors.isNotEmpty
                ? 0
                : (existing[signature]?.length ?? 0) +
                      (counts[signature] ?? 1) -
                      1,
          );
        })
        .toList(growable: false);
    final preview = OfxImportPreview(
      id: _id(),
      accountId: accountId,
      statementId: statement.id,
      rows: List.unmodifiable(rows),
    );
    while (_ofxPreviews.length >= 8) {
      _ofxPreviews.remove(_ofxPreviews.keys.first);
    }
    _ofxPreviews[preview.id] = _OfxPrepared(
      preview,
      statement,
      source.document.id,
      existing,
      _ruleCatalog(rules),
      DateTime.now(),
    );
    return preview;
  }

  CsvImportResult _commitOfx(Map<String, Object?> args) => _atomic(() {
    final prepared = _ofxPreviews[args['previewId'] as String];
    if (prepared == null ||
        DateTime.now().difference(prepared.createdAt) >
            const Duration(minutes: 30))
      throw StateError('This preview expired. Preview the statement again.');
    if (_ruleCatalog(_categoryRules()) != prepared.ruleCatalog)
      throw StateError('Category rules changed. Preview the statement again.');
    final preview = prepared.preview,
        selected = args['selectedRows'] as Set<int>,
        accepted = args['acceptedDuplicateRows'] as Set<int>;
    if (selected.isEmpty ||
        selected.any((n) => n < 1 || n > preview.rows.length) ||
        !selected.containsAll(accepted))
      throw ArgumentError('Select valid statement rows.');
    _ofxDestination(preview.accountId, prepared.statement);
    final receipts = _ofxReceipts(
          prepared.statement.sourceAccount,
          prepared.statement.transactions.map((r) => r.fitId),
        ),
        existing = _csvExisting(preview.accountId, preview.rows);
    var inserted = 0, skipped = 0;
    final statements = <PreparedStatement>[];
    try {
      final entry = db.prepare(_insertLedgerSql);
      statements.add(entry);
      final category = db.prepare(_recordCategorySql);
      statements.add(category);
      final receipt = db.prepare(
        'INSERT INTO ofx_import_rows(source_account,fit_id,account_id,ledger_id,financial_fingerprint) VALUES(?,?,?,?,?)',
      );
      statements.add(receipt);
      for (final row in preview.rows.where(
        (r) => selected.contains(r.recordNumber),
      )) {
        final source = prepared.statement.transactions[row.recordNumber - 1],
            fingerprint = _ofxFingerprint(
              prepared.statement.transactions[row.recordNumber - 1],
            );
        if (row.errors.isNotEmpty)
          throw StateError(
            'Resolve selected statement errors before importing.',
          );
        final prior = receipts[source.fitId];
        if (prior != null) {
          if (prior['account_id'] != preview.accountId ||
              prior['financial_fingerprint'] != fingerprint)
            throw StateError(
              'The bank ID conflicts with an earlier import. Nothing was imported.',
            );
          skipped++;
          continue;
        }
        if (!row.canImport)
          throw StateError(
            'Resolve selected row errors and classifications first.',
          );
        final signature = _csvSignature(
          _date(row.occurredOn!),
          row.amountMinor!,
          row.payee,
        );
        if ((existing[signature] ?? <String>{}).any(
          (id) => !(prepared.existingIds[signature] ?? <String>{}).contains(id),
        ))
          throw StateError(
            'Matching entries changed since preview. Preview again.',
          );
        if (row.duplicateCandidateCount > 0 &&
            !accepted.contains(row.recordNumber))
          throw StateError('Confirm possible duplicate rows before importing.');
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
          transferGroup: row.kind == FlowKind.transfer ? 'ofx:$id' : null,
          categoryOrigin: row.categoryOrigin,
          categoryRuleId: row.categoryRuleId,
          categoryRuleRevision: row.categoryRuleRevision,
          entryStatement: entry,
          categoryStatement: category,
        );
        receipt.execute([
          prepared.statement.sourceAccount,
          source.fitId,
          preview.accountId,
          id,
          fingerprint,
        ]);
        inserted++;
      }
    } finally {
      for (final statement in statements.reversed) {
        statement.close();
      }
    }
    return CsvImportResult(inserted: inserted, skippedReplay: skipped);
  });
}
