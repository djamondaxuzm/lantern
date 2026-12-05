import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/csv_models.dart';
import '../domain/csv_profile.dart';
import '../domain/models.dart';
import '../local_files.dart';
import 'ui_components.dart';
import 'export_receipt.dart';

Future<void> showCsvImportDialog(
  BuildContext context,
  AppController controller, {
  LocalFiles files = const LocalFiles(),
}) async {
  if (controller.accounts.every((account) => account.isLinked)) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Add a manual account first. CSV history cannot be added to a bank-linked account.',
        ),
      ),
    );
    return;
  }
  final result = await showDialog<CsvImportResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => CsvImportDialog(controller: controller, files: files),
  );
  if (context.mounted && result != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Imported ${result.inserted} transactions. Check the account balance against your statement.',
        ),
      ),
    );
  }
}

class CsvImportDialog extends StatefulWidget {
  const CsvImportDialog({
    super.key,
    required this.controller,
    this.files = const LocalFiles(),
  });
  final AppController controller;
  final LocalFiles files;
  @override
  State<CsvImportDialog> createState() => _CsvImportDialogState();
}

class _CsvImportDialogState extends State<CsvImportDialog> {
  AppController get c => widget.controller;
  CsvDocument? _document;
  CsvImportPreview? _preview;
  Uint8List? _bytes;
  String? _fileName, _account, _error;
  String _delimiter = ',';
  CsvDateFormat _dateFormat = CsvDateFormat.us;
  int _date = -1,
      _payee = -1,
      _amount = -1,
      _debit = -1,
      _credit = -1,
      _category = -1,
      _note = -1,
      _kind = -1,
      _status = -1;
  bool _separateAmounts = false, _invert = false, _busy = false;
  int _page = 0;
  final _selected = <int>{};
  final _acceptedDuplicates = <int>{};
  final _classifications = <int, CsvRowClassification>{};
  List<CsvMappingProfile> _profiles = [];
  String? _profileId;
  static const _pageSize = 25;

  @override
  void initState() {
    super.initState();
    final manual = c.accounts.where((a) => !a.isLinked);
    if (manual.isNotEmpty) _account = manual.first.id;
  }

  @override
  void dispose() {
    final document = _document;
    if (document != null)
      unawaited(c.discardCsvDocument(document.id).catchError((Object _) {}));
    _bytes?.fillRange(0, _bytes!.length, 0);
    super.dispose();
  }

  Future<void> _work(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted)
        setState(
          () => _error = error.toString().replaceFirst(
            RegExp(r'^(Bad state: |FormatException: )'),
            '',
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseFile() => _work(() async {
    final file = await widget.files.open(
      title: 'Choose a bank CSV statement',
      extensions: const ['csv', 'tsv', 'txt'],
      maxBytes: 10 * 1024 * 1024,
    );
    if (file == null || !mounted) return;
    _bytes?.fillRange(0, _bytes!.length, 0);
    _bytes = file.bytes;
    _fileName = file.name;
    await _inspect();
  });

  Future<void> _inspect() async {
    if (_bytes == null) return;
    if (_document case final old?) await c.discardCsvDocument(old.id);
    _document = null;
    _preview = null;
    _selected.clear();
    _acceptedDuplicates.clear();
    _classifications.clear();
    final document = await c.inspectCsv(_bytes!, delimiter: _delimiter);
    if (!mounted) {
      await c.discardCsvDocument(document.id);
      return;
    }
    _document = document;
    _profileId = null;
    int find(List<String> candidates) => document.headers.indexWhere(
      (header) => candidates.contains(header.trim().toLowerCase()),
    );
    _date = find(['date', 'transaction date', 'posting date', 'posted date']);
    _payee = find(['payee', 'description', 'merchant', 'name']);
    _amount = find(['amount', 'transaction amount']);
    _debit = find(['debit', 'debits', 'withdrawal', 'withdrawals']);
    _credit = find(['credit', 'credits', 'deposit', 'deposits']);
    _category = find(['category']);
    _note = find(['note', 'notes']);
    _kind = find(['kind']);
    _status = find(['status']);
    _separateAmounts = _amount < 0 && (_debit >= 0 || _credit >= 0);
    if (find(['lantern csv version']) >= 0) _dateFormat = CsvDateFormat.iso;
    try {
      _profiles = await c.listCsvProfiles();
    } catch (_) {
      // A damaged optional profile must not preserve old column indices or
      // prevent a fresh, explicitly reviewed manual mapping.
      _profiles = [];
      _error = 'Saved mappings could not be read. Map this file manually. Existing profiles were preserved.';
    }
  }

  CsvColumnMapping get _mapping => CsvColumnMapping(
    dateColumn: _date,
    payeeColumn: _payee,
    dateFormat: _dateFormat,
    amountColumn: _separateAmounts ? null : _amount,
    debitColumn: _separateAmounts && _debit >= 0 ? _debit : null,
    creditColumn: _separateAmounts && _credit >= 0 ? _credit : null,
    invertSignedAmounts: !_separateAmounts && _invert,
    categoryColumn: _category < 0 ? null : _category,
    noteColumn: _note < 0 ? null : _note,
    kindColumn: _kind < 0 ? null : _kind,
    statusColumn: _status < 0 ? null : _status,
  );

  Future<void> _loadProfile(String id) => _work(() async {
    final profile = _profiles.singleWhere((p) => p.id == id);
    if (_delimiter != profile.delimiter) {
      _delimiter = profile.delimiter;
      await _inspect();
    }
    final mapping = profile.resolve(_document!.headers);
    if (!mounted) return;
    setState(() {
      _profileId = id;
      _date = mapping.dateColumn;
      _payee = mapping.payeeColumn;
      _dateFormat = mapping.dateFormat;
      _amount = mapping.amountColumn ?? -1;
      _debit = mapping.debitColumn ?? -1;
      _credit = mapping.creditColumn ?? -1;
      _category = mapping.categoryColumn ?? -1;
      _note = mapping.noteColumn ?? -1;
      _kind = mapping.kindColumn ?? -1;
      _status = mapping.statusColumn ?? -1;
      _invert = mapping.invertSignedAmounts;
      _separateAmounts = mapping.amountColumn == null;
      _preview = null;
      _classifications.clear();
      _selected.clear();
      _acceptedDuplicates.clear();
    });
  });
  Future<void> _saveProfile() => _work(() async {
    final input = TextEditingController();
    String? name;
    try {
      name = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Save column mapping'),
          content: TextField(
            controller: input,
            maxLength: 60,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Profile name (for example, bank checking)',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, input.text),
              child: const Text('Save mapping'),
            ),
          ],
        ),
      );
    } finally {
      input.dispose();
    }
    if (name == null || !mounted) return;
    await c.saveCsvProfile(
      CsvMappingProfile.capture(
        name: name,
        delimiter: _delimiter,
        headers: _document!.headers,
        mapping: _mapping,
      ),
    );
    final profiles = await c.listCsvProfiles();
    if (mounted)
      setState(() {
        _profiles = profiles;
        _profileId = profiles.singleWhere((p) => p.name == name!.trim()).id;
      });
  });
  Future<void> _deleteProfile() => _work(() async {
    final id = _profileId;
    if (id == null) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete saved mapping?'),
        content: const Text(
          'This removes only the column choices. Imported transactions are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete mapping'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await c.deleteCsvProfile(id);
    final profiles = await c.listCsvProfiles();
    if (mounted)
      setState(() {
        _profiles = profiles;
        _profileId = null;
      });
  });

  Future<void> _makePreview({bool retain = false, int? newlyClassified}) async {
    if (_document == null || _account == null)
      throw const FormatException('Choose a file and account first.');
    if (_date < 0 ||
        _payee < 0 ||
        (!_separateAmounts && _amount < 0) ||
        (_separateAmounts && _debit < 0 && _credit < 0)) {
      throw const FormatException(
        'Choose the date, description, and amount columns.',
      );
    }
    final preview = await c.previewCsvImport(
      _document!,
      accountId: _account!,
      mapping: _mapping,
      classifications: _classifications,
    );
    if (!mounted) return;
    final eligible = preview.rows
        .where(
          (r) =>
              r.canImport &&
              (r.duplicateCandidateCount == 0 ||
                  _acceptedDuplicates.contains(r.recordNumber)),
        )
        .map((r) => r.recordNumber)
        .toSet();
    if (retain) {
      _selected.removeWhere((id) => !eligible.contains(id));
      if (newlyClassified != null && eligible.contains(newlyClassified))
        _selected.add(newlyClassified);
    } else {
      _selected
        ..clear()
        ..addAll(eligible);
      _page = 0;
    }
    _preview = preview;
  }

  Future<void> _toggle(CsvPreviewRow row, bool selected) async {
    if (!selected) {
      setState(() => _selected.remove(row.recordNumber));
      return;
    }
    if (row.duplicateCandidateCount > 0 &&
        !_acceptedDuplicates.contains(row.recordNumber)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Import a similar transaction?'),
          content: Text(
            '${row.payee} · ${formatMoney(row.amountMinor!)}\n\nA transaction with the same date, amount, and description already exists or appears in this file. Only include this row if it is a separate real transaction.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep excluded'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Import this row'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      _acceptedDuplicates.add(row.recordNumber);
    }
    if (mounted) setState(() => _selected.add(row.recordNumber));
  }

  Future<void> _commit() => _work(() async {
    final result = await c.commitCsvImport(
      _preview!.id,
      selectedRows: Set.of(_selected),
      acceptedDuplicateRows: _acceptedDuplicates.intersection(_selected),
    );
    if (mounted) Navigator.pop(context, result);
  });

  Widget _column(
    String label,
    int value,
    void Function(int) change, {
    bool optional = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: DropdownButtonFormField<int>(
      key: ValueKey('$label-$value-${_document?.id}'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        DropdownMenuItem(
          value: -1,
          child: Text(optional ? 'Not included' : 'Choose column'),
        ),
        for (var i = 0; i < (_document?.headers.length ?? 0); i++)
          DropdownMenuItem(
            value: i,
            child: Text(
              '${i + 1}. ${_document!.headers[i]}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _busy ? null : (v) => setState(() => change(v!)),
    ),
  );

  List<Widget> _mappingFields() => [
    Text(
      '${_document!.rowCount} records · $_fileName',
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
    const SizedBox(height: 14),
    if (_profiles.isNotEmpty)
      DropdownButtonFormField<String>(
        key: ValueKey('profile-$_profileId-${_document!.id}'),
        initialValue: _profiles.any((p) => p.id == _profileId)
            ? _profileId
            : null,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Saved column mapping (this workspace)',
        ),
        items: _profiles
            .map((p) => DropdownMenuItem(value: p.id, child: Text(p.name)))
            .toList(),
        onChanged: _busy ? null : (value) => _loadProfile(value!),
      ),
    Wrap(
      spacing: 8,
      children: [
        TextButton(
          onPressed: _busy ? null : _saveProfile,
          child: const Text('Save current mapping'),
        ),
        if (_profileId != null)
          TextButton(
            onPressed: _busy ? null : _deleteProfile,
            child: const Text('Delete saved mapping'),
          ),
      ],
    ),
    const Text(
      'Saved mappings match column names, even if their order changes. Every file still needs a preview before import.',
      style: TextStyle(color: muted, fontSize: 12),
    ),
    const SizedBox(height: 12),
    DropdownButtonFormField<String>(
      initialValue: _account,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Import into account'),
      items: c.accounts
          .where((a) => !a.isLinked)
          .map((a) => DropdownMenuItem(value: a.id, child: Text(a.name)))
          .toList(),
      onChanged: _busy ? null : (value) => setState(() => _account = value),
    ),
    const SizedBox(height: 12),
    const Text(
      'Import adds statement movements. If your opening balance was today’s balance, use Update balance afterward to reconcile it with the statement.',
      style: TextStyle(color: muted, fontSize: 12),
    ),
    const SizedBox(height: 18),
    _column('Date column', _date, (v) => _date = v),
    DropdownButtonFormField<CsvDateFormat>(
      key: ValueKey(_dateFormat),
      initialValue: _dateFormat,
      decoration: const InputDecoration(labelText: 'Date format in this file'),
      items: const [
        DropdownMenuItem(
          value: CsvDateFormat.us,
          child: Text('MM/DD/YYYY — US'),
        ),
        DropdownMenuItem(
          value: CsvDateFormat.eu,
          child: Text('DD/MM/YYYY — day first'),
        ),
        DropdownMenuItem(
          value: CsvDateFormat.iso,
          child: Text('YYYY-MM-DD — ISO'),
        ),
      ],
      onChanged: _busy ? null : (value) => setState(() => _dateFormat = value!),
    ),
    const SizedBox(height: 12),
    _column('Description column', _payee, (v) => _payee = v),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Separate debit and credit columns'),
      value: _separateAmounts,
      onChanged: _busy ? null : (v) => setState(() => _separateAmounts = v),
    ),
    if (_separateAmounts) ...[
      _column('Debit / money out', _debit, (v) => _debit = v, optional: true),
      _column('Credit / money in', _credit, (v) => _credit = v, optional: true),
    ] else ...[
      _column('Signed amount column', _amount, (v) => _amount = v),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Positive amounts mean money out'),
        subtitle: const Text(
          'Use this for statements that show purchases as positive charges.',
        ),
        value: _invert,
        onChanged: _busy ? null : (v) => setState(() => _invert = v),
      ),
    ],
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Optional columns'),
      children: [
        _column('Category', _category, (v) => _category = v, optional: true),
        _column('Note', _note, (v) => _note = v, optional: true),
        _column(
          'Kind (income / expense / transfer)',
          _kind,
          (v) => _kind = v,
          optional: true,
        ),
        _column(
          'Status (posted / pending)',
          _status,
          (v) => _status = v,
          optional: true,
        ),
      ],
    ),
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('File sample'),
      children: [
        for (final row in _document!.sampleRows)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                row.join(' | '),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
      ],
    ),
  ];

  String _kindLabel(FlowKind kind, int amount) => switch (kind) {
    FlowKind.income => amount < 0 ? 'Income reversal' : 'Income',
    FlowKind.expense => amount > 0 ? 'Refund' : 'Expense',
    FlowKind.transfer => 'Transfer / card payment',
  };

  List<Widget> _previewFields() {
    final preview = _preview!;
    final pageCount = (preview.rows.length / _pageSize).ceil();
    return [
      Text(
        '${_selected.length} selected · ${preview.replayCount} already imported · ${preview.reviewCount} need classification · ${preview.errorCount} invalid',
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      const Text(
        'Positive values add to the account; negative values subtract. Transfers and card payments are excluded from income and spending.',
        style: TextStyle(color: muted, fontSize: 12),
      ),
      Wrap(
        spacing: 10,
        children: [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _selected
                      ..clear()
                      ..addAll(
                        preview.rows
                            .where(
                              (r) =>
                                  r.canImport && r.duplicateCandidateCount == 0,
                            )
                            .map((r) => r.recordNumber),
                      );
                  }),
            child: const Text('Select rows without warnings'),
          ),
          TextButton(
            onPressed: _busy ? null : () => setState(_selected.clear),
            child: const Text('Clear selection'),
          ),
        ],
      ),
      for (final row in preview.rows.skip(_page * _pageSize).take(_pageSize))
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: line),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: _selected.contains(row.recordNumber),
                    onChanged: _busy || !row.canImport
                        ? null
                        : (v) => _toggle(row, v ?? false),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Row ${row.recordNumber} · ${row.occurredOn == null ? 'Invalid date' : formatDate(row.occurredOn!)}',
                          style: const TextStyle(fontSize: 11, color: muted),
                        ),
                        Text(
                          row.payee.isEmpty ? '(No description)' : row.payee,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (row.amountMinor != null)
                          Text(
                            formatMoney(row.amountMinor!),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (row.exactReplay)
                const Text(
                  'This exact file row was already imported.',
                  style: TextStyle(color: muted, fontSize: 12),
                )
              else if (row.errors.isNotEmpty)
                Text(
                  row.errors.join(' '),
                  style: const TextStyle(color: orange, fontSize: 12),
                )
              else ...[
                if (row.duplicateCandidateCount > 0)
                  const Text(
                    'Possible duplicate — excluded until you confirm it is separate.',
                    style: TextStyle(color: orange, fontSize: 12),
                  ),
                if (row.needsReview)
                  const Text(
                    'Choose the correct kind before importing.',
                    style: TextStyle(color: orange, fontSize: 12),
                  ),
                DropdownButton<FlowKind>(
                  value: row.needsReview ? null : row.kind,
                  isExpanded: true,
                  hint: const Text('Classify this transaction'),
                  items: FlowKind.values
                      .map(
                        (kind) => DropdownMenuItem(
                          value: kind,
                          child: Text(_kindLabel(kind, row.amountMinor ?? 0)),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (kind) {
                          if (kind != null)
                            _work(() async {
                              _classifications[row.recordNumber] =
                                  CsvRowClassification(kind: kind);
                              await _makePreview(
                                retain: true,
                                newlyClassified: row.recordNumber,
                              );
                            });
                        },
                ),
                Text(
                  '${row.category}${row.isPending ? ' · Pending' : ''}',
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      if (pageCount > 1)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: 'Previous rows',
              onPressed: _busy || _page == 0
                  ? null
                  : () => setState(() => _page--),
              icon: const Icon(Icons.chevron_left),
            ),
            Text('Page ${_page + 1} of $pageCount'),
            IconButton(
              tooltip: 'Next rows',
              onPressed: _busy || _page >= pageCount - 1
                  ? null
                  : () => setState(() => _page++),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 820),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _preview == null ? 'Import bank CSV' : 'Review transactions',
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(_error!, style: const TextStyle(color: orange)),
                ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_preview != null)
                        ..._previewFields()
                      else ...[
                        const Text(
                          'Choose a downloaded bank statement. Nothing is imported until you review and confirm.',
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _chooseFile,
                          icon: const Icon(Icons.upload_file),
                          label: Text(
                            _fileName == null
                                ? 'Choose CSV file'
                                : 'Choose another file',
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: _delimiter,
                          decoration: const InputDecoration(
                            labelText: 'Separator',
                          ),
                          items: const [
                            DropdownMenuItem(value: ',', child: Text('Comma')),
                            DropdownMenuItem(
                              value: ';',
                              child: Text('Semicolon'),
                            ),
                            DropdownMenuItem(value: '\t', child: Text('Tab')),
                          ],
                          onChanged: _busy
                              ? null
                              : (v) => _work(() async {
                                  _delimiter = v!;
                                  await _inspect();
                                }),
                        ),
                        const SizedBox(height: 16),
                        if (_document != null) ..._mappingFields(),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  if (_preview != null)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _preview = null;
                              _classifications.clear();
                              _acceptedDuplicates.clear();
                            }),
                      child: const Text('Back to columns'),
                    ),
                  FilledButton(
                    onPressed:
                        _busy ||
                            _document == null ||
                            (_preview != null && _selected.isEmpty)
                        ? null
                        : _preview == null
                        ? () => _work(() => _makePreview())
                        : _commit,
                    child: Text(
                      _preview == null
                          ? 'Review import'
                          : 'Import ${_selected.length} selected',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> exportTransactionsCsv(
  BuildContext context,
  AppController controller, {
  LocalFiles files = const LocalFiles(),
}) async {
  Uint8List? bytes;
  try {
    bytes = await controller.exportCsv();
    if (!context.mounted) return;
    final saved = await files.save(
      name: 'Lantern-transactions.csv',
      bytes: bytes,
      mimeType: 'text/csv',
    );
    if (context.mounted && saved != null) {
      showExportReceipt(
        context,
        saved,
        'CSV saved for the current date, account, and search filters. CSV files are not encrypted.',
      );
    }
  } catch (error) {
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.toString())));
  } finally {
    bytes?.fillRange(0, bytes.length, 0);
  }
}
