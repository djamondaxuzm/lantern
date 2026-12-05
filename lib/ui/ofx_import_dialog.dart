import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/csv_models.dart';
import '../domain/ofx_models.dart';
import '../domain/models.dart';
import '../local_files.dart';
import 'ui_components.dart';

Future<void> showOfxImportDialog(
  BuildContext context,
  AppController controller, {
  LocalFiles files = const LocalFiles(),
}) async {
  final result = await showDialog<CsvImportResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => OfxImportDialog(controller: controller, files: files),
  );
  if (context.mounted && result != null)
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Imported ${result.inserted} statement transactions. Reconcile the balance with your bank statement.',
        ),
      ),
    );
}

class OfxImportDialog extends StatefulWidget {
  const OfxImportDialog({
    super.key,
    required this.controller,
    this.files = const LocalFiles(),
  });
  final AppController controller;
  final LocalFiles files;
  @override
  State<OfxImportDialog> createState() => _OfxImportDialogState();
}

class _OfxImportDialogState extends State<OfxImportDialog> {
  OfxDocument? _document;
  OfxImportPreview? _preview;
  String? _statement, _account, _name, _error;
  bool _busy = false;
  int _page = 0;
  final _selected = <int>{}, _accepted = <int>{};
  final _classifications = <int, CsvRowClassification>{};
  AppController get c => widget.controller;
  @override
  void dispose() {
    if (_document case final old?)
      unawaited(c.discardOfxDocument(old.id).catchError((Object _) {}));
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
            RegExp(r'^(Bad state: |FormatException: |Invalid argument\(s\): )'),
            '',
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() => _work(() async {
    final file = await widget.files.open(
      title: 'Choose an OFX or QFX statement',
      extensions: const ['ofx', 'qfx'],
      maxBytes: 10 * 1024 * 1024,
    );
    if (file == null) return;
    try {
      final document = await c.inspectOfx(file.bytes);
      if (!mounted) {
        await c.discardOfxDocument(document.id);
        return;
      }
      if (_document case final old?) await c.discardOfxDocument(old.id);
      _document = document;
      _statement = document.statements.first.id;
      _name = file.name;
      _preview = null;
      _classifications.clear();
      _selected.clear();
      _accepted.clear();
      _account = null;
    } finally {
      file.bytes.fillRange(0, file.bytes.length, 0);
    }
  });
  Future<void> _review({bool retain = false}) async {
    if (_document == null || _statement == null || _account == null)
      throw const FormatException(
        'Choose a file, statement, and destination account first.',
      );
    final preview = await c.previewOfxImport(
      _document!,
      statementId: _statement!,
      accountId: _account!,
      classifications: _classifications,
    );
    if (!mounted) return;
    _preview = preview;
    if (!retain) _page = 0;
    final eligible = preview.rows
        .where(
          (r) =>
              r.canImport &&
              (r.duplicateCandidateCount == 0 ||
                  _accepted.contains(r.recordNumber)),
        )
        .map((r) => r.recordNumber)
        .toSet();
    if (retain) {
      _selected.removeWhere((n) => !eligible.contains(n));
    } else {
      _selected
        ..clear()
        ..addAll(eligible);
    }
  }

  Future<void> _toggle(CsvPreviewRow row, bool selected) async {
    if (!selected) {
      setState(() => _selected.remove(row.recordNumber));
      return;
    }
    if (row.duplicateCandidateCount > 0 &&
        !_accepted.contains(row.recordNumber)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Import a similar transaction?'),
          content: Text(
            '${row.payee} · ${formatMoney(row.amountMinor!)}\n\nA matching date, amount, and description already exists or repeats in this statement. Include only if this is a separate real transaction.',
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
      _accepted.add(row.recordNumber);
    }
    if (mounted) setState(() => _selected.add(row.recordNumber));
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700, maxHeight: 780),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Import a bank statement',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(_error!, style: const TextStyle(color: orange)),
                ),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_preview == null) ...[
                        const Text(
                          'Offline OFX/QFX banking statements only, in USD. Posting dates and signed amounts come directly from the file. Existing bank IDs are never imported twice or overwritten. Ambiguous payments and transfers require your classification.',
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _choose,
                          icon: const Icon(Icons.upload_file),
                          label: Text(_name ?? 'Choose OFX / QFX file'),
                        ),
                        if (_document != null) ...[
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            key: ValueKey('statement-$_statement'),
                            initialValue: _statement,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Statement account',
                            ),
                            items: _document!.statements
                                .map(
                                  (s) => DropdownMenuItem(
                                    value: s.id,
                                    child: Text(
                                      '${s.label} · ${s.transactions.length} transactions',
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: _busy
                                ? null
                                : (v) => setState(() {
                                    _statement = v;
                                    _classifications.clear();
                                  }),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            key: ValueKey('account-$_account'),
                            initialValue: _account,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Import into manual account',
                            ),
                            items: c.accounts
                                .where((a) => !a.isLinked)
                                .map(
                                  (a) => DropdownMenuItem(
                                    value: a.id,
                                    child: Text('${a.name} (${a.kind.name})'),
                                  ),
                                )
                                .toList(),
                            onChanged: _busy
                                ? null
                                : (v) => setState(() {
                                    _account = v;
                                    _classifications.clear();
                                  }),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Choose the corresponding existing manual account. Linked bank accounts cannot receive offline imports. This adds statement movements; it does not replace the opening balance.',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                        ],
                      ] else ...[
                        Text(
                          '${_selected.length} selected · ${_preview!.replayCount} already imported · ${_preview!.reviewCount} need classification · ${_preview!.errorCount} invalid',
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Positive adds to the account; negative subtracts. Transfers/card payments do not count as income or spending.',
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                      _selected
                                        ..clear()
                                        ..addAll(
                                          _preview!.rows
                                              .where(
                                                (r) =>
                                                    r.canImport &&
                                                    r.duplicateCandidateCount ==
                                                        0,
                                              )
                                              .map((r) => r.recordNumber),
                                        );
                                    }),
                              child: const Text('Select rows without warnings'),
                            ),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(_selected.clear),
                              child: const Text('Clear selection'),
                            ),
                          ],
                        ),
                        for (final row
                            in _preview!.rows.skip(_page * 25).take(25))
                          Container(
                            margin: const EdgeInsets.only(top: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              border: Border.all(color: line),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  value: _selected.contains(row.recordNumber),
                                  onChanged: _busy || !row.canImport
                                      ? null
                                      : (v) => _toggle(row, v ?? false),
                                  title: Text(
                                    row.payee.isEmpty
                                        ? 'Invalid statement row'
                                        : row.payee,
                                  ),
                                  subtitle: Text(
                                    '${formatDate(row.occurredOn!)} · ${formatMoney(row.amountMinor!)}',
                                  ),
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                ),
                                if (row.exactReplay)
                                  const Text(
                                    'Already imported (including entries later deleted).',
                                    style: TextStyle(
                                      color: muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                for (final error in row.errors)
                                  Text(
                                    error,
                                    style: const TextStyle(
                                      color: orange,
                                      fontSize: 12,
                                    ),
                                  ),
                                if (row.duplicateCandidateCount > 0)
                                  const Text(
                                    'Possible duplicate — excluded unless explicitly confirmed.',
                                    style: TextStyle(
                                      color: orange,
                                      fontSize: 12,
                                    ),
                                  ),
                                if (!row.exactReplay && row.errors.isEmpty)
                                  DropdownButtonFormField<FlowKind>(
                                    isExpanded: true,
                                    key: ValueKey(
                                      '${row.recordNumber}-${row.needsReview}-${row.kind}',
                                    ),
                                    initialValue: row.needsReview
                                        ? null
                                        : row.kind,
                                    decoration: InputDecoration(
                                      labelText: row.needsReview
                                          ? 'Choose classification to include'
                                          : 'Classification',
                                    ),
                                    items: const [
                                      DropdownMenuItem(
                                        value: FlowKind.income,
                                        child: Text('Income / income reversal'),
                                      ),
                                      DropdownMenuItem(
                                        value: FlowKind.expense,
                                        child: Text('Expense / refund'),
                                      ),
                                      DropdownMenuItem(
                                        value: FlowKind.transfer,
                                        child: Text(
                                          'Transfer / credit-card payment',
                                        ),
                                      ),
                                    ],
                                    onChanged: _busy
                                        ? null
                                        : (v) => _work(() async {
                                            _classifications[row.recordNumber] =
                                                CsvRowClassification(kind: v!);
                                            await _review(retain: true);
                                            if (mounted &&
                                                _preview!
                                                    .rows[row.recordNumber - 1]
                                                    .canImport &&
                                                row.duplicateCandidateCount ==
                                                    0)
                                              _selected.add(row.recordNumber);
                                          }),
                                  ),
                              ],
                            ),
                          ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            IconButton(
                              tooltip: 'Previous page',
                              onPressed: _busy || _page == 0
                                  ? null
                                  : () => setState(() => _page--),
                              icon: const Icon(Icons.chevron_left),
                            ),
                            Text(
                              'Page ${_page + 1} of ${(_preview!.rows.length / 25).ceil()}',
                            ),
                            IconButton(
                              tooltip: 'Next page',
                              onPressed:
                                  _busy ||
                                      (_page + 1) * 25 >= _preview!.rows.length
                                  ? null
                                  : () => setState(() => _page++),
                              icon: const Icon(Icons.chevron_right),
                            ),
                          ],
                        ),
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
                              _accepted.clear();
                            }),
                      child: const Text('Back'),
                    ),
                  FilledButton(
                    onPressed:
                        _busy ||
                            _document == null ||
                            (_preview != null && _selected.isEmpty)
                        ? null
                        : () => _work(() async {
                            if (_preview == null) {
                              await _review();
                            } else {
                              final result = await c.commitOfxImport(
                                _preview!.id,
                                selectedRows: Set.of(_selected),
                                acceptedDuplicateRows: _accepted.intersection(
                                  _selected,
                                ),
                              );
                              if (mounted) Navigator.pop(context, result);
                            }
                          }),
                    child: Text(
                      _preview == null
                          ? 'Review statement'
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
