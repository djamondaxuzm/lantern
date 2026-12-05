import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'app.dart';
import 'app_controller.dart';
import 'app_storage.dart';
import 'security/native_licenses.dart';
import 'ui/backup_dialogs.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerNativeLicenses();
  runApp(const _Bootstrap());
}

class _Bootstrap extends StatefulWidget {
  const _Bootstrap();

  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> with WidgetsBindingObserver {
  AppController? _controller;
  Object? _error;
  Timer? _refreshTimer;
  bool _foreground = true;
  bool _opening = false;
  bool _recovering = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshTimer = Timer.periodic(const Duration(minutes: 15), (_) {
      if (_foreground && !(_controller?.saving ?? true)) {
        _controller?.refresh();
        _controller?.syncBanks();
      }
    });
    _open();
  }

  Future<void> _open() async {
    if (_opening || !mounted) return;
    _opening = true;
    setState(() => _error = null);
    try {
      final support = await getStableApplicationSupportDirectory();
      final controller = await AppController.open(
        directory: p.join(support.path, 'data'),
      );
      if (!mounted) {
        await controller.close();
        return;
      }
      final previous = _controller;
      setState(() => _controller = controller);
      await previous?.close();
      unawaited(controller.syncBanks());
    } catch (exception) {
      if (mounted) setState(() => _error = exception);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _recoverBackup(BuildContext dialogContext) async {
    if (_recovering || _opening || !mounted) return;
    setState(() => _recovering = true);
    try {
      final support = await getStableApplicationSupportDirectory();
      if (!dialogContext.mounted) return;
      final restored = await showRestoreBackupDialog(
        dialogContext,
        recoveryDirectory: p.join(support.path, 'data'),
      );
      if (restored && mounted) await _open();
    } catch (exception) {
      if (mounted) setState(() => _error = exception);
    } finally {
      if (mounted) setState(() => _recovering = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed && !(_controller?.saving ?? true)) {
      _controller?.refresh();
      _controller?.syncBanks();
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller case final controller?) {
      return CashflowApp(controller: controller);
    }
    return MaterialApp(
      title: 'Lantern',
      theme: lanternTheme(),
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: _error == null
                ? const CircularProgressIndicator(
                    semanticsLabel: 'Opening Lantern',
                  )
                : ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Could not open Lantern',
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Your data has not been reset. Close any other running copy and try again.',
                        ),
                        const SizedBox(height: 12),
                        SelectableText('$_error'),
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: _opening || _recovering ? null : _open,
                          child: const Text('Try again'),
                        ),
                        const SizedBox(height: 10),
                        Builder(
                          builder: (dialogContext) => OutlinedButton.icon(
                            onPressed: _opening || _recovering
                                ? null
                                : () => _recoverBackup(dialogContext),
                            icon: const Icon(Icons.restore),
                            label: const Text('Restore an encrypted backup'),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
