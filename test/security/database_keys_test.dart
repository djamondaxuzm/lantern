import 'dart:convert';
import 'dart:io';

import 'package:cashflow/security/database_keys.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:cashflow/app_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class MemoryVault implements SecureVault {
  final values = <String, String>{};
  var writes = 0;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    writes++;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late String path;
  late MemoryVault vault;
  late PathProviderPlatform originalPaths;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('cashflow_vault_test_');
    path = '${temp.path}${Platform.pathSeparator}fixture.db';
    vault = MemoryVault();
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = StableWindowsStorageProvider(
      originalPaths,
      temp.path,
    );
  });
  tearDown(() {
    PathProviderPlatform.instance = originalPaths;
    temp.deleteSync(recursive: true);
  });

  test(
    'random device key is retained; concurrent initializers do not overwrite',
    () async {
      final keys = await Future.wait([
        DatabaseKeyManager(vault).keyForDatabase(path, databaseId: 'personal'),
        DatabaseKeyManager(vault).keyForDatabase(path, databaseId: 'personal'),
      ]);
      expect(keys[0], hasLength(32));
      expect(keys[0], keys[1]);
      expect(vault.writes, 1);
      expect(File(path).existsSync(), isFalse);
      final demo = await DatabaseKeyManager(vault)
          .keyForDatabase(path, databaseId: 'demo');
      expect(demo, isNot(keys[0]));
    },
  );

  test(
    'ciphertext with missing key never receives a replacement key',
    () async {
      final bytes = List<int>.filled(4096, 42);
      File(path).writeAsBytesSync(bytes);
      await expectLater(
        DatabaseKeyManager(vault).keyForDatabase(path, databaseId: 'personal'),
        throwsA(isA<DatabaseKeyException>()),
      );
      expect(vault.writes, 0);
      expect(File(path).readAsBytesSync(), bytes);
    },
  );

  test(
    'recovery files prevent new key even when main database is absent',
    () async {
      File('$path.encrypted-recovery').writeAsBytesSync(List.filled(32, 5));
      await expectLater(
        DatabaseKeyManager(vault).keyForDatabase(path, databaseId: 'personal'),
        throwsA(isA<DatabaseKeyException>()),
      );
      expect(vault.writes, 0);
    },
  );

  test(
    'invalid vault value is preserved instead of silently resetting',
    () async {
      vault.values['cashflow.database.v1.personal'] = base64Encode([1, 2, 3]);
      await expectLater(
        DatabaseKeyManager(vault).keyForDatabase(path, databaseId: 'personal'),
        throwsA(isA<DatabaseKeyException>()),
      );
      expect(vault.writes, 0);
      expect(
        vault.values['cashflow.database.v1.personal'],
        base64Encode([1, 2, 3]),
      );
    },
  );

  test('platform failures never disclose secret exception details or reset storage', () async {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          throw PlatformException(
            code: 'failure',
            message: 'SECRET_ACCESS_TOKEN',
          );
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final store = PlatformSecureVault();
    for (final operation in [
      () => store.read('synthetic'),
      () => store.write('synthetic', 'SECRET_ACCESS_TOKEN'),
      () => store.delete('synthetic'),
    ]) {
      await expectLater(
        operation(),
        throwsA(
          isA<SecureStorageException>().having(
            (e) => '$e',
            'safe message',
            isNot(contains('SECRET_ACCESS_TOKEN')),
          ),
        ),
      );
    }
    expect(calls, isNot(contains('deleteAll')));
  });

  test('vault readback catches silently failed secure writes', () async {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    await expectLater(
      PlatformSecureVault().write('synthetic', 'secret'),
      throwsA(isA<SecureStorageException>()),
    );
  });
}
