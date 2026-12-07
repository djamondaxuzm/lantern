import 'package:material_ui/material_ui.dart';

import '../domain/bank_connection_review.dart';
import '../domain/models.dart';
import 'ui_components.dart';

/// Manages individual links and saved data without exposing credentials.
class BankConnectionsDialog extends StatefulWidget {
  const BankConnectionsDialog({
    super.key,
    required this.load,
    required this.excludeDuplicate,
    required this.restore,
    required this.repair,
    this.replace,
    this.disconnect,
    this.diagnose,
    this.errorMessage,
  });

  final Future<List<BankConnectionReview>> Function() load;
  final Future<void> Function(String duplicateId, String keepId)
  excludeDuplicate;
  final Future<void> Function(String id) restore;

  /// The management dialog closes first. The caller owns authorization and errors.
  final Future<void> Function(String id) repair;
  final Future<void> Function(String previousId, String replacementId)? replace;
  final Future<void> Function(String id)? disconnect;
  final Future<void> Function(String id)? diagnose;

  /// Only user-safe controller messages, never raw provider exceptions.
  final String? Function()? errorMessage;

  @override
  State<BankConnectionsDialog> createState() => _BankConnectionsDialogState();
}

class _BankConnectionsDialogState extends State<BankConnectionsDialog> {
  List<BankConnectionReview> _connections = const [];
  bool _loading = true;
  bool _busy = false;
  bool _saving = false;
  String? _error;

  bool get _canChange => !_loading && !_busy && _error == null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool changeSaved = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final connections = await widget.load();
      if (!mounted) return;
      setState(() {
        _connections = List.unmodifiable(connections);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = changeSaved
            ? 'Your change was saved, but the updated list could not be loaded. Refresh before making another change.'
            : 'Could not load bank connection details. Refresh to try again.';
      });
    }
  }

  String _label(BankConnectionReview connection) {
    final institution = connection.institution.trim().isEmpty
        ? 'Bank connection'
        : connection.institution.trim();
    final matching = _connections
        .where(
          (item) => item.institution.trim() == connection.institution.trim(),
        )
        .toList();
    return matching.length < 2
        ? institution
        : '$institution · Connection ${matching.indexWhere((item) => item.id == connection.id) + 1}';
  }

  List<BankConnectionReview> _keepers(BankConnectionReview connection) =>
      _connections
          .where(
            (item) =>
                item.id != connection.id &&
                !item.excluded &&
                item.enabled &&
                item.lastSuccessAt != null &&
                item.savedAccounts.isNotEmpty &&
                connection.duplicateConnectionIds.contains(item.id),
          )
          .toList();

  Future<void> _exclude(BankConnectionReview connection) async {
    if (!_canChange) return;
    final keepers = _keepers(connection);
    if (keepers.isEmpty) return;
    setState(() => _busy = true);
    try {
      final keepId = await showDialog<String>(
        context: context,
        builder: (_) => _ExcludeConfirmation(
          connection: connection,
          keepers: keepers,
          label: _label,
        ),
      );
      if (!mounted || keepId == null) return;
      setState(() => _saving = true);
      await widget.excludeDuplicate(connection.id, keepId);
      if (mounted) await _load(changeSaved: true);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not change this connection. Refresh its details before trying again.',
        );
      }
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _saving = false;
        });
    }
  }

  Future<void> _restore(BankConnectionReview connection) async {
    if (!_canChange) return;
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this connection?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _label(connection),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                Text(
                  connection.authorizationPresent
                      ? 'Its saved accounts and transactions will count in your totals again, and bank updates can resume. Restoring a duplicate may count the same money twice.'
                      : 'Its saved accounts and transactions will count in your totals again. This does not reconnect the bank. Restoring a duplicate may count the same money twice.',
                ),
                const SizedBox(height: 12),
                _AccountDetails(connection: connection),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('confirm-restore-bank'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restore connection'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      setState(() => _saving = true);
      await widget.restore(connection.id);
      if (mounted) await _load(changeSaved: true);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not restore this connection. Refresh its details before trying again.',
        );
      }
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _saving = false;
        });
    }
  }

  List<BankConnectionReview> _replacements(BankConnectionReview connection) =>
      widget.replace == null ||
          !connection.enabled ||
          connection.excluded ||
          connection.savedAccounts.isEmpty
      ? const []
      : _connections
            .where(
              (item) =>
                  item.id != connection.id &&
                  !item.excluded &&
                  item.savedAccounts.isEmpty &&
                  item.lastSuccessAt == null &&
                  item.accounts.isNotEmpty &&
                  item.error == null &&
                  connection.duplicateConnectionIds.contains(item.id),
            )
            .toList();

  Future<void> _replace(BankConnectionReview connection) async {
    if (!_canChange || widget.replace == null) return;
    final replacements = _replacements(connection);
    if (replacements.isEmpty) return;
    setState(() => _busy = true);
    String? id;
    try {
      id = await showDialog<String>(
        context: context,
        builder: (_) => _ReplacementConfirmation(
          previous: connection,
          replacements: replacements,
          label: _label,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || id == null) return;
    Navigator.pop(context);
    await widget.replace!(connection.id, id);
  }

  Future<void> _disconnect(BankConnectionReview connection) async {
    if (!_canChange || widget.disconnect == null) return;
    setState(() => _busy = true);
    try {
      final confirmed = await confirmSingleBankRemoval(
        context,
        bankName: _label(connection),
        excluded: connection.excluded,
      );
      if (!mounted || !confirmed) return;
      setState(() => _saving = true);
      await widget.disconnect!(connection.id);
      if (mounted) await _load(changeSaved: true);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = widget.errorMessage?.call() ?? 'Could not confirm that this bank’s access was removed. Saved records are kept. Refresh the connection details, then try Disconnect bank again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  Future<void> _diagnose(BankConnectionReview connection) async {
    if (!_canChange || widget.diagnose == null) return;
    Navigator.pop(context);
    await widget.diagnose!(connection.id);
  }

  Future<void> _repair(BankConnectionReview connection) async {
    if (!_canChange) return;
    Navigator.pop(context);
    await widget.repair(connection.id);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Manage bank connections'),
      content: SizedBox(
        width: 680,
        height: MediaQuery.sizeOf(context).height * 0.62,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Disconnect a bank to stop its updates and remove its link. Saved records stay. Exclude duplicate only removes duplicate data from totals; it keeps bank access.',
              style: TextStyle(color: muted, height: 1.5),
            ),
            const SizedBox(height: 12),
            if (_loading || _saving) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _error!,
                  key: const ValueKey('bank-management-error'),
                  style: const TextStyle(color: orange),
                ),
              ),
            Expanded(
              child: _connections.isEmpty && !_loading
                  ? Center(
                      child: Text(
                        _error == null
                            ? 'No saved bank connections.'
                            : 'Connection details are unavailable.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      key: const ValueKey('bank-management-list'),
                      itemCount: _connections.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) =>
                          _card(_connections[index]),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          key: const ValueKey('refresh-bank-connections'),
          onPressed: _loading || _busy ? null : _load,
          icon: const Icon(Icons.refresh),
          label: const Text('Refresh'),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Widget _card(BankConnectionReview connection) {
    final keepers = _keepers(connection);
    final replacements = _replacements(connection);
    final status = !connection.authorizationPresent
        ? connection.excluded
              ? 'Disconnected · Saved data excluded from totals'
              : 'Disconnected · Saved data kept'
        : connection.excluded
        ? 'Excluded from totals · Updates paused'
        : connection.enabled
        ? 'Included · Updates enabled'
        : 'Updates paused · Bank access still linked';
    return Card(
      key: ValueKey('bank-connection-${connection.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _label(connection),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(status, style: const TextStyle(color: muted)),
            if (!connection.excluded &&
                (keepers.isNotEmpty || replacements.isNotEmpty)) ...[
              const SizedBox(height: 8),
              const Chip(
                avatar: Icon(Icons.copy_outlined, size: 16),
                label: Text('Possible duplicate'),
              ),
            ],
            if (connection.lastSuccessAt != null)
              Text(
                'Last updated ${formatDate(connection.lastSuccessAt!.toLocal())}',
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            const SizedBox(height: 12),
            _AccountDetails(connection: connection),
            if (connection.error?.trim().isNotEmpty == true) ...[
              const SizedBox(height: 12),
              Text(connection.error!, style: const TextStyle(color: orange)),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (connection.excluded)
                  OutlinedButton(
                    key: ValueKey('restore-bank-${connection.id}'),
                    onPressed: _canChange ? () => _restore(connection) : null,
                    child: const Text('Restore connection'),
                  )
                else ...[
                  if (connection.authorizationPresent)
                    OutlinedButton(
                      key: ValueKey('repair-bank-${connection.id}'),
                      onPressed: _canChange ? () => _repair(connection) : null,
                      child: const Text('Repair access / add accounts'),
                    ),
                  if (replacements.isNotEmpty)
                    TextButton(
                      key: ValueKey('replace-bank-${connection.id}'),
                      onPressed: _canChange ? () => _replace(connection) : null,
                      child: const Text('Use a replacement connection'),
                    ),
                  if (keepers.isNotEmpty)
                    TextButton(
                      key: ValueKey('exclude-bank-${connection.id}'),
                      onPressed: _canChange ? () => _exclude(connection) : null,
                      child: const Text('Exclude duplicate'),
                    ),
                ],
                if (connection.authorizationPresent && widget.diagnose != null)
                  TextButton.icon(
                    key: ValueKey('diagnose-bank-${connection.id}'),
                    onPressed: _canChange ? () => _diagnose(connection) : null,
                    icon: const Icon(Icons.search, size: 18),
                    label: const Text('Check missing accounts'),
                  ),
                if (widget.disconnect != null &&
                    (connection.authorizationPresent || connection.enabled))
                  OutlinedButton.icon(
                    key: ValueKey('disconnect-bank-${connection.id}'),
                    onPressed: _canChange
                        ? () => _disconnect(connection)
                        : null,
                    icon: const Icon(Icons.link_off, size: 18),
                    label: const Text('Disconnect bank'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Confirmation shared by the management dialog and the quick bank panel.
Future<bool> confirmSingleBankRemoval(
  BuildContext context, {
  required String bankName,
  bool excluded = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect this bank?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                bankName,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              const Text(
                'This stops updates and removes only this bank’s access from your connector. Other linked banks stay connected.',
              ),
              const SizedBox(height: 12),
              Text(
                excluded
                    ? 'Saved accounts and transactions stay on this device and remain excluded from your totals.'
                    : 'Saved accounts and transactions stay on this device. Saved balances still count in your totals; excluding duplicate data is a separate action.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('confirm-disconnect-bank'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Disconnect bank'),
          ),
        ],
      ),
    ) ??
    false;

class _AccountDetails extends StatelessWidget {
  const _AccountDetails({required this.connection});

  final BankConnectionReview connection;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (connection.accounts.isEmpty && connection.savedAccounts.isEmpty)
          const Text(
            'No account details available yet.',
            style: TextStyle(color: muted),
          ),
        for (final account in connection.accounts)
          _account(
            name: account.name,
            balance: account.currency == 'USD'
                ? formatMoney(account.balanceMinor)
                : '${account.currency} ${formatMoney(account.balanceMinor).replaceFirst(r'$', '')}',
            caption:
                'Balance retrieved · ${formatDate(account.balanceAt.toLocal())}',
          ),
        for (final account in connection.savedAccounts)
          if (connection.accounts.isEmpty)
            _account(
              name: account.name,
              balance: formatMoney(account.balanceMinor),
              caption:
                  'Saved balance · ${account.transactionCount} saved transactions',
            ),
        if (connection.accounts.isNotEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Bank details may include accounts you have not chosen to import.',
              style: TextStyle(fontSize: 12, color: muted),
            ),
          ),
        if (connection.savedAccounts.isNotEmpty &&
            connection.accounts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${connection.savedAccounts.length} saved accounts · '
              '${connection.savedAccounts.fold<int>(0, (count, item) => count + item.transactionCount)} saved transactions',
              style: const TextStyle(fontSize: 12, color: muted),
            ),
          ),
        if (connection.savedAccounts.isNotEmpty &&
            connection.accounts.isNotEmpty)
          Text(
            'Saved here: ${connection.savedAccounts.map((account) => account.name).join(', ')}',
            style: const TextStyle(fontSize: 12, color: muted),
          ),
      ],
    );
  }

  Widget _account({
    required String name,
    required String balance,
    required String caption,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(balance, style: const TextStyle(fontWeight: FontWeight.w700)),
        Text(caption, style: const TextStyle(fontSize: 12, color: muted)),
      ],
    ),
  );
}

class _ExcludeConfirmation extends StatefulWidget {
  const _ExcludeConfirmation({
    required this.connection,
    required this.keepers,
    required this.label,
  });

  final BankConnectionReview connection;
  final List<BankConnectionReview> keepers;
  final String Function(BankConnectionReview) label;

  @override
  State<_ExcludeConfirmation> createState() => _ExcludeConfirmationState();
}

class _ExcludeConfirmationState extends State<_ExcludeConfirmation> {
  String? _keepId;

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    title: const Text('Exclude a duplicate connection?'),
    content: SizedBox(
      width: 560,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Exclude ${widget.label(widget.connection)}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            const Text(
              'Its accounts and transactions will stop counting in totals, and its updates will pause. Saved history and bank authorization are kept. You can restore it later.',
            ),
            const SizedBox(height: 12),
            _AccountDetails(connection: widget.connection),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: const ValueKey('duplicate-keeper'),
              initialValue: _keepId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Connection to keep',
              ),
              items: widget.keepers
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        widget.label(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => _keepId = value),
            ),
            if (_keepId != null) ...[
              const SizedBox(height: 16),
              const Text(
                'Keep in totals',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              _AccountDetails(
                connection: widget.keepers.firstWhere(
                  (item) => item.id == _keepId,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'Only exclude it if the connection you keep covers the accounts you need. Accounts and history are not moved between connections.',
              style: TextStyle(color: orange, height: 1.4),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('confirm-exclude-bank'),
        onPressed: _keepId == null
            ? null
            : () => Navigator.pop(context, _keepId),
        child: const Text('Exclude duplicate'),
      ),
    ],
  );
}

class _ReplacementConfirmation extends StatefulWidget {
  const _ReplacementConfirmation({
    required this.previous,
    required this.replacements,
    required this.label,
  });
  final BankConnectionReview previous;
  final List<BankConnectionReview> replacements;
  final String Function(BankConnectionReview) label;

  @override
  State<_ReplacementConfirmation> createState() =>
      _ReplacementConfirmationState();
}

class _ReplacementConfirmationState extends State<_ReplacementConfirmation> {
  String? _replacementId;

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    title: const Text('Use a replacement connection?'),
    content: SizedBox(
      width: 560,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Replace ${widget.label(widget.previous)}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            _AccountDetails(connection: widget.previous),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: const ValueKey('bank-replacement-choice'),
              initialValue: _replacementId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'New connection to use',
              ),
              items: widget.replacements
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        widget.label(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => _replacementId = value),
            ),
            if (_replacementId != null) ...[
              const SizedBox(height: 16),
              _AccountDetails(
                connection: widget.replacements.firstWhere(
                  (item) => item.id == _replacementId,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'Next, choose the replacement accounts. Lantern imports them successfully before switching totals. If the import fails, the old connection stays included.',
            ),
            const SizedBox(height: 12),
            const Text(
              'The old connection and its unique history stay saved but will be excluded from totals and reports. History is not merged or moved; the new connection may contain fewer past transactions. You can restore the old connection later.',
              style: TextStyle(color: orange, height: 1.4),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('confirm-bank-replacement-review'),
        onPressed: _replacementId == null
            ? null
            : () => Navigator.pop(context, _replacementId),
        child: const Text('Choose replacement accounts'),
      ),
    ],
  );
}
