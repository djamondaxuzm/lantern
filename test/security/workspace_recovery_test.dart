import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/portable_backup.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:cashflow/workspace_recovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  late Directory directory;
  late String source, backup;
  late _Vault vault;
  late Uint8List originalKey;
  const password = 'portable test password';
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-workspaces-fixture-',
    );
    source = p.join(directory.path, 'personal.sqlite');
    backup = p.join(directory.path, 'test.lantern-backup');
    vault = _Vault();
    originalKey = Uint8List.fromList(List.generate(32, (i) => i + 2));
    vault.values['cashflow.database.v1.personal'] = base64Encode(originalKey);
    final db = await FinanceRepository.open(source, encryptionKey: originalKey);
    try {
      await db.addAccount(
        name: 'Original savings',
        institution: '',
        kind: AccountKind.savings,
        openingBalanceMinor: 12345,
      );
      await db.exportPortableBackup(
        backup,
        password,
        workspaceKind: 'personal',
      );
    } finally {
      await db.close();
    }
    await writeWorkspacePreferences(directory.path, {'sample': false});
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  Future<RecoveredWorkspace> restore([String phrase = password]) =>
      restoreWorkspace(
        directory: directory.path,
        source: backup,
        password: phrase,
        vault: vault,
      );
  Future<String> preferences() =>
      File(p.join(directory.path, 'preferences.json')).readAsString();

  test('two restored copies remain registered after returning to the main workspace', () async {
    final before = await File(source).readAsBytes();
    final copies = await Future.wait([restore(), restore()]);
    expect(copies[0].id, isNot(copies[1].id));
    var stored = await listRecoveredWorkspaces(directory.path);
    expect(stored.map((e) => e.id).toSet(), copies.map((e) => e.id).toSet());
    expect(stored.every((e) => e.workspaceKind == 'personal'), isTrue);
    await selectRecoveredWorkspace(directory.path, stored.first);
    expect(
      (jsonDecode(await preferences()) as Map)['recoveredWorkspace'],
      stored.first.id,
    );
    await writeWorkspacePreferences(directory.path, {'sample': false});
    stored = await listRecoveredWorkspaces(directory.path);
    expect(stored, hasLength(2));
    await selectRecoveredWorkspace(directory.path, stored.last);
    expect(
      (jsonDecode(await preferences()) as Map)['recoveredWorkspace'],
      stored.last.id,
    );
    expect(await File(source).readAsBytes(), before);
    expect(
      vault.values['cashflow.database.v1.personal'],
      base64Encode(originalKey),
    );
    final recoveredKey = base64Decode(
      vault.values['cashflow.database.v1.${stored.last.id}']!,
    );
    final db = await FinanceRepository.open(
      recoveredWorkspacePath(directory.path, stored.last.id),
      encryptionKey: recoveredKey,
    );
    try {
      expect((await db.getAccounts()).single.balanceMinor, 12345);
    } finally {
      await db.close();
      recoveredKey.fillRange(0, recoveredKey.length, 0);
    }
  });

  test('failed password preserves original files/preferences and removes only its unused key', () async {
    final before = await File(source).readAsBytes();
    final settings = await preferences();
    await expectLater(
      restore('wrong password long enough'),
      throwsA(isA<PortableBackupException>()),
    );
    expect(await File(source).readAsBytes(), before);
    expect(await preferences(), settings);
    expect(vault.values.keys, ['cashflow.database.v1.personal']);
    expect(await listRecoveredWorkspaces(directory.path), isEmpty);
    expect(
      directory.listSync().where(
        (f) => p.basename(f.path).startsWith('recovered-'),
      ),
      isEmpty,
    );
  });

  test('forged identifiers, mismatched origin and missing copies cannot replace preferences', () async {
    final copy = await restore();
    final settings = await preferences();
    expect(
      () => recoveredWorkspacePath(directory.path, '../personal'),
      throwsFormatException,
    );
    final forged = StoredWorkspace(
      id: copy.id,
      workspaceKind: 'sandbox',
      createdAt: copy.createdAt,
    );
    await expectLater(
      selectRecoveredWorkspace(directory.path, forged),
      throwsFormatException,
    );
    await File(copy.path).delete();
    expect(await listRecoveredWorkspaces(directory.path), isEmpty);
    await expectLater(
      selectRecoveredWorkspace(directory.path, copy),
      throwsFormatException,
    );
    expect(await preferences(), settings);
  });

  test('corrupt registry raises only on explicit use and does not touch original data', () async {
    final copy = await restore();
    final settings = await preferences();
    await File(
      p.join(directory.path, 'recovered-workspaces', '${copy.id}.json'),
    ).writeAsString('{broken');
    await expectLater(
      listRecoveredWorkspaces(directory.path),
      throwsFormatException,
    );
    expect(await preferences(), settings);
    final original = await FinanceRepository.open(
      source,
      encryptionKey: originalKey,
    );
    try {
      expect((await original.getAccounts()).single.balanceMinor, 12345);
    } finally {
      await original.close();
    }
    expect(await File(copy.path).exists(), isTrue);
    expect(vault.values.containsKey('cashflow.database.v1.${copy.id}'), isTrue);
  });

  test('concurrent preference writes publish complete JSON without shared staging files', () async {
    await Future.wait(
      List.generate(
        12,
        (i) => writeWorkspacePreferences(directory.path, {
          'sample': i.isEven,
          'fixture': i,
        }),
      ),
    );
    expect(jsonDecode(await preferences()), {'sample': false, 'fixture': 11});
    expect(directory.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test(
    'temporary import cleanup removes only owned files, including on failure',
    () async {
      String? temporaryPath;
      await expectLater(
        withBackupFile<void>(Uint8List.fromList([1, 2, 3]), (path) async {
          temporaryPath = path;
          await File('$path-wal').writeAsBytes([4]);
          throw const FormatException('Synthetic validation failure');
        }),
        throwsFormatException,
      );
      expect(await File(temporaryPath!).exists(), isFalse);
      expect(await Directory(p.dirname(temporaryPath!)).exists(), isFalse);

      String? retainedPath;
      await withBackupFile<void>(Uint8List.fromList([1]), (path) async {
        retainedPath = p.join(p.dirname(path), 'unexpected.txt');
        await File(retainedPath!)
            .writeAsString('Do not delete unrelated content');
      });
      expect(
        await File(retainedPath!).readAsString(),
        'Do not delete unrelated content',
      );
      await File(retainedPath!).delete();
      await Directory(p.dirname(retainedPath!)).delete();
      await expectLater(
        withBackupFile<void>(Uint8List(0), (_) async {}),
        throwsFormatException,
      );
    },
  );
}
