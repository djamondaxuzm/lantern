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

String _historyTime(DateTime value) {
  final local = value.toLocal();
  return '${formatDate(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}:${local.second.toString().padLeft(2, '0')}';
}

Future<void> showIntegrityPage(
  BuildContext context,
  AppController controller, {
  int initialTab = 0,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        IntegrityPage(controller: controller, initialTab: initialTab),
  ),
);

class IntegrityPage extends StatefulWidget {
  const IntegrityPage({
    super.key,
    required this.controller,
    this.initialTab = 0,
  });
  final AppController controller;
  final int initialTab;
  @override
  State<IntegrityPage> createState() => _IntegrityPageState();
}

class _IntegrityPageState extends State<IntegrityPage> {
  AppController get c => widget.controller;
  late final String _workspace;
  List<SavedReconciliation> _statements = [];
  List<MatchedTransfer> _matches = [];
  List<ChangeHistoryEntry> _history = [];
  bool _loading = true,
      _busy = false,
      _moreHistory = false,
      _moreStatements = false,
      _moreMatches = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _workspace = c.databasePath;
    _reload();
  }

  void _checkWorkspace() {
    if (c.databasePath != _workspace)
      throw StateError('The workspace changed. Close this page and reopen it.');
  }

  Future<void> _reload() async {
    if (mounted)
      setState(() {
        _loading = true;
        _error = null;
      });
    try {
      _checkWorkspace();
      final result = await Future.wait<Object>([
        c.listReconciliations(),
        c.listTransferMatches(),
        c.listChangeHistory(),
      ]);
      _checkWorkspace();
      if (!mounted) return;
      setState(() {
        _statements = result[0] as List<SavedReconciliation>;
        _matches = result[1] as List<MatchedTransfer>;
        _history = result[2] as List<ChangeHistoryEntry>;
        _moreStatements = _statements.length == 50;
        _moreMatches = _matches.length == 50;
        _moreHistory = _history.length == 50;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(
    Future<void> Function() action, {
    bool reload = true,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _checkWorkspace();
      await action();
      if (reload) await _reload();
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String message, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;
  Widget _loadMore(bool show, Future<void> Function() action) => !show
      ? const SizedBox.shrink()
      : Center(
          child: TextButton(
            onPressed: _busy ? null : () => _act(action, reload: false),
            child: const Text('Load more'),
          ),
        );
  Widget _page(List<Widget> children) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(_error!, style: const TextStyle(color: orange)),
        ),
      ...children,
    ],
  );
  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    initialIndex: widget.initialTab,
    child: Scaffold(
      backgroundColor: canvas,
      appBar: AppBar(
        title: const Text('Check & history'),
        actions: [
          IconButton(
            tooltip: 'Refresh checks',
            onPressed: _busy || _loading ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: const TabBar(
          isScrollable: true,
          tabs: [
            Tab(text: 'Statements'),
            Tab(text: 'Matched transfers'),
            Tab(text: 'Change history'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              children: [
                _page([
                  const Text(
                    'Compare a statement’s opening balance and posted activity with its closing balance. This checks the period you choose; it never adds a balancing transaction.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _busy || c.accounts.isEmpty
                          ? null
                          : () => _act(() async {
                              await showReconciliationDialog(context, c);
                            }),
                      icon: const Icon(Icons.fact_check_outlined),
                      label: const Text('Check a statement'),
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (_statements.isEmpty)
                    const EmptyState(
                      title: 'No verified statements yet',
                      message: 'Use the dates and balances printed on your bank or credit-card statement.',
                    ),
                  for (final saved in _statements)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              c.accountName(saved.statement.accountId),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${formatDate(saved.statement.startOn)} – ${formatDate(saved.statement.asOf)}',
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Closing balance ${formatMoney(saved.statement.statementBalanceMinor)}',
                            ),
                            const SizedBox(height: 8),
                            Text(
                              saved.isCurrent
                                  ? 'Verified · recorded activity is unchanged'
                                  : 'Needs recheck · recorded activity changed',
                              style: TextStyle(
                                color: saved.isCurrent ? teal : orange,
                              ),
                            ),
                            if (saved.note.isNotEmpty) Text(saved.note),
                            if (!saved.isCurrent)
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _act(() async {
                                        await showReconciliationDialog(
                                          context,
                                          c,
                                          previous: saved.statement,
                                        );
                                      }),
                                child: const Text('Recheck statement'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  _loadMore(_moreStatements, () async {
                    final rows = await c.listReconciliations(
                      offset: _statements.length,
                    );
                    _statements = [..._statements, ...rows];
                    _moreStatements = rows.length == 50;
                  }),
                ]),
                _page([
                  const Text(
                    'In Transactions, open an entry’s menu and choose “Match transfer”. You review both sides before they are paired. Dates and amounts from the bank remain intact.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  if (_matches.isEmpty)
                    const EmptyState(
                      title: 'No reviewed matches yet',
                      message: 'Matching links existing entries from two different accounts. It does not create another payment.',
                    ),
                  for (final match in _matches)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${formatMoney(match.amountMinor)} · matched ${formatDate(match.matchedAt.toLocal())}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              match.first == null
                                  ? match.firstLabel
                                  : '${c.accountName(match.first!.accountId)} · ${match.first!.payee}',
                            ),
                            Text(
                              match.second == null
                                  ? match.secondLabel
                                  : '${c.accountName(match.second!.accountId)} · ${match.second!.payee}',
                            ),
                            const SizedBox(height: 8),
                            Text(
                              match.isCurrent
                                  ? 'Both sides are still consistent.'
                                  : 'Inactive · ${match.invalidReason ?? 'The source entries changed.'}',
                              style: TextStyle(
                                color: match.isCurrent ? teal : orange,
                              ),
                            ),
                            if (match.isCurrent)
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        if (await _confirm(
                                          'Remove this match?',
                                          'The existing transactions will remain. Their previous classifications will be restored when safe; changed bank entries may need review.',
                                          'Remove match',
                                        )) {
                                          await _act(
                                            () => c.unmatchTransfer(match.id),
                                          );
                                        }
                                      },
                                child: const Text('Remove match'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  _loadMore(_moreMatches, () async {
                    final rows = await c.listTransferMatches(
                      offset: _matches.length,
                    );
                    _matches = [..._matches, ...rows];
                    _moreMatches = rows.length == 50;
                  }),
                ]),
                _page([
                  const Text(
                    'Undo applies only when the affected records have not changed or gained conflicting dependencies. Bank-owned facts are never overwritten. Import receipts remain, so an undone import will not silently return on replay.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  if (_history.isEmpty)
                    const EmptyState(
                      title: 'No recorded changes yet',
                      message: 'Supported changes made in this version will appear here. Older activity is not reconstructed.',
                    ),
                  for (final change in _history)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              change.label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${_historyTime(change.createdAt)} · ${change.entryCount} affected ${change.entryCount == 1 ? 'entry' : 'entries'}',
                            ),
                            if (change.undoneAt != null)
                              const Text(
                                'Undone',
                                style: TextStyle(color: muted),
                              ),
                            if (change.undoAvailable && change.undoneAt == null)
                              TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        if (await _confirm(
                                          'Undo this change?',
                                          '${change.label}\n\nLantern will check the affected records again before undoing. If they have changed, nothing will be overwritten.',
                                          'Undo change',
                                        ))
                                          await _act(() async {
                                            await c.undoChange(change.id);
                                          });
                                      },
                                icon: const Icon(Icons.undo),
                                label: const Text('Undo change'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  _loadMore(_moreHistory, () async {
                    final rows = await c.listChangeHistory(
                      offset: _history.length,
                    );
                    _history = [..._history, ...rows];
                    _moreHistory = rows.length == 50;
                  }),
                ]),
              ],
            ),
    ),
  );
}

Future<void> showReconciliationDialog(
  BuildContext context,
  AppController controller, {
  ReconciliationPreview? previous,
  String? accountId,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _ReconciliationDialog(
    controller: controller,
    previous: previous,
    accountId: accountId,
  ),
);

class _ReconciliationDialog extends StatefulWidget {
  const _ReconciliationDialog({
    required this.controller,
    this.previous,
    this.accountId,
  });
  final AppController controller;
  final ReconciliationPreview? previous;
  final String? accountId;
  @override
  State<_ReconciliationDialog> createState() => _ReconciliationDialogState();
}

class _ReconciliationDialogState extends State<_ReconciliationDialog> {
  AppController get c => widget.controller;
  final _form = GlobalKey<FormState>();
  final _opening = TextEditingController(),
      _closing = TextEditingController(),
      _note = TextEditingController();
  late String _account, _workspace;
  late DateTime _start, _end;
  bool _busy = false;
  String? _error;
  ReconciliationPreview? _preview;
  @override
  void initState() {
    super.initState();
    _workspace = c.databasePath;
    final previous = widget.previous;
    _account = previous?.accountId ?? widget.accountId ?? c.accounts.first.id;
    _start = previous?.startOn ?? DateTime(c.now.year, c.now.month);
    _end = previous?.asOf ?? calendarDate(c.now);
    if (previous != null) {
      _opening.text = (previous.openingBalanceMinor / 100).toStringAsFixed(2);
      _closing.text = (previous.statementBalanceMinor / 100).toStringAsFixed(2);
    }
  }

  @override
  void dispose() {
    _opening.dispose();
    _closing.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _money(String? text) {
    try {
      parseMoneyMinor(text ?? '');
      return null;
    } catch (_) {
      return 'Enter a signed amount, e.g. -125.50.';
    }
  }

  Future<void> _date(bool opening) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: opening ? _start : _end,
      firstDate: DateTime(1900),
      lastDate: calendarDate(c.now),
    );
    if (picked != null && mounted)
      setState(() {
        if (opening) {
          _start = picked;
        } else {
          _end = picked;
        }
        _preview = null;
      });
  }

  Future<void> _run(bool save) async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_workspace != c.databasePath)
        throw StateError('The workspace changed. Reopen this dialog.');
      if (_start.isAfter(_end))
        throw const FormatException(
          'The statement end date must be on or after its start date.',
        );
      if (save) {
        final preview = _preview;
        if (preview == null || !preview.balancesMatch)
          throw StateError(
            'Check the statement and resolve its difference first.',
          );
        await c.saveReconciliation(preview.id, note: _note.text.trim());
        if (mounted) Navigator.pop(context);
      } else {
        final result = await c.previewReconciliation(
          accountId: _account,
          startOn: _start,
          asOf: _end,
          openingBalanceMinor: parseMoneyMinor(_opening.text),
          statementBalanceMinor: parseMoneyMinor(_closing.text),
        );
        if (mounted) setState(() => _preview = result);
      }
    } catch (error) {
      if (mounted)
        setState(() {
          _error = _message(error);
          if (save) _preview = null;
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Check a statement'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Enter the statement’s own dates and balances. For credit-card debt, use negative balances. Opening balance means the balance immediately before this period starts.',
                  style: TextStyle(color: muted, height: 1.5),
                ),
                const SizedBox(height: 18),
                DropdownButtonFormField<String>(
                  initialValue: _account,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Account'),
                  items: [
                    for (final a in c.accounts)
                      DropdownMenuItem(
                        value: a.id,
                        child: Text(a.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          _account = v!;
                          _preview = null;
                        }),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _date(true),
                      child: Text('Start ${formatDate(_start)}'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _date(false),
                      child: Text('End ${formatDate(_end)}'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _opening,
                  key: const ValueKey('statement-opening'),
                  enabled: !_busy,
                  validator: _money,
                  decoration: const InputDecoration(
                    labelText: 'Statement opening balance',
                    prefixText: '\$ ',
                  ),
                  onChanged: (_) => setState(() => _preview = null),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _closing,
                  key: const ValueKey('statement-closing'),
                  enabled: !_busy,
                  validator: _money,
                  decoration: const InputDecoration(
                    labelText: 'Statement closing balance',
                    prefixText: '\$ ',
                  ),
                  onChanged: (_) => setState(() => _preview = null),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _note,
                  enabled: !_busy,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Statement note (optional)',
                  ),
                ),
                if (_preview case final preview?) ...[
                  const Divider(height: 28),
                  Text(
                    'Posted activity: ${formatMoney(preview.postedActivityMinor)} (${preview.postedCount} entries)',
                  ),
                  Text(
                    'Calculated closing balance: ${formatMoney(preview.expectedBalanceMinor)}',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Difference: ${formatMoney(preview.differenceMinor)}',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: preview.balancesMatch ? teal : orange,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${preview.pendingCount} pending entries excluded. ${preview.reviewCount} entries still need cash-flow classification.',
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    preview.balancesMatch
                        ? 'The balances match. Verify that the posted entries also match your statement before saving.'
                        : 'Compare the statement with your transactions for missing entries, duplicates, or the wrong period. No balance adjustment will be created.',
                    style: const TextStyle(height: 1.5),
                  ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(_error!, style: const TextStyle(color: orange)),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : () => _run(false),
          child: const Text('Check balances'),
        ),
        FilledButton(
          onPressed: _busy || _preview?.balancesMatch != true
              ? null
              : () => _run(true),
          child: Text(_busy ? 'Working…' : 'Save verification'),
        ),
      ],
    ),
  );
}
