import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/integrity_models.dart';
import '../domain/models.dart';
import 'ui_components.dart';

String _message(Object error) => error.toString().replaceFirst(
  RegExp(
    r'^(Bad state: |StateError: |FormatException: |Invalid argument\(s\): )',
  ),
  '',
);
String _decimal(int minor) =>
    '${minor < 0 ? '-' : ''}${minor.abs() ~/ 100}.${(minor.abs() % 100).toString().padLeft(2, '0')}';

Future<void> showTransferMatchDialog(
  BuildContext context,
  AppController controller,
  LedgerEntry entry,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _TransferMatchDialog(controller: controller, entry: entry),
);

class _TransferMatchDialog extends StatefulWidget {
  const _TransferMatchDialog({required this.controller, required this.entry});
  final AppController controller;
  final LedgerEntry entry;
  @override
  State<_TransferMatchDialog> createState() => _TransferMatchDialogState();
}

class _TransferMatchDialogState extends State<_TransferMatchDialog> {
  AppController get c => widget.controller;
  late final String _workspace;
  bool _busy = true;
  String? _error;
  List<TransferCandidate> _candidates = [];
  TransferMatchPreview? _preview;
  @override
  void initState() {
    super.initState();
    _workspace = c.databasePath;
    _load();
  }

  void _check() {
    if (_workspace != c.databasePath)
      throw StateError('The workspace changed. Reopen this dialog.');
  }

  Future<void> _load() async {
    try {
      _check();
      final rows = await c.transferCandidates(widget.entry.id);
      if (mounted) setState(() => _candidates = rows);
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(TransferCandidate candidate) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _check();
      final preview = await c.previewTransferMatch(
        widget.entry.id,
        candidate.entry.id,
      );
      if (mounted) setState(() => _preview = preview);
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    if (_busy || _preview == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _check();
      await c.confirmTransferMatch(_preview!.id);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted)
        setState(() {
          _error = _message(error);
          _preview = null;
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _entry(LedgerEntry entry) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          c.accountName(entry.accountId),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        Text('${entry.payee} · ${formatDate(entry.occurredOn)}'),
        Text(
          formatMoney(entry.amountMinor),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Match a transfer or card payment'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Confirm only when these are the two sides of the same movement between your own accounts. Equal amounts alone do not prove a match.',
                style: TextStyle(color: muted, height: 1.5),
              ),
              _entry(_preview?.first ?? widget.entry),
              const Divider(),
              if (_busy) const LinearProgressIndicator(),
              if (_preview case final preview?) ...[
                _entry(preview.second),
                const Text(
                  'Both entries will be classified as a transfer and excluded from income/spending. Their balances, bank amounts, and individual dates remain unchanged. No new entry will be created.',
                  style: TextStyle(height: 1.5),
                ),
              ] else ...[
                const Text(
                  'Possible other side · same amount, within 7 days',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                if (!_busy && _candidates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'No eligible match found. Import both accounts and check the dates/amounts, or leave the entry for later review.',
                    ),
                  ),
                for (final candidate in _candidates)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${c.accountName(candidate.entry.accountId)} · ${candidate.entry.payee}',
                    ),
                    subtitle: Text(
                      '${formatDate(candidate.entry.occurredOn)} · ${formatMoney(candidate.entry.amountMinor)}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _busy ? null : () => _select(candidate),
                  ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: const TextStyle(color: orange)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (_preview != null)
          TextButton(
            onPressed: _busy ? null : () => setState(() => _preview = null),
            child: const Text('Choose another'),
          ),
        if (_preview != null)
          FilledButton(
            onPressed: _busy ? null : _confirm,
            child: const Text('Confirm match'),
          ),
      ],
    ),
  );
}

Future<void> showTransactionSplitsDialog(
  BuildContext context,
  AppController controller,
  LedgerEntry entry,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _SplitsDialog(controller: controller, entry: entry),
);

class _SplitInput {
  _SplitInput(String category, int? amount)
    : category = TextEditingController(text: category),
      amount = TextEditingController(
        text: amount == null ? '' : _decimal(amount.abs()),
      );
  final TextEditingController category, amount;
  void dispose() {
    category.dispose();
    amount.dispose();
  }
}

class _SplitsDialog extends StatefulWidget {
  const _SplitsDialog({required this.controller, required this.entry});
  final AppController controller;
  final LedgerEntry entry;
  @override
  State<_SplitsDialog> createState() => _SplitsDialogState();
}

class _SplitsDialogState extends State<_SplitsDialog> {
  AppController get c => widget.controller;
  final _form = GlobalKey<FormState>();
  final _rows = <_SplitInput>[];
  late final String _workspace;
  TransactionSplitDetail? _detail;
  String? _error;
  bool _busy = true;
  @override
  void initState() {
    super.initState();
    _workspace = c.databasePath;
    _load();
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final detail = await c.getTransactionSplits(widget.entry.id);
      if (!mounted) return;
      _detail = detail;
      if (detail.splits.isEmpty) {
        _rows.addAll([
          _SplitInput(detail.entry.category, detail.entry.amountMinor),
          _SplitInput('', null),
        ]);
      } else {
        _rows.addAll(
          detail.splits.map((s) => _SplitInput(s.category, s.amountMinor)),
        );
      }
    } catch (error) {
      _error = _message(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int? get _sum {
    var sum = 0;
    try {
      for (final row in _rows) {
        sum += parseMoneyMinor(row.amount.text);
      }
      return sum;
    } catch (_) {
      return null;
    }
  }

  Future<void> _save({bool clear = false}) async {
    if (_busy || _detail == null || (!clear && !_form.currentState!.validate()))
      return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_workspace != c.databasePath)
        throw StateError('The workspace changed. Reopen this dialog.');
      if (clear) {
        await c.clearTransactionSplits(widget.entry.id);
      } else {
        final sign = _detail!.entry.amountMinor.sign;
        final splits = _rows
            .map(
              (row) => TransactionSplit(
                category: row.category.text.trim(),
                amountMinor: parseMoneyMinor(row.amount.text) * sign,
              ),
            )
            .toList();
        if (splits.fold<int>(0, (sum, split) => sum + split.amountMinor) !=
            _detail!.entry.amountMinor)
          throw const FormatException(
            'The category amounts must add up exactly to the transaction total.',
          );
        await c.setTransactionSplits(widget.entry.id, splits);
      }
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Split categories'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${detail?.entry.payee ?? widget.entry.payee} · ${formatMoney(detail?.entry.amountMinor ?? widget.entry.amountMinor)}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Enter positive category amounts. Lantern keeps the original transaction’s direction and total; these allocations do not create additional transactions.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  if (_busy) const LinearProgressIndicator(),
                  if (detail?.isCurrent == false)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        'The transaction changed. Until this split is repaired, reports use the original transaction’s category and full amount.',
                        style: TextStyle(color: orange),
                      ),
                    ),
                  const SizedBox(height: 16),
                  for (var i = 0; i < _rows.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        children: [
                          TextFormField(
                            controller: _rows[i].category,
                            key: ValueKey('split-category-$i'),
                            enabled: !_busy,
                            maxLength: 80,
                            decoration: InputDecoration(
                              labelText: 'Category ${i + 1}',
                            ),
                            validator: (v) => v == null || v.trim().isEmpty
                                ? 'Enter a category.'
                                : null,
                          ),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _rows[i].amount,
                                  key: ValueKey('split-amount-$i'),
                                  enabled: !_busy,
                                  decoration: const InputDecoration(
                                    labelText: 'Amount',
                                    prefixText: '\$ ',
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  validator: (v) {
                                    try {
                                      if (parseMoneyMinor(v ?? '') <= 0)
                                        return 'Use a positive amount.';
                                    } catch (_) {
                                      return 'Enter an amount such as 12.50.';
                                    }
                                    return null;
                                  },
                                ),
                              ),
                              IconButton(
                                tooltip: 'Remove category ${i + 1}',
                                onPressed: _busy || _rows.length <= 2
                                    ? null
                                    : () {
                                        final row = _rows.removeAt(i);
                                        setState(() {});
                                        WidgetsBinding.instance
                                            .addPostFrameCallback(
                                              (_) => row.dispose(),
                                            );
                                      },
                                icon: const Icon(Icons.remove_circle_outline),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  TextButton.icon(
                    onPressed: _busy || _rows.length >= 50
                        ? null
                        : () =>
                              setState(() => _rows.add(_SplitInput('', null))),
                    icon: const Icon(Icons.add),
                    label: const Text('Add category'),
                  ),
                  if (detail != null && _sum != null)
                    Text(
                      'Remaining to allocate: ${formatMoney(detail.entry.amountMinor.abs() - _sum!)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: detail.entry.amountMinor.abs() == _sum
                            ? teal
                            : orange,
                      ),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: orange),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          if (detail?.splits.isNotEmpty == true)
            TextButton(
              onPressed: _busy ? null : () => _save(clear: true),
              child: const Text('Remove split'),
            ),
          FilledButton(
            onPressed: _busy || detail == null ? null : () => _save(),
            child: const Text('Save split'),
          ),
        ],
      ),
    );
  }
}
