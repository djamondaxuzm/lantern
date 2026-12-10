import 'dart:convert';
import 'dart:io';

import 'package:cashflow/security/secure_vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/bank_diagnostic_reader.dart';
import '../../tool/bank_diagnostic_probe.dart' as native;
import '../banking/bank_diagnostics_fixture.dart';

class _ReadOnlyVault implements TransactionalSecureVault {
  _ReadOnlyVault(this.values);
  final Map<String, String> values;
  final reads = <String>[];
  int transactions = 0;
  bool failReads = false;
  @override
  Future<T> transaction<T>(Future<T> Function(SecureVault) operation) async {
    transactions++;
    return operation(this);
  }

  @override
  Future<String?> read(String key) async {
    reads.add(key);
    if (failReads) throw const SecureStorageException();
    return values[key];
  }

  @override
  Future<void> write(String key, String value) =>
      throw StateError('Diagnostic wrote a protected setting');
  @override
  Future<void> delete(String key) =>
      throw StateError('Diagnostic deleted a protected setting');
}

void main() {
  test('native entry requires one exact opt-in and rejects arbitrary profile arguments', () {
    expect(native.bankDiagnosticWasAuthorized([]), isFalse);
    expect(
      native.bankDiagnosticWasAuthorized(['--read-existing-monterey']),
      isTrue,
    );
    expect(
      native.bankDiagnosticWasAuthorized([
        '--read-existing-monterey',
        '--profile=/private',
      ]),
      isFalse,
    );
    expect(
      native.bankDiagnosticWasAuthorized(['--read-existing-other-bank']),
      isFalse,
    );
  });

  late Directory directory;
  late File secureFile, cipherFile, lockFile;
  late _ReadOnlyVault vault;
  late Map<String, dynamic> managed, backend;
  late int runnerCalls;
  const secret = 'synthetic_secret_123456789012345';
  const client = 'synthetic_client_1234';
  const key = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  Map<String, Object?> diagnosticResult() => {
    'version': 1,
    'status': 'COMPLETE',
    'connectionCount': 1,
    'connections': [
      {'ordinal': 1, 'status': 'DIAGNOSED', ...bankDiagnosticsFixture()},
    ],
  };
  void saveSettings() {
    vault.values[ReadOnlyBankDiagnostic.managedKey] = jsonEncode(managed);
    vault.values[ReadOnlyBankDiagnostic.backendKey] = jsonEncode(backend);
  }

  Future<Map<String, Object?>> run({DiagnosticRunner? runner}) =>
      ReadOnlyBankDiagnostic(
        vault: vault,
        supportDirectory: directory.path,
        runner: (input) async {
          runnerCalls++;
          return runner == null
              ? jsonEncode(diagnosticResult())
              : runner(input);
        },
      ).run();
  Future<Map<String, String>> files() async => {
    await for (final file in directory.list(
      recursive: true,
      followLinks: false,
    ))
      if (file is File)
        p.relative(file.path, from: directory.path): base64Encode(
          await file.readAsBytes(),
        ),
  };
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-diagnostic-readonly-',
    );
    final connector = Directory(
      p.join(directory.path, 'data', 'bank-connector'),
    );
    await connector.create(recursive: true);
    secureFile = File(p.join(directory.path, 'flutter_secure_storage.dat'));
    cipherFile = File(p.join(connector.path, 'bank-credentials.enc'));
    lockFile = File(p.join(directory.path, 'cashflow-vault.lock'));
    await secureFile.writeAsString(
      'SYNTHETIC DPAPI CIPHERTEXT - never decrypted by fixture',
    );
    await cipherFile.writeAsBytes(List.filled(64, 7));
    await lockFile.writeAsBytes([]);
    managed = {
      'version': 1,
      'environment': 'production',
      'clientId': client,
      'secret': secret,
      'vaultKey': key,
      'pairingKey': 'other_pairing_secret',
    };
    backend = {
      'managed': true,
      'environment': 'production',
      'instanceId': 'synthetic-workspace',
    };
    vault = _ReadOnlyVault({
      ReadOnlyBankDiagnostic.bindingKey: 'synthetic-workspace',
    });
    saveSettings();
    runnerCalls = 0;
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('reads exactly three existing settings atomically, preserves profile bytes, and reports only validated metadata', () async {
    final before = await files();
    final result = await run(
      runner: (input) async {
        expect(input.keys.toSet(), {
          'version',
          'environment',
          'clientId',
          'secret',
          'vaultKey',
          'instanceId',
          'ciphertext',
        });
        expect(input['instanceId'], 'synthetic-workspace');
        expect(base64Decode(input['ciphertext'] as String), List.filled(64, 7));
        expect(input.containsKey('pairingKey'), isFalse);
        expect(input.containsKey('directory'), isFalse);
        return jsonEncode(diagnosticResult());
      },
    );
    expect(result['status'], 'COMPLETE');
    expect(result['profileUnchanged'], isTrue);
    expect(result['connectionCount'], 1);
    expect((result['reports'] as List).single, contains('Provider loans: 1'));
    expect(jsonEncode(result), isNot(contains(secret)));
    expect(jsonEncode(result), isNot(contains(client)));
    expect(jsonEncode(result), isNot(contains(key)));
    expect(vault.transactions, 1);
    expect(vault.reads, [
      ReadOnlyBankDiagnostic.managedKey,
      ReadOnlyBankDiagnostic.backendKey,
      ReadOnlyBankDiagnostic.bindingKey,
    ]);
    expect(await files(), before);
  });
  test('missing profile directories never create files, read credentials or start a child', () async {
    await Directory(p.join(directory.path, 'data')).delete(recursive: true);
    final before = await files();
    expect((await run())['status'], 'DIAGNOSTIC_FAILED');
    expect(vault.reads, isEmpty);
    expect(runnerCalls, 0);
    expect(await files(), before);
  });
  for (final name in ['secure', 'cipher', 'lock']) {
    test('missing $name file fails without creating a replacement', () async {
      final file = switch (name) {
        'secure' => secureFile,
        'cipher' => cipherFile,
        _ => lockFile,
      };
      await file.delete();
      final before = await files();
      expect((await run())['status'], 'DIAGNOSTIC_FAILED');
      expect(vault.reads, isEmpty);
      expect(runnerCalls, 0);
      expect(await files(), before);
    });
  }
  test(
    'a linked ciphertext path is refused before reading protected settings',
    () async {
      final other = File(p.join(directory.path, 'other.enc'));
      await cipherFile.rename(other.path);
      await Link(cipherFile.path).create(other.path);
      expect((await run())['status'], 'DIAGNOSTIC_FAILED');
      expect(vault.reads, isEmpty);
      expect(runnerCalls, 0);
    },
    skip: Platform.isWindows
        ? 'Synthetic symlink requires Windows developer mode; WSL covers it.'
        : false,
  );
  test(
    'oversized ciphertext is rejected before reading protected settings',
    () async {
      await cipherFile.writeAsBytes(List.filled(2 * 1024 * 1024 + 1, 3));
      expect((await run())['status'], 'DIAGNOSTIC_FAILED');
      expect(vault.reads, isEmpty);
      expect(runnerCalls, 0);
    },
  );
  test('wrong environment, remote connector, missing key and mismatched binding never run the child', () async {
    for (final changed in <void Function()>[
      () => managed['environment'] = 'sandbox',
      () => backend['managed'] = false,
      () => managed.remove('vaultKey'),
      () => backend['instanceId'] = 'different-workspace',
    ]) {
      final originalManaged = {...managed}, originalBackend = {...backend};
      changed();
      saveSettings();
      expect((await run())['status'], 'DIAGNOSTIC_FAILED');
      expect(runnerCalls, 0);
      managed = originalManaged;
      backend = originalBackend;
      saveSettings();
    }
  });
  test('secure-store read failure stays generic and leaves all source files intact', () async {
    vault.failReads = true;
    final before = await files();
    expect((await run())['status'], 'DIAGNOSTIC_FAILED');
    expect(runnerCalls, 0);
    expect(await files(), before);
  });
  test('a concurrent source update is detected instead of claiming an unchanged diagnostic', () async {
    final result = await run(
      runner: (_) async {
        await cipherFile.writeAsString(
          'Synthetic external writer changed the snapshot',
        );
        return jsonEncode(diagnosticResult());
      },
    );
    expect(result['status'], 'PROFILE_CHANGED_RETRY');
    expect(result['profileUnchanged'], isFalse);
    expect(result.containsKey('reports'), isFalse);
  });
  test(
    'raw child secrets or extra financial fields never reach the safe report',
    () async {
      for (final bad in [
        {'version': 1, 'status': 'ERROR', 'code': secret},
        () {
          final result = diagnosticResult();
          final row = (result['connections'] as List).single as Map;
          row['balance'] = 123456;
          return result;
        }(),
      ]) {
        final result = await run(runner: (_) async => jsonEncode(bad));
        expect(result['status'], 'DIAGNOSTIC_FAILED');
        expect(jsonEncode(result), isNot(contains(secret)));
        expect(jsonEncode(result), isNot(contains('123456')));
        expect(result.containsKey('reports'), isFalse);
      }
    },
  );
  test(
    'a contradictory classification cannot produce a successful support report',
    () async {
      final bad = diagnosticResult();
      ((bad['connections'] as List).single as Map)['classification'] =
          'LOAN_NOT_RETURNED';
      final result = await run(runner: (_) async => jsonEncode(bad));
      expect(result['status'], 'DIAGNOSTIC_FAILED');
      expect(result.containsKey('reports'), isFalse);
    },
  );
}
