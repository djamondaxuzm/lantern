import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'data/finance_repository.dart';
import 'security/database_keys.dart';
import 'security/portable_backup.dart';
import 'security/secure_vault.dart';

const _workspaceKinds = {'sample', 'sandbox', 'personal'};
final _validId = RegExp(r'^recovered-[a-f0-9]{32}$');
const _registryFailure = FormatException(
  'The restored-workspace list cannot be read. Your databases and current '
  'workspace have not been changed. Keep the recovered-workspaces folder.',
);

class StoredWorkspace {
  const StoredWorkspace({
    required this.id,
    required this.workspaceKind,
    required this.createdAt,
  });
  final String id, workspaceKind;

  /// When this local restored copy was created, not when the backup was made.
  final DateTime createdAt;
}

class RecoveredWorkspace extends StoredWorkspace {
  RecoveredWorkspace(String id, this.path, this.info, {DateTime? restoredAt})
    : super(
        id: id,
        workspaceKind: info.workspaceKind,
        createdAt: restoredAt ?? DateTime.now().toUtc(),
      );
  final String path;
  final PortableBackupInfo info;
}

String recoveredWorkspacePath(String directory, String id) {
  if (!_validId.hasMatch(id)) {
    throw const FormatException(
      'The recovered workspace identifier is invalid. No database was reset.',
    );
  }
  return p.join(directory, '$id.sqlite');
}

String _randomId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Directory _registry(String directory) =>
    Directory(p.join(directory, 'recovered-workspaces'));
File _metadata(String directory, String id) {
  recoveredWorkspacePath(directory, id);
  return File(p.join(_registry(directory).path, '$id.json'));
}

Future<StoredWorkspace> _readMetadata(File file) async {
  try {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 4096)
      throw _registryFailure;
    final data = jsonDecode(await file.readAsString());
    if (data is! Map ||
        data['version'] != 1 ||
        data['id'] is! String ||
        !_validId.hasMatch(data['id'] as String) ||
        p.basename(file.path) != '${data['id']}.json' ||
        !_workspaceKinds.contains(data['workspaceKind']) ||
        data['createdAt'] is! String) {
      throw _registryFailure;
    }
    final date = DateTime.tryParse(data['createdAt'] as String);
    if (date == null ||
        !date.isUtc ||
        date.year < 2020 ||
        date.isAfter(DateTime.now().toUtc().add(const Duration(days: 1))))
      throw _registryFailure;
    return StoredWorkspace(
      id: data['id'] as String,
      workspaceKind: data['workspaceKind'] as String,
      createdAt: date,
    );
  } catch (_) {
    throw _registryFailure;
  }
}

/// Only explicit listing/selection reads this registry. Normal startup uses its
/// already-selected ID and cannot be broken by an unrelated corrupt registry.
Future<List<StoredWorkspace>> listRecoveredWorkspaces(String directory) async {
  final registry = _registry(directory);
  final type = await FileSystemEntity.type(registry.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return const [];
  if (type != FileSystemEntityType.directory) throw _registryFailure;
  try {
    final result = <StoredWorkspace>[];
    var checked = 0;
    await for (final file in registry.list(followLinks: false)) {
      if (!p.basename(file.path).endsWith('.json')) continue;
      if (++checked > 1000) throw _registryFailure;
      final workspace = await _readMetadata(File(file.path));
      final database = recoveredWorkspacePath(directory, workspace.id);
      final databaseType = await FileSystemEntity.type(
        database,
        followLinks: false,
      );
      if (databaseType == FileSystemEntityType.notFound) continue;
      if (databaseType != FileSystemEntityType.file) throw _registryFailure;
      result.add(workspace);
    }
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(result);
  } catch (_) {
    throw _registryFailure;
  }
}

Future<RecoveredWorkspace> restoreWorkspace({
  required String directory,
  required String source,
  required String password,
  required SecureVault vault,
}) async {
  validateBackupPassphrase(password);
  final registryType = await FileSystemEntity.type(
    _registry(directory).path,
    followLinks: false,
  );
  if (registryType != FileSystemEntityType.notFound &&
      registryType != FileSystemEntityType.directory) {
    throw _registryFailure;
  }
  final id = 'recovered-${_randomId()}';
  final destination = recoveredWorkspacePath(directory, id);
  final vaultName = 'cashflow.database.v1.$id';
  // Never reuse an existing ID/key, even in the unlikely event of a collision.
  if (await FileSystemEntity.type(destination, followLinks: false) !=
          FileSystemEntityType.notFound ||
      await _metadata(directory, id).exists() ||
      await vault.read(vaultName) != null) {
    throw const FormatException(
      'A restored-workspace identifier collided. Please try again; no existing data was changed.',
    );
  }
  final key = await DatabaseKeyManager(vault)
      .keyForDatabase(destination, databaseId: id);
  var complete = false;
  try {
    final info = await FinanceRepository.restoreToNewDatabase(
      source,
      password,
      destination,
      key,
    );
    complete = true;
    final restored = RecoveredWorkspace(id, destination, info);
    final registry = _registry(directory);
    if (await FileSystemEntity.type(registry.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw _registryFailure;
    }
    await _writeJsonAtomically(_metadata(directory, id), {
      'version': 1,
      'id': id,
      'workspaceKind': info.workspaceKind,
      'createdAt': restored.createdAt.toIso8601String(),
    }, replace: false);
    return restored;
  } catch (_) {
    // A completed copy keeps its key even if registry IO fails. Losing access
    // to data is worse than retaining one harmless unused vault entry.
    if (!complete && !await File(destination).exists()) {
      try {
        await vault.delete(vaultName);
      } catch (_) {
        /* Retain an unused key on vault failure. */
      }
      final lock = File('$destination.key.lock');
      if (await lock.exists()) await lock.delete();
    }
    rethrow;
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

Future<void> selectRecoveredWorkspace(
  String directory,
  StoredWorkspace workspace,
) async {
  final database = recoveredWorkspacePath(directory, workspace.id);
  final registered = await _readMetadata(_metadata(directory, workspace.id));
  if (registered.workspaceKind != workspace.workspaceKind ||
      registered.createdAt != workspace.createdAt ||
      await FileSystemEntity.type(database, followLinks: false) !=
          FileSystemEntityType.file) {
    throw _registryFailure;
  }
  await writeWorkspacePreferences(directory, {
    'sample': false,
    'recoveredWorkspace': workspace.id,
    'recoveredOrigin': workspace.workspaceKind,
  });
}

Future<void> _writeJsonAtomically(
  File destination,
  Object values, {
  bool replace = true,
}) async {
  await destination.parent.create(recursive: true);
  final staged = File('${destination.path}.${_randomId()}.tmp');
  var reserved = false;
  try {
    if (!replace) {
      await destination.create(exclusive: true);
      reserved = true;
    }
    await staged.create(exclusive: true);
    await staged.writeAsString(jsonEncode(values), flush: true);
    await staged.rename(destination.path);
    reserved = false;
  } finally {
    if (await staged.exists()) await staged.delete();
    if (reserved &&
        await destination.exists() &&
        await destination.length() == 0) {
      await destination.delete();
    }
  }
}

Future<void> _preferencesPending = Future<void>.value();
Future<void> writeWorkspacePreferences(
  String directory,
  Map<String, Object?> values,
) {
  final result = _preferencesPending.then((_) async {
    await Directory(directory).create(recursive: true);
    final lock = await File(p.join(directory, 'preferences.lock'))
        .open(mode: FileMode.append);
    var locked = false;
    try {
      await lock.lock(FileLock.exclusive, 0, 1);
      locked = true;
      await _writeJsonAtomically(
        File(p.join(directory, 'preferences.json')),
        values,
      );
    } finally {
      if (locked) await lock.unlock(0, 1);
      await lock.close();
    }
  });
  _preferencesPending = result.then<void>(
    (_) {},
    onError: (Object _, StackTrace _) {},
  );
  return result;
}

/// Only this helper's exact temporary filenames are removed. Unexpected files
/// are retained; the caller's source and financial workspaces are never deleted.
Future<T> withBackupFile<T>(
  Uint8List bytes,
  Future<T> Function(String) action,
) async {
  if (bytes.isEmpty || bytes.length > 64 * 1024 * 1024) {
    throw const FormatException(
      'Choose a nonempty Lantern backup no larger than 64 MiB.',
    );
  }
  final temporary = await Directory.systemTemp.createTemp('lantern-backup-');
  final ownedDirectory = p.normalize(await temporary.resolveSymbolicLinks());
  final file = File(p.join(ownedDirectory, 'snapshot.lantern-backup'));
  try {
    await file.writeAsBytes(bytes, flush: true);
    return await action(file.path);
  } finally {
    for (final suffix in ['', '-wal', '-shm', '-journal', '.encryption.lock']) {
      final path = p.normalize('${file.path}$suffix');
      if (!p.isWithin(ownedDirectory, path))
        throw StateError('Temporary cleanup path escaped its folder.');
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.file) await File(path).delete();
      if (type == FileSystemEntityType.link) await Link(path).delete();
    }
    if (await Directory(ownedDirectory).list(followLinks: false).isEmpty) {
      await Directory(ownedDirectory).delete();
    }
  }
}
