import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/security/automatic_backup.dart';
import 'package:cashflow/security/portable_backup.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:flutter_test/flutter_test.dart';

class _Vault implements SecureVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  late Directory root, backups;
  late _Vault vault;
  late DateTime now;
  var writes = 0;
  var failExport = false;
  PortableBackupInfo info() => PortableBackupInfo(
    formatVersion: 1,
    schemaVersion: 6,
    createdAt: now,
    workspaceKind: 'personal',
    accountCount: 0,
    transactionCount: 0,
    fileBytes: 4096,
  );
  Future<PortableBackupInfo> export(String path, String passphrase) async {
    writes++;
    if (failExport) throw const FileSystemException('Synthetic write failure');
    await File(path).writeAsBytes(List.filled(4096, 37), flush: true);
    return info();
  }

  Future<PortableBackupInfo> inspect(String path, String passphrase) async {
    final bytes = await File(path).readAsBytes();
    if (bytes.length != 4096 || bytes.any((v) => v != 37))
      throw const FormatException('Synthetic verification failure');
    return info();
  }

  AutomaticBackupService service({
    String workspace = 'personal.sqlite',
    BackupOperation? writer,
    BackupOperation? reader,
  }) => AutomaticBackupService(
    appDirectory: root.path,
    workspaceId: '${root.path}/$workspace',
    workspaceKind: 'personal',
    vault: vault,
    exportBackup: writer ?? export,
    inspectBackup: reader ?? inspect,
    clock: () => now,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'lantern-automatic-backup-fixture-',
    );
    backups = await Directory('${root.path}/backups').create();
    vault = _Vault();
    now = DateTime.utc(2026, 12, 5);
    writes = 0;
    failExport = false;
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('opt-in and cadence are workspace-bound; concurrent requests create one verified backup', () async {
    final backup = service();
    expect((await backup.runIfDue()).created, false);
    expect(writes, 0);
    await backup.configure(
      folder: backups.path,
      passphrase: 'a safe sample passphrase',
    );
    final results = await Future.wait([backup.runIfDue(), backup.runIfDue()]);
    expect(results.every((r) => r.created), true);
    expect(writes, 1);
    expect((await backup.runIfDue()).created, false);
    now = now.add(const Duration(days: 2));
    expect((await backup.runIfDue()).created, true);
    expect(writes, 2);
    expect(
      (await service(
        workspace: 'recovered-0123456789abcdef0123456789abcdef.sqlite',
      ).status()).enabled,
      false,
    );
    final settings = vault.values.values.single;
    expect(settings, contains('a safe sample passphrase'));
    expect(
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => !f.path.endsWith('.lock'))
          .every(
            (f) => !utf8
                .decode(f.readAsBytesSync(), allowMalformed: true)
                .contains('a safe sample passphrase'),
          ),
      true,
    );
    await backup.disable();
    expect((await backup.status()).enabled, false);
    expect(backups.listSync().length, 2);
  });
  test('settle waits for active export and queued disable, then remains safe to await when idle', () async {
    final started = Completer<void>(), release = Completer<void>();
    final backup = service(
      writer: (path, password) async {
        started.complete();
        await release.future;
        return export(path, password);
      },
    );
    await backup.configure(
      folder: backups.path,
      passphrase: 'a safe sample passphrase',
    );
    final active = backup.runIfDue();
    await started.future;
    final disabling = backup.disable();
    var settled = false;
    final waiting = backup.settle().then((_) => settled = true);
    await Future<void>.delayed(Duration.zero);
    expect(settled, false);
    release.complete();
    expect((await active).created, true);
    await disabling;
    await waiting;
    expect((await backup.status()).enabled, false);
    await runZoned(() => backup.settle());
    await backup.settle();
    expect(backups.listSync().length, 1);
  });
  test('rotation deletes only registered unchanged verified backups after new verification', () async {
    final backup = service();
    await backup.configure(
      folder: backups.path,
      passphrase: 'a safe sample passphrase',
      keep: 3,
    );
    final unrelated = File('${backups.path}/other-person.lantern-backup');
    await unrelated.writeAsString('keep');
    final paths = <String>[];
    for (var n = 0; n < 4; n++) {
      final result = await backup.runIfDue(force: true);
      expect(result.error, isNull);
      paths.add(result.path!);
      now = now.add(const Duration(days: 1));
    }
    expect(await File(paths.first).exists(), false);
    expect(paths.skip(1).every((p) => File(p).existsSync()), true);
    expect(await unrelated.readAsString(), 'keep');
    expect(backups.listSync().length, 4);
  });
  test(
    'failed backup and tampered old file never remove previous backups',
    () async {
      final backup = service();
      await backup.configure(
        folder: backups.path,
        passphrase: 'a safe sample passphrase',
        keep: 3,
      );
      final paths = <String>[];
      for (var n = 0; n < 3; n++) {
        paths.add((await backup.runIfDue(force: true)).path!);
      }
      failExport = true;
      expect((await backup.runIfDue(force: true)).error, isNotNull);
      expect(paths.every((p) => File(p).existsSync()), true);
      failExport = false;
      await File(paths.first).writeAsString('externally changed');
      final result = await backup.runIfDue(force: true);
      expect(result.created, true);
      expect(result.error, contains('older file'));
      expect(await File(paths.first).readAsString(), 'externally changed');
      expect(paths.every((p) => File(p).existsSync()), true);
    },
  );
  test('changing passphrase or folder creates separate policy and keeps old collection', () async {
    final backup = service();
    await backup.configure(
      folder: backups.path,
      passphrase: 'old sample passphrase',
      keep: 3,
    );
    final old = (await backup.runIfDue(force: true)).path!;
    await backup.configure(
      folder: backups.path,
      passphrase: 'new sample passphrase',
      keep: 3,
    );
    for (var i = 0; i < 4; i++) {
      expect((await backup.runIfDue(force: true)).error, isNull);
    }
    expect(await File(old).exists(), true);
  });
  test('malformed ownership paths fail closed; settings and arbitrary files remain untouched', () async {
    final backup = service();
    await backup.configure(
      folder: backups.path,
      passphrase: 'a safe sample passphrase',
    );
    final innocent = File('${root.path}/innocent.txt');
    await innocent.writeAsString('keep');
    final key = vault.values.keys.single,
        data = jsonDecode(vault.values[key]!) as Map<String, dynamic>;
    data['files'] = [
      {'name': '../innocent.txt', 'hash': '0' * 64},
    ];
    vault.values[key] = jsonEncode(data);
    expect((await backup.runIfDue(force: true)).error, isNotNull);
    expect(await innocent.readAsString(), 'keep');
    expect(writes, 0);
    await expectLater(backup.status(), throwsFormatException);
  });
  test(
    'a replaced old file is preserved during quarantine verification',
    () async {
      String? swapPath;
      var swapped = false;
      Future<PortableBackupInfo> replacingInspect(
        String path,
        String password,
      ) async {
        final result = await inspect(path, password);
        if (path == swapPath && !swapped) {
          swapped = true;
          await File(path).writeAsString('new unrelated contents');
        }
        return result;
      }

      final backup = service(reader: replacingInspect);
      await backup.configure(
        folder: backups.path,
        passphrase: 'a safe sample passphrase',
        keep: 3,
      );
      final first = (await backup.runIfDue(force: true)).path!;
      for (var i = 0; i < 2; i++) {
        await backup.runIfDue(force: true);
      }
      swapPath = first;
      final result = await backup.runIfDue(force: true);
      expect(result.created, true);
      expect(result.error, isNotNull);
      expect(await File(first).readAsString(), 'new unrelated contents');
    },
  );
  test('real SQLCipher automatic backup reopens with password and contains no plaintext SQLite header', () async {
    final repo = await FinanceRepository.open(
      '${root.path}/real-fixture.sqlite',
      encryptionKey: Uint8List.fromList(List.generate(32, (i) => i + 1)),
    );
    try {
      final backup = service(
        writer: (p, password) =>
            repo.exportPortableBackup(p, password, workspaceKind: 'personal'),
        reader: FinanceRepository.inspectBackup,
      );
      await backup.configure(
        folder: backups.path,
        passphrase: 'a safe sample passphrase',
      );
      final result = await backup.runIfDue();
      expect(result.error, isNull);
      expect(result.created, true);
      expect(hasPlaintextSqliteHeader(result.path!), false);
      expect(
        (await FinanceRepository.inspectBackup(
          result.path!,
          'a safe sample passphrase',
        )).workspaceKind,
        'personal',
      );
      await expectLater(
        FinanceRepository.inspectBackup(
          result.path!,
          'wrong safe sample passphrase',
        ),
        throwsA(isA<PortableBackupException>()),
      );
    } finally {
      await repo.close();
    }
  });
}
