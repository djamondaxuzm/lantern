import 'dart:async';
import 'dart:io';

import 'package:cashflow/security/secure_vault.dart';
import 'package:cashflow/app_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.directory);
  final String directory;
  @override
  Future<String?> getApplicationSupportPath() async => directory;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('related credential updates share one lock and scoped access cannot escape it', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lantern-vault-transaction-',
    );
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = StableWindowsStorageProvider(
      _Paths(directory.path),
      directory.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final first = PlatformSecureVault();
    final second = PlatformSecureVault();
    final entered = Completer<void>();
    final release = Completer<void>();
    SecureVault? escaped;
    try {
      final update = runVaultTransaction(first, (scoped) async {
        escaped = scoped;
        await scoped.write('synthetic-binding', 'one');
        entered.complete();
        await release.future;
        await scoped.write('synthetic-config', 'one');
      });
      await entered.future;
      var readFinished = false;
      final read = second.read('synthetic-binding').then((value) {
        readFinished = true;
        return value;
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(readFinished, isFalse);
      release.complete();
      await update;
      expect(await read, 'one');
      expect(await second.read('synthetic-config'), 'one');
      await expectLater(
        escaped!.read('synthetic-config'),
        throwsA(isA<SecureStorageException>()),
      );
    } finally {
      if (!release.isCompleted) release.complete();
      PathProviderPlatform.instance = previous;
      await directory.delete(recursive: true);
    }
  });
}
