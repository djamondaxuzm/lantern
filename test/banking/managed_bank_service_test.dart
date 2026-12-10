import 'dart:io';

import 'package:cashflow/app_controller.dart';

import 'package:cashflow/banking/managed_bank_service.dart';
import 'package:cashflow/banking/bank_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../test_vault.dart';

void main() {
  String nodePath() {
    final explicit = Platform.environment['LANTERN_TEST_NODE'];
    if (explicit != null) return explicit;
    final executable = Platform.isWindows ? 'node.exe' : 'node';
    for (final directory in (Platform.environment['PATH'] ?? '').split(
      Platform.isWindows ? ';' : ':',
    )) {
      final file = p.join(directory, executable);
      if (File(file).existsSync()) return file;
    }
    throw StateError('The managed connector tests require Node 24 on PATH.');
  }

  test(
    'managed setup preserves keys and identity across app restarts',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lantern-managed-dart-',
      );
      final vault = TestVault();
      final server = p.absolute('backend/managed-server.mjs');
      ManagedBankService create() => ManagedBankService(
        vault: vault,
        directory: directory.path,
        nodeExecutable: nodePath(),
        serverScript: server,
      );
      var manager = create();
      try {
        await manager.configure(
          clientId: 'synthetic-client-id',
          secret: 'synthetic-secret-never-real',
          environment: 'sandbox',
        );
        final original = vault.values[ManagedBankService.settingKey];
        final endpoints = await Future.wait([manager.start(), manager.start()]);
        expect(endpoints[0].url, endpoints[1].url);
        final first = endpoints.first;
        final backend = BankBackend(first.url, first.pairingKey);
        try {
          expect(await backend.check(), 'sandbox');
          expect(backend.instanceId, first.instanceId);
        } finally {
          backend.close();
        }
        await manager.close();
        expect(
          await File(p.join(directory.path, 'bank-credentials.enc.lock'))
              .exists(),
          isFalse,
        );
        manager = create();
        final second = await manager.start();
        expect(second.instanceId, first.instanceId);
        expect(second.pairingKey, first.pairingKey);
        expect(vault.values[ManagedBankService.settingKey], original);
        await manager.configure(
          clientId: 'synthetic-client-id',
          secret: 'synthetic-rotated-secret-valid',
          environment: 'sandbox',
        );
        final rotated = await manager.start();
        expect(rotated.instanceId, first.instanceId);
        expect(rotated.pairingKey, first.pairingKey);
      } finally {
        await manager.close();
        await directory.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  test('missing runtime and orphaned encrypted vault do not replace protected settings', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lantern-managed-guard-',
    );
    final vault = TestVault();
    final manager = ManagedBankService(
      vault: vault,
      directory: directory.path,
      nodeExecutable: p.join(directory.path, 'missing-runtime'),
      serverScript: p.absolute('backend/managed-server.mjs'),
    );
    try {
      await expectLater(
        manager.configure(
          clientId: 'synthetic-client-id',
          secret: 'synthetic-secret-never-real',
        ),
        throwsA(isA<BankConnectionException>()),
      );
      expect(vault.values, isEmpty);
      await File(p.join(directory.path, 'bank-credentials.enc'))
          .writeAsBytes([1, 2, 3]);
      final orphan = ManagedBankService(
        vault: vault,
        directory: directory.path,
        nodeExecutable: nodePath(),
        serverScript: p.absolute('backend/managed-server.mjs'),
      );
      await expectLater(
        orphan.configure(
          clientId: 'synthetic-client-id',
          secret: 'synthetic-secret-never-real',
        ),
        throwsA(isA<BankConnectionException>()),
      );
      expect(vault.values, isEmpty);
      expect(
        await File(p.join(directory.path, 'bank-credentials.enc'))
            .readAsBytes(),
        [1, 2, 3],
      );
      await orphan.close();
    } finally {
      await manager.close();
      await directory.delete(recursive: true);
    }
  });
  test(
    'an early child exit reports a safe failure without losing saved setup',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'lantern-managed-exit-',
      );
      final script = File(p.join(directory.path, 'exit.mjs'));
      await script.writeAsString('process.stdin.destroy(); process.exit(1);');
      final vault = TestVault();
      final manager = ManagedBankService(
        vault: vault,
        directory: directory.path,
        nodeExecutable: nodePath(),
        serverScript: script.path,
      );
      try {
        await manager.configure(
          clientId: 'synthetic-client-id',
          secret: 'synthetic-secret-never-real',
          environment: 'sandbox',
        );
        final saved = vault.values[ManagedBankService.settingKey];
        await expectLater(
          manager.start(),
          throwsA(isA<BankConnectionException>()),
        );
        expect(vault.values[ManagedBankService.settingKey], saved);
      } finally {
        await manager.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('saved local setup starts after switching from sample to personal and on reopen', () async {
    final directory = await Directory.systemTemp.createTemp(
      'lantern-managed-workspace-',
    );
    final vault = TestVault();
    ManagedBankService manager() => ManagedBankService(
      vault: vault,
      directory: p.join(directory.path, 'bank-connector'),
      nodeExecutable: nodePath(),
      serverScript: p.absolute('backend/managed-server.mjs'),
    );
    AppController? controller;
    late ManagedBankService active;
    Future<void> check() async {
      expect(controller!.usesLocalBankService, true);
      expect(controller!.backendConfigured, true);
      expect(controller!.bankSyncError, isNull);
      final endpoint = await active.start();
      final client = BankBackend(controller!.backendUrl!, endpoint.pairingKey);
      try {
        expect(await client.check(), 'production');
      } finally {
        client.close();
      }
    }

    try {
      active = manager();
      controller = await AppController.open(
        directory: directory.path,
        demo: false,
        vault: vault,
        localBankService: active,
      );
      await controller.configureLocalBank(
        clientId: 'synthetic-client-id',
        secret: 'synthetic-secret-never-real',
      );
      await check();
      await controller.switchDataMode(true);
      await controller.close();
      active = manager();
      controller = await AppController.open(
        directory: directory.path,
        demo: true,
        vault: vault,
        localBankService: active,
      );
      await controller.switchDataMode(false);
      await check();
      await controller.close();
      active = manager();
      controller = await AppController.open(
        directory: directory.path,
        demo: false,
        vault: vault,
        localBankService: active,
      );
      await check();
    } finally {
      await controller?.close();
      await active.close();
      await directory.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
