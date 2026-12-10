import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/bank_connection_diagnostics.dart';
import 'bank_connection_dialogs.dart';
import 'bank_connection_panel.dart';
import 'ui_components.dart';

Future<void> showBankDiagnosticsDialog(
  BuildContext context,
  AppController controller,
  String connectionId,
) async {
  final workspace = controller.databasePath;
  bool current() => context.mounted && controller.databasePath == workspace;
  await showDialog<void>(
    context: context,
    builder: (_) => BankDiagnosticsDialog(
      bankName: controller.bankConnectionName(connectionId),
      load: () => controller.diagnoseBankConnection(connectionId),
      errorMessage: () => controller.bankSyncError,
      onRepair: () async {
        if (current()) {
          await repairBankConnection(context, controller, connectionId);
        }
      },
      onSelectAccounts: () async {
        try {
          if (!current()) return;
          final preview = await controller.previewExistingBankAccounts(
            connectionId,
          );
          if (!current()) return;
          await showDialog<void>(
            context: context,
            builder: (_) => BankAccountPicker(
              preview: preview,
              onConfirm: (keys, kinds) => confirmReviewedBankImport(
                context,
                controller,
                preview,
                keys,
                kinds,
              ),
              errorMessage: () => controller.bankSyncError,
              isSandbox: controller.bankEnvironment == 'sandbox',
              wasConnectionSaved: () =>
                  !controller.isBankAccountSelectionPending(
                    preview.connectionId,
                  ) &&
                  controller.bankConnections.any(
                    (connection) =>
                        connection.connectionId == preview.connectionId,
                  ),
            ),
          );
        } catch (_) {
          if (current()) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  controller.bankSyncError ?? 'Could not load the shared accounts. Your saved records are kept. Check this bank again to retry.',
                ),
              ),
            );
          }
        }
      },
    ),
  );
}

/// Displays allowlisted provider metadata; financial records and credentials
/// never enter this dialog. Follow-up callbacks own their errors after closure.
class BankDiagnosticsDialog extends StatefulWidget {
  const BankDiagnosticsDialog({
    super.key,
    required this.bankName,
    required this.load,
    required this.onSelectAccounts,
    required this.onRepair,
    this.errorMessage,
  });

  final String bankName;
  final Future<BankConnectionDiagnostics> Function() load;
  final Future<void> Function() onSelectAccounts, onRepair;
  final String? Function()? errorMessage;

  @override
  State<BankDiagnosticsDialog> createState() => _BankDiagnosticsDialogState();
}

class _BankDiagnosticsDialogState extends State<BankDiagnosticsDialog> {
  BankConnectionDiagnostics? _report;
  bool _loading = true;
  bool _copying = false;
  bool _followingUp = false;
  bool _details = false;
  String? _error, _copyStatus;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _report = null;
        _error = null;
        _copyStatus = null;
      });
    }
    try {
      final report = await widget.load();
      if (mounted) setState(() => _report = report);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = widget.errorMessage?.call() ?? 'Could not check this bank. Your saved accounts and transactions are unchanged. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _copy() async {
    final report = _report;
    if (_copying || report == null) return;
    setState(() {
      _copying = true;
      _copyStatus = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: report.supportReport));
      if (mounted) setState(() => _copyStatus = 'Support report copied.');
    } catch (_) {
      if (mounted) {
        setState(() => _copyStatus = 'Could not copy the report. Try again.');
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  Future<void> _followUp(Future<void> Function() action) async {
    if (_followingUp || _loading) return;
    _followingUp = true;
    Navigator.pop(context);
    await action();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Check missing accounts'),
      content: SizedBox(
        width: 620,
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: SingleChildScrollView(
          key: const ValueKey('bank-diagnostics-scroll'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.bankName,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              if (_loading) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 12),
                const Text(
                  'Checking accounts and connection status with Plaid…',
                ),
              ],
              if (_error != null)
                Text(
                  _error!,
                  key: const ValueKey('bank-diagnostics-error'),
                  style: const TextStyle(color: orange, height: 1.5),
                ),
              if (report != null) ...[
                Text(
                  _finding(report.classification),
                  key: const ValueKey('bank-diagnostics-finding'),
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _explanation(report.classification),
                  style: const TextStyle(height: 1.5),
                ),
                const SizedBox(height: 18),
                _count(
                  'Accounts returned by Plaid',
                  report.accounts.totalCount,
                ),
                _count('Loan accounts returned', report.accounts.loanCount),
                _count(
                  'Accounts Lantern can import',
                  report.accounts.supportedCount,
                ),
                _count(
                  'Loan accounts Lantern can import',
                  report.accounts.supportedLoanCount,
                ),
                if (report.classification == 'LOAN_FILTERED') ...[
                  const SizedBox(height: 12),
                  for (final group in report.accounts.groups)
                    if (group.type == 'loan' &&
                        group.supportStatus != 'SUPPORTED')
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '${group.count} loan account(s): ${_supportReason(group.supportStatus)}',
                          style: const TextStyle(height: 1.5),
                        ),
                      ),
                ],
                const SizedBox(height: 18),
                Text(
                  report.item.lastSuccessfulTransactionsUpdate == null
                      ? 'Last successful Plaid transaction update: not provided.'
                      : 'Last successful Plaid transaction update: ${formatSyncTime(report.item.lastSuccessfulTransactionsUpdate!)}.',
                  style: const TextStyle(height: 1.5),
                ),
                const SizedBox(height: 6),
                const Text(
                  'This is Plaid’s transaction-update time, not the freshness of a bank or loan balance.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 16),
                TextButton.icon(
                  key: const ValueKey('toggle-bank-diagnostic-details'),
                  onPressed: () => setState(() => _details = !_details),
                  icon: Icon(_details ? Icons.expand_less : Icons.expand_more),
                  label: Text(
                    _details ? 'Hide support details' : 'Show support details',
                  ),
                ),
                if (_details) ...[
                  const Text(
                    'Technical identifiers, account-type counts, and permissions for support. No credentials, balances, account numbers, or transactions are included.',
                    style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    report.supportReport,
                    key: const ValueKey('bank-diagnostic-support-report'),
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                ],
                if (_copyStatus != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _copyStatus!,
                    key: const ValueKey('bank-diagnostic-copy-status'),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('close-bank-diagnostics'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (report != null)
          TextButton.icon(
            key: const ValueKey('copy-bank-diagnostic-report'),
            onPressed: _copying ? null : _copy,
            icon: const Icon(Icons.copy_outlined, size: 17),
            label: Text(_copying ? 'Copying…' : 'Copy support report'),
          ),
        OutlinedButton(
          key: const ValueKey('retry-bank-diagnostics'),
          onPressed: _loading ? null : _load,
          child: Text(
            _error != null || report?.nextAction == 'RETRY_DIAGNOSTIC'
                ? 'Try again'
                : 'Check again',
          ),
        ),
        if (report?.nextAction == 'SELECT_LOAN')
          FilledButton(
            key: const ValueKey('select-diagnostic-accounts'),
            onPressed: () => _followUp(widget.onSelectAccounts),
            child: const Text('Select accounts'),
          ),
        if (report?.nextAction == 'REPAIR_CONNECTION')
          FilledButton(
            key: const ValueKey('repair-diagnostic-connection'),
            onPressed: () => _followUp(widget.onRepair),
            child: const Text('Repair bank access'),
          ),
      ],
    );
  }

  Widget _count(String label, int? count) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text('$label: ${count ?? 'Unavailable'}'),
  );

  String _finding(String classification) => switch (classification) {
    'LOAN_AVAILABLE' => 'Loan accounts are available',
    'LOAN_FILTERED' => 'A loan was returned but cannot be imported',
    'NO_ACCOUNTS' => 'No accounts were returned',
    'CONNECTION_NEEDS_REPAIR' => 'Bank access needs attention',
    'CONNECTION_ERROR' => 'The provider reports an update problem',
    'LOAN_NOT_RETURNED' => 'Plaid did not return a loan account',
    _ => 'The account check is incomplete',
  };

  String _explanation(String classification) => switch (classification) {
    'LOAN_AVAILABLE' => 'Plaid returned loan accounts that Lantern can import. Some or all may already be imported; this does not identify a particular missing loan. Select accounts to review what this bank already shares without creating another bank authorization.',
    'LOAN_FILTERED' => 'Plaid returned a loan, but its currency or balance data does not meet Lantern’s import requirements. The reason is shown below; retrying sign-in may not resolve it.',
    'NO_ACCOUNTS' => 'Plaid returned no accounts for this connection. Review bank access and which accounts you have agreed to share.',
    'CONNECTION_NEEDS_REPAIR' => 'The provider reports that this connection needs renewed access. Repair the existing bank connection, then review the accounts it shares.',
    'CONNECTION_ERROR' => 'Plaid reports a connection error or a transaction update that failed after its last successful update. Try the check again. If it persists, copy the support report for investigation.',
    'LOAN_NOT_RETURNED' => 'The provider returned other accounts, but no loan for this connection. That does not prove the loan is unsupported. The support report can help Plaid or your bank investigate account sharing and loan availability. Lantern cannot import a loan the provider has not returned.',
    _ => 'We could not verify both the account list and connection status. Unavailable counts are not zero. Try again; if the problem persists, copy the support report.',
  };

  String _supportReason(String status) => switch (status) {
    'UNSUPPORTED_CURRENCY' => 'Lantern currently imports USD accounts only.',
    'BALANCE_UNAVAILABLE' => 'Plaid did not provide a usable balance.',
    'UNSUPPORTED_TYPE' => 'this account type is not supported by Lantern.',
    _ => 'the provider did not return importable account data.',
  };
}
