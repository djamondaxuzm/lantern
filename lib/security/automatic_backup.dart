import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../local_files.dart';
import 'portable_backup.dart';
import 'secure_vault.dart';

typedef BackupOperation = Future<PortableBackupInfo> Function(
  String path,
  String passphrase,
);

class AutomaticBackupStatus {
  const AutomaticBackupStatus({
    this.enabled = false,
    this.folder,
    this.cadence = const Duration(days: 1),
    this.keep = 7,
    this.lastSuccess,
  });
  final bool enabled;
  final String? folder;
  final Duration cadence;
  final int keep;
  final DateTime? lastSuccess;
}

class AutomaticBackupResult {
  const AutomaticBackupResult({this.created = false, this.path, this.error});
  final bool created;
  final String? path, error;
}

/// Runs only while Lantern is open. Every operation is bound to one physical
/// workspace; the controller must await settle() before closing that repository.
class AutomaticBackupService {
  AutomaticBackupService({
    required this.appDirectory,
    required String workspaceId,
    required this.workspaceKind,
    required this.vault,
    required this.exportBackup,
    required this.inspectBackup,
    DateTime Function()? clock,
  }) : identity = sha256.convert(utf8.encode(workspaceId)).toString(),
       _clock = clock ?? DateTime.now;
  final String appDirectory, workspaceKind, identity;
  final SecureVault vault;
  final BackupOperation exportBackup, inspectBackup;
  final DateTime Function() _clock;
  Future<void> _pending = Future.value();
  int _activeOperations = 0;
  Future<AutomaticBackupResult>? _running;
  static final _queues = <String, Future<void>>{};
  String get _key => 'lantern.automatic-backup.v1.$identity';

  Future<T> _serial<T>(Future<T> Function() action) {
    _activeOperations++;
    final next = (_queues[_key] ?? Future<void>.value()).then(
      (_) => _locked(action),
    );
    late final Future<void> done;
    void finished() {
      _activeOperations--;
      if (identical(_queues[_key], done)) _queues.remove(_key);
    }

    done = next.then<void>(
      (_) => finished(),
      onError: (Object _, StackTrace _) => finished(),
    );
    _queues[_key] = done;
    _pending = done;
    return next;
  }

  Future<T> _locked<T>(Future<T> Function() action) async {
    final directory = Directory(appDirectory);
    if (!await directory.exists())
      throw const FileSystemException('The app data directory is missing.');
    final lockPath = p.join(appDirectory, 'backup-$identity.lock');
    final type = await FileSystemEntity.type(lockPath, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file)
      throw const FileSystemException('The backup lock is not a regular file.');
    final lock = await File(lockPath).open(mode: FileMode.append);
    var locked = false;
    final watch = Stopwatch()..start();
    try {
      while (!locked) {
        try {
          await lock.lock(FileLock.exclusive, 0, 1);
          locked = true;
        } on FileSystemException catch (error) {
          if (![11, 32, 33].contains(error.osError?.errorCode) ||
              watch.elapsed > const Duration(seconds: 5))
            rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
      return await action();
    } finally {
      if (locked) await lock.unlock(0, 1);
      await lock.close();
    }
  }

  Future<void> settle() =>
      _activeOperations == 0 ? Future<void>.value() : _pending;

  Future<_Settings?> _read() async {
    final text = await vault.read(_key);
    if (text == null) return null;
    try {
      if (text.length > 24000) throw const FormatException();
      final data = jsonDecode(text) as Map;
      final config = _Settings.fromJson(data);
      if (config.workspace != workspaceKind) throw const FormatException();
      return config;
    } catch (_) {
      throw const FormatException(
        'Automatic-backup settings could not be read. Existing backup files were preserved.',
      );
    }
  }

  Future<void> _save(_Settings settings) =>
      vault.write(_key, jsonEncode(settings.toJson()));
  Future<AutomaticBackupStatus> status() => _serial(
    () async => (await _read())?.status ?? const AutomaticBackupStatus(),
  );

  Future<AutomaticBackupStatus> configure({
    required String folder,
    required String passphrase,
    Duration cadence = const Duration(days: 1),
    int keep = 7,
  }) => _serial(() async {
    validateBackupPassphrase(passphrase);
    if (!['sample', 'sandbox', 'personal'].contains(workspaceKind) ||
        ![1, 24, 168].contains(cadence.inHours) ||
        cadence != Duration(hours: cadence.inHours) ||
        keep < 3 ||
        keep > 30)
      throw const FormatException(
        'Choose hourly, daily, or weekly backups and retain 3–30 files.',
      );
    final resolved = await _safeFolder(folder);
    final old = await _read();
    // Changing folder/passphrase starts a new owned collection. Previously
    // created backups are retained; the new policy never claims ownership.
    final compatible =
        old != null && old.folder == resolved && old.passphrase == passphrase;
    final config = _Settings(
      folder: resolved,
      passphrase: passphrase,
      owner: compatible ? old.owner : _nonce(),
      workspace: workspaceKind,
      cadence: cadence,
      keep: keep,
      lastSuccess: compatible ? old.lastSuccess : null,
      files: compatible ? old.files : [],
    );
    await _save(config);
    return config.status;
  });
  Future<void> disable() => _serial(() async {
    await vault.delete(_key);
  });

  Future<AutomaticBackupResult> runIfDue({bool force = false}) {
    if (_running case final active?) return active;
    final result =
        _serial(() async {
          try {
            final config = await _read();
            if (config == null) return const AutomaticBackupResult();
            if (config.files.length >= 100)
              throw const FormatException(
                'Resolve backup rotation warnings before creating more automatic files.',
              );
            final now = _clock().toUtc();
            if (!force &&
                config.lastSuccess != null &&
                now.difference(config.lastSuccess!) < config.cadence)
              return const AutomaticBackupResult();
            final folder = await _safeFolder(config.folder);
            final filename =
                'Lantern-auto-${config.owner}-${now.microsecondsSinceEpoch}-${_nonce()}.lantern-backup';
            final path = p.join(folder, filename);
            final info = await exportBackup(path, config.passphrase);
            final verified = await inspectBackup(path, config.passphrase);
            if (info.workspaceKind != workspaceKind ||
                verified.workspaceKind != workspaceKind ||
                info.accountCount != verified.accountCount ||
                info.transactionCount != verified.transactionCount)
              throw const FormatException(
                'The new automatic backup did not verify. Older backups were preserved.',
              );
            final digest = await _hashRegular(path);
            config.files.add(_OwnedBackup(filename, digest));
            config.lastSuccess = now;
            // Register the verified new file before touching any previous backup.
            await _save(config);
            String? warning;
            while (config.files.length > config.keep) {
              final previous = config.files.first;
              try {
                await _removeVerified(config, previous);
                config.files.removeAt(0);
                await _save(config);
              } catch (_) {
                warning = 'The new encrypted backup was verified, but an older file could not be safely rotated. Older files were preserved.';
                break;
              }
            }
            return AutomaticBackupResult(
              created: true,
              path: path,
              error: warning,
            );
          } catch (_) {
            return const AutomaticBackupResult(
              error: 'Automatic backup could not complete. Check that the selected folder is available and your device secure store is unlocked. Existing backups were preserved.',
            );
          }
        }).catchError(
          (Object _, StackTrace _) => const AutomaticBackupResult(
            error: 'Automatic backup is busy or unavailable. Existing backups were preserved; try again later.',
          ),
        );
    _running = result;
    unawaited(
      result.then(
        (_) {
          _running = null;
        },
        onError: (Object _, StackTrace _) {
          _running = null;
        },
      ),
    );
    return result;
  }

  Future<void> _removeVerified(_Settings config, _OwnedBackup owned) async {
    final folder = await _safeFolder(config.folder);
    if (!_ownedName(owned.name, config.owner))
      throw const FormatException('Invalid backup ownership record.');
    final source = p.join(folder, owned.name);
    if (await FileSystemEntity.type(source, followLinks: false) ==
        FileSystemEntityType.notFound)
      return;
    if (await _hashRegular(source) != owned.hash)
      throw const FormatException('The old backup changed.');
    await inspectBackup(source, config.passphrase);
    // Quarantine atomically without replacement, then verify the moved object.
    // A swapped symlink or externally replaced file is never deleted.
    final quarantine = p.join(
      folder,
      '.Lantern-rotation-${_nonce()}.lantern-backup',
    );
    await publishNewFileWithoutReplacement(source, quarantine);
    try {
      if (await _safeFolder(config.folder) != folder ||
          await _hashRegular(quarantine) != owned.hash)
        throw const FormatException('The old backup changed during rotation.');
      await inspectBackup(quarantine, config.passphrase);
      await File(quarantine).delete();
    } catch (_) {
      try {
        await publishNewFileWithoutReplacement(quarantine, source);
      } catch (_) {
        /* Retain the quarantined file if the old name is occupied. */
      }
      rethrow;
    }
  }
}

String _nonce() {
  final random = Random.secure();
  return List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool _ownedName(String name, String owner) =>
    RegExp('^Lantern-auto-$owner-[0-9]{1,20}-[a-f0-9]{16}\\.lantern-backup\$')
        .hasMatch(name) &&
    p.basename(name) == name;
Future<String> _safeFolder(String path) async {
  if (!p.isAbsolute(path) || path.length > 4096 || path.contains('\u0000'))
    throw const FormatException('Choose an absolute local folder.');
  final absolute = p.normalize(p.absolute(path));
  var current = absolute;
  while (true) {
    if (await FileSystemEntity.type(current, followLinks: false) !=
        FileSystemEntityType.directory)
      throw const FileSystemException(
        'Backup folders cannot use symbolic links or missing directories.',
      );
    final parent = p.dirname(current);
    if (parent == current) break;
    current = parent;
  }
  final resolved = p.normalize(
    await Directory(absolute).resolveSymbolicLinks(),
  );
  if (!p.equals(resolved, absolute))
    throw const FileSystemException(
      'Backup folders cannot use symbolic links.',
    );
  return resolved;
}

Future<String> _hashRegular(String path) async {
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.file)
    throw const FormatException('The backup is not a regular file.');
  final file = File(path), length = await File(path).length();
  if (length < 4096 || length > maxPortableBackupBytes)
    throw const FormatException('The backup size is invalid.');
  return (await sha256.bind(file.openRead()).first).toString();
}

class _OwnedBackup {
  const _OwnedBackup(this.name, this.hash);
  final String name, hash;
  Map<String, String> toJson() => {'name': name, 'hash': hash};
}

class _Settings {
  _Settings({
    required this.folder,
    required this.passphrase,
    required this.owner,
    required this.workspace,
    required this.cadence,
    required this.keep,
    required this.files,
    this.lastSuccess,
  });
  final String folder, passphrase, owner, workspace;
  final Duration cadence;
  final int keep;
  final List<_OwnedBackup> files;
  DateTime? lastSuccess;
  AutomaticBackupStatus get status => AutomaticBackupStatus(
    enabled: true,
    folder: folder,
    cadence: cadence,
    keep: keep,
    lastSuccess: lastSuccess,
  );
  Map<String, Object?> toJson() => {
    'version': 1,
    'folder': folder,
    'passphrase': passphrase,
    'owner': owner,
    'workspace': workspace,
    'hours': cadence.inHours,
    'keep': keep,
    'lastSuccess': lastSuccess?.toIso8601String(),
    'files': files.map((f) => f.toJson()).toList(),
  };
  factory _Settings.fromJson(Map data) {
    if (data['version'] != 1 ||
        data['folder'] is! String ||
        !p.isAbsolute(data['folder'] as String) ||
        (data['folder'] as String).length > 4096 ||
        data['owner'] is! String ||
        !RegExp(r'^[a-f0-9]{16}$').hasMatch(data['owner'] as String) ||
        !['sample', 'sandbox', 'personal'].contains(data['workspace']) ||
        ![1, 24, 168].contains(data['hours']) ||
        data['keep'] is! int ||
        (data['keep'] as int) < 3 ||
        (data['keep'] as int) > 30 ||
        data['files'] is! List ||
        (data['files'] as List).length > 100)
      throw const FormatException();
    final passphrase = data['passphrase'] as String;
    validateBackupPassphrase(passphrase);
    final owner = data['owner'] as String, files = <_OwnedBackup>[];
    for (final item in data['files'] as List) {
      if (item is! Map ||
          item['name'] is! String ||
          !_ownedName(item['name'] as String, owner) ||
          item['hash'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(item['hash'] as String))
        throw const FormatException();
      files.add(_OwnedBackup(item['name'] as String, item['hash'] as String));
    }
    if (files.map((f) => f.name).toSet().length != files.length)
      throw const FormatException();
    final date = data['lastSuccess'] == null
        ? null
        : DateTime.tryParse(data['lastSuccess'] as String);
    if (data['lastSuccess'] != null && (date == null || !date.isUtc))
      throw const FormatException();
    return _Settings(
      folder: data['folder'] as String,
      passphrase: passphrase,
      owner: owner,
      workspace: data['workspace'] as String,
      cadence: Duration(hours: data['hours'] as int),
      keep: data['keep'] as int,
      files: files,
      lastSuccess: date,
    );
  }
}
