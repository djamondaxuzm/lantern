import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'bank_connection_panel.dart';
import 'ui_components.dart';

enum LocalBankSetupResult { ready, advanced }

/// First-use setup contains provider enrollment, not service URLs or pairing
/// credentials. All local runtime configuration belongs to the application.
class LocalBankSetupDialog extends StatefulWidget {
  const LocalBankSetupDialog({
    super.key,
    required this.hasSavedSetup,
    required this.configure,
    required this.retry,
    required this.errorMessage,
    this.supportsLocalRuntime = true,
  });
  final bool supportsLocalRuntime;
  final Future<bool> Function() hasSavedSetup;
  final Future<void> Function(String clientId, String secret) configure;
  final Future<void> Function() retry;
  final String? Function() errorMessage;

  @override
  State<LocalBankSetupDialog> createState() => _LocalBankSetupDialogState();
}

class _LocalBankSetupDialogState extends State<LocalBankSetupDialog> {
  final _form = GlobalKey<FormState>();
  final _clientId = TextEditingController();
  final _secret = TextEditingController();
  bool _loading = true;
  bool _saved = false;
  bool _edit = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.supportsLocalRuntime) {
      _load();
    } else {
      _loading = false;
    }
  }

  Future<void> _load() async {
    try {
      final saved = await widget.hasSavedSetup();
      if (mounted) setState(() => _saved = saved);
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Your protected settings could not be opened. Unlock this device and try again.',
        );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _clientId.dispose();
    _secret.clear();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _openKeys() async {
    try {
      if (!await launchUrl(
        Uri.parse('https://dashboard.plaid.com/developers/keys'),
        mode: LaunchMode.externalApplication,
      ))
        throw StateError('Browser unavailable');
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Could not open your browser. Open dashboard.plaid.com, then Developers and Keys.',
        );
    }
  }

  Future<void> _continue() async {
    if (_busy || _loading || !widget.supportsLocalRuntime) return;
    final enterCredentials = !_saved || _edit;
    if (enterCredentials && !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final secret = _secret.text.trim();
    _secret.clear();
    try {
      if (enterCredentials) {
        await widget.configure(_clientId.text.trim(), secret);
      } else {
        await widget.retry();
      }
      if (mounted) Navigator.pop(context, LocalBankSetupResult.ready);
    } catch (_) {
      if (mounted)
        setState(
          () => _error = widget.errorMessage() ?? 'The local bank connector could not start. Your saved records were kept. Try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Connect your bank'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!widget.supportsLocalRuntime)
                  const Text(
                    'The built-in bank connector is currently available in the Windows package. On this device you can import statements offline, or use Advanced to connect to a private connector you already run. You do not need to enter Plaid API secrets here.',
                  )
                else ...[
                  const Text(
                    'Lantern runs the bank connector on this computer and keeps your records here. After this one-time Plaid setup, you will choose your bank and sign in on its secure authorization page.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  if (_loading)
                    const LinearProgressIndicator()
                  else if (_saved && !_edit) ...[
                    const Text(
                      'Your Plaid setup is saved securely on this device. Continue to start the connector and sign into your bank.',
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() => _edit = true),
                      child: const Text('Update my Plaid API credentials'),
                    ),
                  ] else ...[
                    const Text(
                      '1. Get your own Plaid API credentials',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'In your Plaid Dashboard, complete Production access and Link setup. Under Developers > Keys, copy your client ID and Production secret. Sandbox credentials only provide test data.',
                      style: TextStyle(color: muted, height: 1.5, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openKeys,
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: const Text('Open my Plaid API keys'),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      '2. Save them securely in Lantern',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('local-plaid-client-id'),
                      controller: _clientId,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(
                        labelText: 'Plaid client ID',
                        helperText:
                            'From your Plaid Dashboard > Developers > Keys.',
                        helperMaxLines: 2,
                      ),
                      validator: (value) =>
                          RegExp(r'^[A-Za-z0-9_-]{10,256}$')
                              .hasMatch((value ?? '').trim())
                          ? null
                          : 'Paste your Plaid client ID.',
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const ValueKey('local-plaid-secret'),
                      controller: _secret,
                      enabled: !_busy,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: const [],
                      decoration: const InputDecoration(
                        labelText: 'Plaid Production API secret',
                        helperText: 'This is an API key from Plaid, not your bank password. Stored in this device\'s protected credential store.',
                        helperMaxLines: 3,
                      ),
                      validator: (value) =>
                          RegExp(r'^[A-Za-z0-9_-]{20,256}$')
                              .hasMatch((value ?? '').trim())
                          ? null
                          : 'Paste the Production secret from your own Plaid account.',
                      onFieldSubmitted: (_) => _continue(),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Lantern generates its internal keys and starts the connector automatically. Plaid access and any provider charges belong to your Plaid account.',
                      style: TextStyle(color: muted, height: 1.5, fontSize: 12),
                    ),
                  ],
                ],
                if (_busy) ...[
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  const Text('Preparing your local bank connection...'),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  BankAlert(message: _error!, error: true),
                ],
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => Navigator.pop(
                          context,
                          LocalBankSetupResult.advanced,
                        ),
                  child: const Text('Advanced: use an existing connector'),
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
        if (widget.supportsLocalRuntime)
          FilledButton(
            onPressed: _busy || _loading ? null : _continue,
            child: Text(_busy ? 'Preparing...' : 'Continue to bank sign-in'),
          ),
      ],
    ),
  );
}
