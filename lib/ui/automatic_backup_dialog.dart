import 'package:material_ui/material_ui.dart';

import '../local_files.dart';
import '../security/automatic_backup.dart';
import '../security/portable_backup.dart';
import 'ui_components.dart';

Future<void> showAutomaticBackupDialog(
  BuildContext context,
  AutomaticBackupService service, {
  LocalFiles files = const LocalFiles(),
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => AutomaticBackupDialog(service: service, files: files),
);

class AutomaticBackupDialog extends StatefulWidget {
  const AutomaticBackupDialog({
    super.key,
    required this.service,
    this.files = const LocalFiles(),
  });
  final AutomaticBackupService service;
  final LocalFiles files;
  @override
  State<AutomaticBackupDialog> createState() => _AutomaticBackupDialogState();
}

class _AutomaticBackupDialogState extends State<AutomaticBackupDialog> {
  final _password = TextEditingController(),
      _confirmation = TextEditingController();
  String? _folder, _error, _message;
  int _hours = 24, _keep = 7;
  bool _busy = true, _enabled = false;
  DateTime? _lastSuccess;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final status = await widget.service.status();
      if (mounted)
        setState(() {
          _folder = status.folder;
          _hours = status.cadence.inHours;
          _keep = status.keep;
          _enabled = status.enabled;
          _lastSuccess = status.lastSuccess;
        });
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Automatic backup settings could not be loaded. Existing backup files were preserved.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _password.clear();
    _confirmation.clear();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _work(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted)
        setState(
          () => _error = error is FormatException
              ? error.message.toString()
              : error is PortableBackupException
              ? error.message
              : 'Backup settings could not be saved. Existing backups were preserved.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _work(() async {
    if (_folder == null)
      throw const FormatException('Choose a local backup folder first.');
    validateBackupPassphrase(_password.text);
    if (_password.text != _confirmation.text)
      throw const FormatException('The passphrases do not match.');
    await widget.service.configure(
      folder: _folder!,
      passphrase: _password.text,
      cadence: Duration(hours: _hours),
      keep: _keep,
    );
    _password.clear();
    _confirmation.clear();
    final result = await widget.service.runIfDue(force: true);
    final status = await widget.service.status();
    if (mounted)
      setState(() {
        _enabled = status.enabled;
        _lastSuccess = status.lastSuccess;
        _error = result.error;
        _message = result.created
            ? 'Verified encrypted backup saved to ${result.path}'
            : null;
      });
  });
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Automatic encrypted backups'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Opt in for this workspace only. Lantern checks on opening and after successful changes while the app is open. It does not run a background service; a missed backup runs when you next open it.',
              ),
              const SizedBox(height: 12),
              Text(
                _enabled
                    ? 'Enabled${_lastSuccess == null ? '' : ' · Last verified ${_lastSuccess!.toLocal()}'}'
                    : 'Off',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _work(() async {
                        final folder = await widget.files.chooseDirectory(
                          title: 'Choose an automatic backup folder',
                        );
                        if (folder != null && mounted)
                          setState(() => _folder = folder);
                      }),
                icon: const Icon(Icons.folder_outlined),
                label: const Text('Choose backup folder'),
              ),
              if (_folder != null)
                SelectableText(
                  _folder!,
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                key: ValueKey('cadence-$_hours'),
                initialValue: _hours,
                decoration: const InputDecoration(labelText: 'Back up at most'),
                items: const [
                  DropdownMenuItem(value: 1, child: Text('Once an hour')),
                  DropdownMenuItem(value: 24, child: Text('Once a day')),
                  DropdownMenuItem(value: 168, child: Text('Once a week')),
                ],
                onChanged: _busy ? null : (v) => setState(() => _hours = v!),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                key: ValueKey('keep-$_keep'),
                initialValue: _keep,
                decoration: const InputDecoration(
                  labelText: 'Verified backups to keep',
                ),
                items: [
                  for (final n in {3, 7, 14, 30, _keep})
                    DropdownMenuItem(value: n, child: Text('$n backups')),
                ],
                onChanged: _busy ? null : (v) => setState(() => _keep = v!),
              ),
              const SizedBox(height: 16),
              const Text(
                'Keep this passphrase somewhere safe. It is stored only in this device’s protected credential store and is required to restore on another device. Changing it or the folder starts a new collection and keeps all older files.',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                    labelText: 'Backup passphrase',
                    helperText: 'At least 12 characters.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _confirmation,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Confirm passphrase',
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Rotation removes only unchanged, verified files created by this policy after a new backup succeeds. Unrelated files, prior collections, and restored workspaces are kept separate. Bank credentials are never included.',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: const TextStyle(color: orange)),
                ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SelectableText(_message!),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (_enabled)
          TextButton(
            onPressed: _busy
                ? null
                : () => _work(() async {
                    await widget.service.disable();
                    if (mounted)
                      setState(() {
                        _enabled = false;
                        _message = 'Automatic backups disabled. Existing backup files were kept.';
                      });
                  }),
            child: const Text('Turn off'),
          ),
        if (_enabled)
          TextButton(
            onPressed: _busy
                ? null
                : () => _work(() async {
                    final result = await widget.service.runIfDue(force: true);
                    if (mounted)
                      setState(() {
                        _error = result.error;
                        _message = result.created
                            ? 'Verified encrypted backup saved to ${result.path}'
                            : null;
                      });
                  }),
            child: const Text('Back up now'),
          ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Save and verify backup'),
        ),
      ],
    ),
  );
}
