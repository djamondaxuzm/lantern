import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_controller.dart';
import '../domain/bank_connection_preview.dart';
import 'bank_duplicate_import_dialog.dart';
import '../domain/models.dart';
import 'bank_connection_panel.dart';
import 'bank_connections_dialog.dart';
import 'local_bank_setup_dialog.dart';
import 'ui_components.dart';

Future<void> showBackendSetupDialog(
  BuildContext context,
  AppController controller,
) async {
  if (controller.backendConfigured && !controller.usesLocalBankService) {
    await _showAdvancedBackendSetupDialog(context, controller);
    return;
  }
  final result = await showDialog<LocalBankSetupResult>(
    context: context,
    builder: (_) => LocalBankSetupDialog(
      supportsLocalRuntime: !Platform.isAndroid && !Platform.isIOS,
      hasSavedSetup: () => controller.hasLocalBankSetup,
      configure: (clientId, secret) =>
          controller.configureLocalBank(clientId: clientId, secret: secret),
      retry: controller.retryLocalBank,
      errorMessage: () => controller.bankSyncError,
    ),
  );
  if (!context.mounted) return;
  if (result == LocalBankSetupResult.advanced) {
    await _showAdvancedBackendSetupDialog(context, controller);
  } else if (result == LocalBankSetupResult.ready) {
    if (controller.hasPendingBankConnection) {
      await completeBankConnection(context, controller);
    } else {
      await beginBankConnection(context, controller);
    }
  }
}

Future<void> _showAdvancedBackendSetupDialog(
  BuildContext context,
  AppController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _BackendSetupDialog(controller: controller),
);

Future<void> beginBankConnection(
  BuildContext context,
  AppController controller,
) async {
  if (controller.bankConnections.isNotEmpty) {
    final addDifferent = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connect a different bank?'),
        content: const Text(
          'For another account at a bank already linked, use Repair access / add accounts. Starting a second connection for the same accounts can interrupt the original authorization.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Manage existing banks'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Connect a different bank'),
          ),
        ],
      ),
    );
    if (!context.mounted || addDifferent == null) return;
    if (!addDifferent) {
      await showBankConnectionsDialog(context, controller);
      return;
    }
  }
  await _openAuthorization(context, controller, controller.beginBankLink);
}

Future<void> showBankConnectionsDialog(
  BuildContext context,
  AppController controller, {
  Future<void> Function(String id)? diagnose,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => BankConnectionsDialog(
      load: controller.reviewBankConnections,
      excludeDuplicate: controller.excludeDuplicateBank,
      restore: controller.restoreExcludedBank,
      disconnect: controller.disconnectBankConnection,
      diagnose: diagnose,
      errorMessage: () => controller.bankSyncError,
      replace: (previousId, replacementId) async {
        final workspace = controller.databasePath;
        try {
          final preview = await controller.previewBankReplacement(
            previousId,
            replacementId,
          );
          if (!context.mounted || controller.databasePath != workspace) return;
          await showDialog<void>(
            context: context,
            builder: (_) => BankAccountPicker(
              preview: preview,
              replacingConnection: true,
              onConfirm: (keys, kinds) => controller.replaceBankConnection(
                previousId,
                preview,
                keys,
                accountKinds: kinds,
              ),
              errorMessage: () => controller.bankSyncError,
              isSandbox: controller.bankEnvironment == 'sandbox',
              wasConnectionSaved: () =>
                  controller.bankConnections.any(
                    (connection) => connection.connectionId == replacementId,
                  ) &&
                  !controller.bankConnections.any(
                    (connection) => connection.connectionId == previousId,
                  ),
            ),
          );
        } catch (_) {
          if (context.mounted)
            _notice(
              context,
              controller.bankSyncError ?? 'Could not prepare the replacement. The saved connection is unchanged.',
            );
        }
      },
      repair: (id) => repairBankConnection(context, controller, id),
    ),
  );
}

Future<void> repairBankConnection(
  BuildContext context,
  AppController controller,
  String connectionId,
) async {
  if (!context.mounted) return;
  if (controller.hasPendingBankConnection) {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Use this existing connection?'),
        content: const Text(
          'Cancel the unfinished setup before repairing this bank. Its saved records and bank authorization will be kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Back'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Cancel setup and continue'),
          ),
        ],
      ),
    );
    if (proceed != true || !context.mounted) return;
    try {
      await controller.cancelBankConnection();
    } catch (_) {
      if (context.mounted)
        _notice(context, controller.bankSyncError ?? 'Could not cancel setup.');
      return;
    }
  }
  if (context.mounted)
    await _openAuthorization(
      context,
      controller,
      () => controller.beginBankReconnect(connectionId),
    );
}

Future<void> _openAuthorization(
  BuildContext context,
  AppController controller,
  Future<Uri> Function() start,
) async {
  try {
    final link = await start();
    if (!context.mounted) return;
    await _awaitAuthorization(context, controller, link: link);
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        controller.bankSyncError ?? 'Could not start bank authorization. Check your private service settings.',
      );
    }
  }
}

Future<void> _awaitAuthorization(
  BuildContext context,
  AppController controller, {
  Uri? link,
}) async {
  final workspace = controller.databasePath;
  final preview = await showDialog<BankConnectionPreview>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BankAuthorizationDialog(
      authorizationLink: link,
      openAuthorization: (uri) =>
          launchUrl(uri, mode: LaunchMode.externalApplication),
      checkCompletion: controller.completeBankLink,
      errorMessage: () => controller.bankSyncError,
    ),
  );
  if (!context.mounted ||
      preview == null ||
      controller.databasePath != workspace) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => BankAccountPicker(
      preview: preview,
      onConfirm: (keys, kinds) =>
          confirmReviewedBankImport(context, controller, preview, keys, kinds),
      errorMessage: () => controller.bankSyncError,
      isSandbox: controller.bankEnvironment == 'sandbox',
      wasConnectionSaved: () =>
          !controller.isBankAccountSelectionPending(preview.connectionId) &&
          controller.bankConnections.any(
            (connection) => connection.connectionId == preview.connectionId,
          ),
    ),
  );
}

/// A canceled duplicate review leaves the account picker and authorization open.
class BankImportReviewCancelled implements Exception {}

Future<void> confirmReviewedBankImport(
  BuildContext context,
  AppController controller,
  BankConnectionPreview preview,
  Set<String> keys,
  Map<String, AccountKind> kinds,
) async {
  final workspace = controller.databasePath;
  final review = await controller.reviewBankImport(keys);
  if (!context.mounted || controller.databasePath != workspace) {
    throw BankImportReviewCancelled();
  }
  if (review != null) {
    final separate = await showDialog<bool>(
      context: context,
      builder: (_) => BankDuplicateImportDialog(
        selectedNames: [
          for (final account in preview.accounts)
            if (keys.contains(account.accountKey)) account.name,
        ],
        matches: review.matches,
      ),
    );
    if (separate != true ||
        !context.mounted ||
        controller.databasePath != workspace) {
      throw BankImportReviewCancelled();
    }
  }
  await controller.confirmBankConnection(
    keys,
    accountKinds: kinds,
    duplicateReview: review,
  );
}

Future<void> showBankReconnectDialog(
  BuildContext context,
  AppController controller,
) async {
  final connections = controller.bankConnections;
  if (connections.isEmpty) {
    _notice(context, 'There is no active bank connection to repair.');
    return;
  }
  var selected = connections.first.connectionId;
  final connectionId = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('Repair access or add accounts'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Use this to repair sign-in or share additional accounts, including loans, at a bank you already connected. It keeps the existing bank connection.',
                  style: TextStyle(color: muted, height: 1.6),
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  initialValue: selected,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Bank connection',
                  ),
                  items: connections
                      .map(
                        (connection) => DropdownMenuItem(
                          value: connection.connectionId,
                          child: Text(
                            controller.bankConnectionName(
                              connection.connectionId,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => update(() => selected = value!),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Complete the secure browser steps, then return to Lantern. We will check for completion and let you review the accounts. Existing imported history remains saved.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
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
            onPressed: () => Navigator.pop(context, selected),
            child: const Text('Continue in browser'),
          ),
        ],
      ),
    ),
  );
  if (connectionId == null || !context.mounted) return;
  await _openAuthorization(
    context,
    controller,
    () => controller.beginBankReconnect(connectionId),
  );
}

Future<void> completeBankConnection(
  BuildContext context,
  AppController controller,
) async {
  try {
    await _awaitAuthorization(context, controller);
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        controller.bankSyncError ?? 'Could not finish bank setup. Your saved records have not been deleted.',
      );
    }
  }
}

/// Waits for one existing authorization; it cannot create a new bank session.
/// Callbacks keep browser launch and provider requests independently testable.
class BankAuthorizationDialog extends StatefulWidget {
  const BankAuthorizationDialog({
    super.key,
    this.authorizationLink,
    required this.openAuthorization,
    required this.checkCompletion,
    required this.errorMessage,
    this.pollInterval = const Duration(seconds: 5),
    this.automaticCheckWindow = const Duration(minutes: 3),
    this.maxAutomaticChecks = 24,
    this.now = DateTime.now,
  });

  final Uri? authorizationLink;
  final Future<bool> Function(Uri) openAuthorization;
  final Future<BankConnectionPreview?> Function() checkCompletion;
  final String? Function() errorMessage;
  final Duration pollInterval;
  final Duration automaticCheckWindow;
  final int maxAutomaticChecks;
  final DateTime Function() now;

  @override
  State<BankAuthorizationDialog> createState() =>
      _BankAuthorizationDialogState();
}

class _BankAuthorizationDialogState extends State<BankAuthorizationDialog>
    with WidgetsBindingObserver {
  Timer? _timer;
  late final DateTime _deadline;
  late bool _foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  int _automaticChecks = 0;
  bool _opening = false;
  bool _checking = false;
  bool _finished = false;
  bool _checkFailed = false;
  bool _opened = false;
  bool _checkAfterOpening = false;
  String? _browserError;
  String? _checkError;
  BankConnectionPreview? _ready;

  bool get _safeLink {
    final uri = widget.authorizationLink;
    return uri != null &&
        uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        (uri.host == 'plaid.com' || uri.host.endsWith('.plaid.com')) &&
        !RegExp(
          r'[\x00-\x20\x7f]|%(?:0[0-9a-f]|1[0-9a-f]|7f)',
          caseSensitive: false,
        ).hasMatch(uri.toString());
  }

  bool get _automaticAllowed =>
      _automaticChecks < widget.maxAutomaticChecks &&
      widget.now().isBefore(_deadline);

  @override
  void initState() {
    super.initState();
    _deadline = widget.now().add(widget.automaticCheckWindow);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _finished) return;
      if (widget.authorizationLink != null) {
        unawaited(_openBrowser());
      } else {
        unawaited(_check());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _timer?.cancel();
    if (!_foreground || !mounted || _finished) return;
    if (_ready != null) {
      _finish(_ready);
    } else if (_opening) {
      _checkAfterOpening = true;
    } else {
      unawaited(_check());
    }
  }

  @override
  void dispose() {
    _finished = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _finish(BankConnectionPreview? preview) {
    if (!mounted || _finished) return;
    _finished = true;
    _timer?.cancel();
    Navigator.pop(context, preview);
  }

  void _scheduleCheck() {
    _timer?.cancel();
    if (!mounted ||
        _finished ||
        !_foreground ||
        _checkFailed ||
        !_automaticAllowed) {
      return;
    }
    _timer = Timer(widget.pollInterval, () => unawaited(_check()));
  }

  Future<void> _openBrowser() async {
    if (_opening || _checking || _finished) return;
    if (!_safeLink) {
      setState(
        () => _browserError = 'This authorization address was rejected. Lantern opens only secure Plaid sign-in pages. Your existing records are unchanged.',
      );
      return;
    }
    setState(() {
      _opening = true;
      _opened = false;
      _browserError = null;
      _checkFailed = false;
      _checkError = null;
    });
    try {
      final opened = await widget.openAuthorization(widget.authorizationLink!);
      if (!mounted || _finished) return;
      setState(() {
        _opened = opened;
        if (!opened) {
          _browserError = 'Your browser did not open. Retry browser to reopen this same authorization; no new bank connection will be created.';
        }
      });
    } catch (_) {
      if (!mounted || _finished) return;
      setState(
        () => _browserError = 'Your browser could not open. Retry browser to reopen this same authorization.',
      );
    } finally {
      if (mounted && !_finished) {
        setState(() => _opening = false);
        if (_checkAfterOpening && _foreground) {
          _checkAfterOpening = false;
          unawaited(_check());
        } else if (_opened) {
          _scheduleCheck();
        }
      }
    }
  }

  Future<void> _check({bool manual = false}) async {
    if (!mounted || _finished || _checking || _opening || !_foreground) return;
    _timer?.cancel();
    if (!manual && !_automaticAllowed) {
      setState(() {});
      return;
    }
    if (!manual) _automaticChecks++;
    setState(() {
      _checking = true;
      _checkFailed = false;
      _checkError = null;
    });
    try {
      final preview = await widget.checkCompletion();
      if (!mounted || _finished) return;
      _ready = preview;
      if (preview != null && _foreground) _finish(preview);
    } catch (_) {
      if (!mounted || _finished) return;
      setState(() {
        _checkFailed = true;
        _checkError = widget.errorMessage() ?? 'We could not check the bank authorization. Try Check again; your existing authorization and records are preserved.';
      });
    } finally {
      if (mounted && !_finished) {
        setState(() => _checking = false);
        if (_ready == null) _scheduleCheck();
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<BankConnectionPreview>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        _finished = true;
        _timer?.cancel();
      }
    },
    child: AlertDialog(
      title: const Text('Finish bank sign-in'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sign in through the secure Plaid or bank page in your browser, then return to Lantern. Your bank password is entered there, not in Lantern.',
                style: TextStyle(color: muted, height: 1.6),
              ),
              const SizedBox(height: 20),
              Text(
                _opening
                    ? 'Opening your browser…'
                    : _checking
                    ? 'Checking authorization…'
                    : _ready != null
                    ? 'Your accounts are ready to review.'
                    : !_automaticAllowed
                    ? 'Automatic checks have paused. Choose Check again when you have finished signing in.'
                    : 'Waiting for bank sign-in. We will check automatically when you return.',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (_opening || _checking) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (_browserError != null) ...[
                const SizedBox(height: 16),
                BankAlert(message: _browserError!, error: true),
              ],
              if (_checkError != null) ...[
                const SizedBox(height: 16),
                BankAlert(message: _checkError!, error: true),
              ],
              const SizedBox(height: 18),
              const Text(
                'Next, choose which accounts to import. Nothing is imported until you confirm. Finish later keeps this setup available through Complete connection.',
                style: TextStyle(color: muted, height: 1.6, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _finish(null),
          child: const Text('Finish later'),
        ),
        if (widget.authorizationLink != null && _safeLink)
          OutlinedButton.icon(
            onPressed: _opening || _checking ? null : _openBrowser,
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(
              _browserError != null ? 'Retry browser' : 'Open bank sign-in',
            ),
          ),
        FilledButton(
          onPressed: _opening || _checking ? null : () => _check(manual: true),
          child: Text(_checking ? 'Checking…' : 'Check again'),
        ),
      ],
    ),
  );
}

Future<void> confirmSingleBankDisconnect(
  BuildContext context,
  AppController controller,
  String connectionId,
  String bankName, {
  bool excluded = false,
}) async {
  final workspace = controller.databasePath;
  final confirmed = await confirmSingleBankRemoval(
    context,
    bankName: bankName,
    excluded: excluded,
  );
  if (!confirmed || !context.mounted || controller.databasePath != workspace)
    return;
  try {
    await controller.disconnectBankConnection(connectionId);
    if (context.mounted) {
      _notice(context, '$bankName disconnected. Saved records kept.');
    }
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        controller.bankSyncError ?? 'Could not confirm that this bank’s access was removed. Saved records are kept. Open Manage bank connections to refresh and retry.',
      );
    }
  }
}

Future<void> confirmBankDisconnect(
  BuildContext context,
  AppController controller,
) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Disconnect all banks?'),
      content: const Text(
        'This removes bank access from your private service, including authorized connections awaiting account selection, and stops imports. Other devices using that service may also stop syncing. Your imported account and transaction history stays on this device.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep connected'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Disconnect banks'),
        ),
      ],
    ),
  );
  if (confirm != true) return;
  try {
    await controller.disconnectBank();
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        controller.bankSyncError ?? 'Could not fully disconnect. Review the connection status and try again.',
      );
    }
  }
}

Future<void> confirmCancelBankSetup(
  BuildContext context,
  AppController controller,
) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Cancel this bank setup?'),
      content: const Text(
        'This stops the current setup flow without revoking completed bank authorization. Authorized connections remain available for recovery through Complete connection. To revoke bank access, use Disconnect all banks. Existing imported history stays saved.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep setup'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Cancel setup'),
        ),
      ],
    ),
  );
  if (confirm != true) return;
  try {
    await controller.cancelBankConnection();
  } catch (_) {
    if (context.mounted) {
      _notice(
        context,
        controller.bankSyncError ??
            'Could not clear bank setup. Please try again.',
      );
    }
  }
}

void _notice(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));

class _BackendSetupDialog extends StatefulWidget {
  const _BackendSetupDialog({required this.controller});
  final AppController controller;
  @override
  State<_BackendSetupDialog> createState() => _BackendSetupDialogState();
}

class _BackendSetupDialogState extends State<_BackendSetupDialog> {
  final _form = GlobalKey<FormState>();
  late final _address = TextEditingController(
    text: widget.controller.backendUrl ?? '',
  );
  final _key = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _address.dispose();
    _key.clear();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final pairingKey = _key.text.trim();
    _key.clear();
    try {
      await widget.controller.configureBankBackend(
        _address.text.trim(),
        pairingKey,
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = widget.controller.bankSyncError ?? 'Could not connect to the private service. Check its address and paste the pairing key again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Advanced connector settings'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Use the address and pairing key from your deployed Lantern bank service. This key is for this app; it is not a bank password or Plaid developer secret.',
                  style: TextStyle(color: muted, height: 1.6, fontSize: 13),
                ),
                const SizedBox(height: 20),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Before connecting'),
                            content: const Text(
                              '1. Follow BANK_SETUP.md in the project folder to configure and start your private service. The Windows setup script protects its credentials on your PC.\n\n2. Paste its pairing key here, never your Plaid developer secret. On that same Windows PC, the default address is http://127.0.0.1:8787 for Production or http://127.0.0.1:8788 for Sandbox. A phone needs a private HTTPS route to the service.\n\n3. Authorize a bank and choose accounts to import. Plaid Trial eligibility and connection limits are set by Plaid.\n\nSandbox and Production use separate databases. Switching the service environment opens the matching workspace and preserves the other workspace’s records.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Got it'),
                              ),
                            ],
                          ),
                        ),
                  icon: const Icon(Icons.help_outline, size: 17),
                  label: const Text('Setup instructions'),
                ),
                TextFormField(
                  key: const ValueKey('backend-url'),
                  controller: _address,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'Private service URL',
                    hintText: 'https://your-private-service.example',
                  ),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  validator: (value) {
                    final uri = Uri.tryParse((value ?? '').trim());
                    final local =
                        uri != null &&
                        ['localhost', '127.0.0.1', '::1'].contains(uri.host);
                    if (uri == null ||
                        uri.host.isEmpty ||
                        (uri.scheme != 'https' &&
                            !(uri.scheme == 'http' && local)) ||
                        uri.userInfo.isNotEmpty ||
                        uri.hasQuery ||
                        uri.hasFragment) {
                      return 'Use an HTTPS service address without credentials or query parameters.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 18),
                TextFormField(
                  key: const ValueKey('backend-pairing-key'),
                  controller: _key,
                  enabled: !_busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  autofillHints: const [],
                  decoration: const InputDecoration(
                    labelText: 'Private service pairing key',
                    helperText: 'Stored using this device’s protected credential storage.',
                    helperMaxLines: 2,
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Paste the pairing key for this installation.'
                      : null,
                  onFieldSubmitted: (_) => _save(),
                ),
                const SizedBox(height: 18),
                const Text(
                  'A remote service needs HTTPS. HTTP is allowed only for a backend running on this same computer through localhost. A phone’s localhost refers to the phone, not your PC.',
                  style: TextStyle(color: muted, height: 1.5, fontSize: 12),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Switching between Sandbox and Production opens a separate database. Previously saved records stay in their original workspace.',
                  style: TextStyle(color: muted, height: 1.5, fontSize: 12),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  BankAlert(message: _error!, error: true),
                ],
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
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Connecting…' : 'Save private service'),
        ),
      ],
    ),
  );
}

/// The picker receives only bank metadata and a callback, never secrets.
class BankAccountPicker extends StatefulWidget {
  const BankAccountPicker({
    super.key,
    required this.preview,
    required this.onConfirm,
    required this.errorMessage,
    this.isSandbox = false,
    this.wasConnectionSaved,
    this.replacingConnection = false,
  });
  final BankConnectionPreview preview;
  final Future<void> Function(Set<String>, Map<String, AccountKind>) onConfirm;
  final String? Function() errorMessage;
  final bool isSandbox;
  final bool Function()? wasConnectionSaved;
  final bool replacingConnection;
  @override
  State<BankAccountPicker> createState() => _BankAccountPickerState();
}

class _BankAccountPickerState extends State<BankAccountPicker> {
  final _form = GlobalKey<FormState>();
  late final Set<String> _selected = widget.preview.accounts
      .where((account) => account.currency == 'USD')
      .map((account) => account.accountKey)
      .toSet();
  late final Map<String, AccountKind> _kinds = {
    for (final account in widget.preview.accounts)
      if (account.kind != null) account.accountKey: account.kind!,
  };
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    if (_selected.isEmpty) {
      setState(() => _error = 'Choose at least one supported account.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onConfirm(Set.of(_selected), {
        for (final key in _selected) key: _kinds[key]!,
      });
      if (mounted) Navigator.pop(context);
    } on BankImportReviewCancelled {
      // Deliberately return to selection without showing a save failure.
    } catch (_) {
      if (mounted && widget.wasConnectionSaved?.call() == true) {
        _notice(
          context,
          widget.errorMessage() ?? 'Your account selection was saved, but its first import could not finish. Use Refresh banks to retry.',
        );
        Navigator.pop(context);
      } else if (mounted) {
        setState(
          () => _error = widget.errorMessage() ?? 'The selected accounts could not be imported. Retry from the connection panel.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.replacingConnection
            ? 'Choose replacement accounts'
            : 'Choose accounts to import',
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.isSandbox) ...[
                  const BankAlert(
                    message: 'PLAID SANDBOX · These accounts contain simulated data, not real bank activity.',
                  ),
                  const SizedBox(height: 16),
                ],
                const Text(
                  'Only selected accounts are imported. Bank accounts stay separate from manual accounts. If you already track this bank manually, reconcile that history first to avoid counting the same activity twice.',
                  style: TextStyle(color: muted, height: 1.6, fontSize: 13),
                ),
                const SizedBox(height: 16),
                if (widget.replacingConnection) ...[
                  const BankAlert(
                    message: 'Importing these accounts will replace the old connection in totals and reports. All old accounts become excluded, including any not selected here. Their history stays saved and is not merged. Check that the replacement covers every balance you still need. Nothing switches if the new import fails.',
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.preview.accounts.isEmpty)
                  const Text(
                    'No accounts are available yet. Complete the bank’s authorization or try again later.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                for (final account in widget.preview.accounts)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        border: Border.all(color: line),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            value: _selected.contains(account.accountKey),
                            onChanged: _busy || account.currency != 'USD'
                                ? null
                                : (selected) => setState(() {
                                    if (selected!) {
                                      _selected.add(account.accountKey);
                                    } else {
                                      _selected.remove(account.accountKey);
                                    }
                                  }),
                            title: Text(
                              account.name,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${account.institution} · ${account.currency}',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          if (account.currency != 'USD')
                            const Text(
                              'Not imported: this version only supports USD accounts. No currency conversion is applied.',
                              style: TextStyle(
                                color: orange,
                                fontSize: 12,
                                height: 1.5,
                              ),
                            )
                          else ...[
                            Text(
                              'Bank balance ${formatMoney(account.balanceMinor)} · Retrieved ${formatDate(account.balanceAt.toLocal())}',
                              style: const TextStyle(
                                color: muted,
                                fontSize: 12,
                              ),
                            ),
                            if (!account.supportsTransactions) ...[
                              const SizedBox(height: 8),
                              const Text(
                                'Balance only: included in debt and net worth. No loan transaction history is imported.',
                                style: TextStyle(
                                  color: muted,
                                  fontSize: 12,
                                  height: 1.5,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            DropdownButtonFormField<AccountKind>(
                              key: ValueKey('bank-kind-${account.accountKey}'),
                              initialValue: _kinds[account.accountKey],
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Confirm account type',
                              ),
                              hint: const Text('Choose account type'),
                              items:
                                  const [
                                        AccountKind.checking,
                                        AccountKind.savings,
                                        AccountKind.creditCard,
                                        AccountKind.cash,
                                        AccountKind.liability,
                                      ]
                                      .map(
                                        (kind) => DropdownMenuItem(
                                          value: kind,
                                          child: Text(accountKindLabel(kind)),
                                        ),
                                      )
                                      .toList(),
                              onChanged:
                                  _busy ||
                                      !_selected.contains(account.accountKey)
                                  ? null
                                  : (kind) => setState(
                                      () => _kinds[account.accountKey] = kind!,
                                    ),
                              validator: (kind) =>
                                  _selected.contains(account.accountKey) &&
                                      kind == null
                                  ? 'Choose the type of this account.'
                                  : null,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                for (final warning in widget.preview.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: BankAlert(message: warning),
                  ),
                const Text(
                  'Your bank may provide only part of your history. Review imported transfers, refunds, and credit-card payments before relying on income or spending totals.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.6),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  BankAlert(message: _error!, error: true),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Finish later'),
        ),
        FilledButton(
          key: const ValueKey('confirm-bank-accounts'),
          onPressed: _busy || _selected.isEmpty ? null : _save,
          child: Text(
            _busy
                ? 'Importing…'
                : widget.replacingConnection
                ? 'Import and replace connection'
                : 'Import ${_selected.length} ${_selected.length == 1 ? 'account' : 'accounts'}',
          ),
        ),
      ],
    ),
  );
}
