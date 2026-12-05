import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/finance_repository.dart';
import '../domain/models.dart';
import '../local_files.dart';
import '../security/portable_backup.dart';
import '../security/secure_vault.dart';
import '../workspace_recovery.dart';
import 'import_export_dialogs.dart';
import 'ui_components.dart';
import 'export_receipt.dart';
import 'ofx_import_dialog.dart';
import 'automatic_backup_dialog.dart';

Future<String?> _newPassphrase(BuildContext context) => showDialog<String>(
  context: context,
  builder: (_) => const _BackupPassphraseDialog(),
);

class _BackupPassphraseDialog extends StatefulWidget {
  const _BackupPassphraseDialog();
  @override
  State<_BackupPassphraseDialog> createState() =>
      _BackupPassphraseDialogState();
}

class _BackupPassphraseDialogState extends State<_BackupPassphraseDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _error;
  bool _visible = false;
  @override
  void dispose() {
    _password.clear();
    _confirmation.clear();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  void _confirm() {
    try {
      validateBackupPassphrase(_password.text);
      if (_password.text != _confirmation.text)
        throw const FormatException('The two passphrases do not match.');
      Navigator.pop(context, _password.text);
    } catch (error) {
      setState(
        () => _error = error.toString().replaceFirst('FormatException: ', ''),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Protect your backup'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Choose a passphrase of at least 12 characters. You will need it to restore this file on any computer. Lantern cannot recover a forgotten passphrase.',
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _password,
              obscureText: !_visible,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Backup passphrase',
                suffixIcon: IconButton(
                  tooltip: _visible ? 'Hide passphrase' : 'Show passphrase',
                  onPressed: () => setState(() => _visible = !_visible),
                  icon: Icon(
                    _visible ? Icons.visibility_off : Icons.visibility,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmation,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _confirm(),
              decoration: const InputDecoration(
                labelText: 'Confirm passphrase',
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: const TextStyle(color: orange)),
              ),
            const SizedBox(height: 14),
            const Text(
              'Includes accounts, transactions, and plans. Bank passwords, access tokens, and backend pairing credentials are excluded.',
              style: TextStyle(fontSize: 12, color: muted),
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
      FilledButton(onPressed: _confirm, child: const Text('Create backup')),
    ],
  );
}

Future<void> exportEncryptedBackup(
  BuildContext context,
  AppController controller, {
  LocalFiles files = const LocalFiles(),
}) async {
  final password = await _newPassphrase(context);
  if (password == null || !context.mounted) return;
  Uint8List? bytes;
  try {
    bytes = await controller.exportBackup(password);
    if (!context.mounted) return;
    final destination = await files.save(
      name: 'Lantern-${controller.workspaceKind}.lantern-backup',
      bytes: bytes,
      mimeType: 'application/octet-stream',
    );
    if (context.mounted && destination != null) {
      showExportReceipt(
        context,
        destination,
        'Encrypted backup saved. Keep its passphrase separately.',
      );
    }
  } finally {
    bytes?.fillRange(0, bytes.length, 0);
  }
}

Future<bool> showRestoreBackupDialog(
  BuildContext context, {
  AppController? controller,
  String? recoveryDirectory,
  SecureVault? recoveryVault,
  LocalFiles files = const LocalFiles(),
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RestoreBackupDialog(
        controller: controller,
        recoveryDirectory: recoveryDirectory,
        recoveryVault: recoveryVault,
        files: files,
      ),
    ) ??
    false;

class RestoreBackupDialog extends StatefulWidget {
  const RestoreBackupDialog({
    super.key,
    this.controller,
    this.recoveryDirectory,
    this.recoveryVault,
    this.files = const LocalFiles(),
  }) : assert(controller != null || recoveryDirectory != null);
  final AppController? controller;
  final String? recoveryDirectory;
  final SecureVault? recoveryVault;
  final LocalFiles files;
  @override
  State<RestoreBackupDialog> createState() => _RestoreBackupDialogState();
}

class _RestoreBackupDialogState extends State<RestoreBackupDialog> {
  final _password = TextEditingController();
  LocalFileData? _file;
  PortableBackupInfo? _info;
  String? _error;
  bool _busy = false;
  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _file?.bytes.fillRange(0, _file!.bytes.length, 0);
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

  Future<void> _choose() => _work(() async {
    final file = await widget.files.open(
      title: 'Choose a Lantern encrypted backup',
      extensions: const ['lantern-backup'],
      maxBytes: 64 * 1024 * 1024,
    );
    if (!mounted || file == null) return;
    _file?.bytes.fillRange(0, _file!.bytes.length, 0);
    _file = file;
    _info = null;
    _password.clear();
  });
  Future<void> _verify() => _work(() async {
    if (_file == null)
      throw const FormatException('Choose a backup file first.');
    final info = await withBackupFile(
      _file!.bytes,
      (path) => FinanceRepository.inspectBackup(path, _password.text),
    );
    if (mounted) setState(() => _info = info);
  });
  Future<void> _restore() => _work(() async {
    if (widget.controller case final controller?) {
      await controller.restoreBackup(_file!.bytes, _password.text);
    } else {
      final restored = await withBackupFile(
        _file!.bytes,
        (path) => restoreWorkspace(
          directory: widget.recoveryDirectory!,
          source: path,
          password: _password.text,
          vault: widget.recoveryVault ?? PlatformSecureVault(),
        ),
      );
      await selectRecoveredWorkspace(widget.recoveryDirectory!, restored);
    }
    if (mounted) Navigator.pop(context, true);
  });
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Restore a backup'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Restoring creates a separate local workspace. Your current database is kept unchanged. No server is needed.',
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _busy ? null : _choose,
                icon: const Icon(Icons.folder_open),
                label: Text(
                  _file?.name ?? 'Choose backup file',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _password,
                enabled: !_busy && _info == null,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) {
                  if (!_busy && _info == null && _file != null) _verify();
                },
                decoration: const InputDecoration(
                  labelText: 'Backup passphrase',
                ),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: LinearProgressIndicator(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: const TextStyle(color: orange)),
                ),
              if (_info case final info?) ...[
                const SizedBox(height: 20),
                Text(
                  'Verified ${info.workspaceKind} backup',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '${info.accountCount} accounts · ${info.transactionCount} transactions\nCreated ${formatDate(info.createdAt.toLocal())}',
                  style: const TextStyle(height: 1.6),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Imported bank balances and history are retained. Live bank syncing stays off in the recovered copy; backend credentials are never imported.',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
                if (info.workspaceKind != 'personal')
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'This file contains sample or Sandbox data, not a personal banking workspace.',
                      style: TextStyle(color: orange),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        if (_info != null)
          TextButton(
            onPressed: _busy ? null : () => setState(() => _info = null),
            child: const Text('Change passphrase'),
          ),
        FilledButton(
          onPressed: _busy || _file == null
              ? null
              : _info == null
              ? _verify
              : _restore,
          child: Text(_info == null ? 'Verify backup' : 'Open recovered copy'),
        ),
      ],
    ),
  );
}

class DataToolsPanel extends StatefulWidget {
  const DataToolsPanel({
    super.key,
    required this.controller,
    this.files = const LocalFiles(),
  });
  final AppController controller;
  final LocalFiles files;
  @override
  State<DataToolsPanel> createState() => _DataToolsPanelState();
}

Future<void> showRecoveredCopies(
  BuildContext context,
  AppController controller,
) async {
  final copies = await controller.getRecoveredWorkspaces();
  if (!context.mounted) return;
  final selected = await showDialog<StoredWorkspace>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Recovered workspaces'),
      content: SizedBox(
        width: 480,
        child: copies.isEmpty
            ? const Text('No backups have been restored on this device yet.')
            : ListView.builder(
                shrinkWrap: true,
                itemCount: copies.length,
                itemBuilder: (_, index) {
                  final copy = copies[index];
                  final date = copy.createdAt.toLocal();
                  final time =
                      '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
                  return ListTile(
                    leading: const Icon(Icons.folder_copy_outlined),
                    title: Text(
                      '${copy.workspaceKind} · ${formatDate(date)} $time',
                    ),
                    subtitle: Text(
                      'Offline copy · ${copy.id.substring(copy.id.length - 6)}',
                    ),
                    selected: copy.id == controller.recoveredWorkspaceId,
                    onTap: () => Navigator.pop(dialogContext, copy),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  if (selected != null) await controller.openRecoveredWorkspace(selected);
}

class _DataToolsPanelState extends State<DataToolsPanel> {
  bool _busy = false;
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final disabled = _busy || c.saving || c.syncing;
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            'Local data tools',
            subtitle: 'Keep your own copy and import bank statements without a service.',
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(
                        () => showCsvImportDialog(
                          context,
                          c,
                          files: widget.files,
                        ),
                      ),
                icon: const Icon(Icons.upload_file),
                label: const Text('Import CSV'),
              ),
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(
                        () => showOfxImportDialog(
                          context,
                          c,
                          files: widget.files,
                        ),
                      ),
                icon: const Icon(Icons.description_outlined),
                label: const Text('Import OFX / QFX'),
              ),
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(() async {
                        await showAutomaticBackupDialog(
                          context,
                          c.automaticBackups,
                          files: widget.files,
                        );
                        await c.checkAutomaticBackup();
                      }),
                icon: const Icon(Icons.schedule),
                label: const Text('Automatic backups'),
              ),
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(
                        () => exportTransactionsCsv(
                          context,
                          c,
                          files: widget.files,
                        ),
                      ),
                icon: const Icon(Icons.download),
                label: const Text('Export CSV'),
              ),
              FilledButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(
                        () => exportEncryptedBackup(
                          context,
                          c,
                          files: widget.files,
                        ),
                      ),
                icon: const Icon(Icons.lock_outline),
                label: const Text('Encrypted backup'),
              ),
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(() async {
                        await showRestoreBackupDialog(
                          context,
                          controller: c,
                          files: widget.files,
                        );
                      }),
                icon: const Icon(Icons.restore),
                label: const Text('Restore backup'),
              ),
              OutlinedButton.icon(
                onPressed: disabled
                    ? null
                    : () => _run(() => showRecoveredCopies(context, c)),
                icon: const Icon(Icons.folder_copy_outlined),
                label: const Text('Recovered workspaces'),
              ),
            ],
          ),
          if (c.saving)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
          if (c.automaticBackupError != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                c.automaticBackupError!,
                style: const TextStyle(color: orange),
              ),
            ),
          const SizedBox(height: 12),
          const Text(
            'CSV is a readable transaction export, not a full backup. Encrypted backups include the whole active workspace and need the passphrase you choose.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );
  }
}
