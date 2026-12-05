import 'dart:convert';
import 'dart:io';

import 'package:cashflow/app_storage.dart';
import 'package:cashflow/security/windows_vault_lock.dart';
// Native failure tests intentionally exercise the vendored backend directly.
// ignore: implementation_imports
import 'package:flutter_secure_storage_windows/src/flutter_secure_storage_windows_ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

Future<Process> _holdFile(String file, {bool byteLock = false}) async {
  final process = await Process.start(
    'powershell.exe',
    [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'$stream = [IO.File]::Open($env:LANTERN_SYNTHETIC_LOCK, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite); ' +
          (byteLock ? r'$stream.Lock(0,1); ' : '') +
          r'Write-Output READY; [Console]::ReadLine() | Out-Null; $stream.Dispose()',
    ],
    environment: {'LANTERN_SYNTHETIC_LOCK': file},
  );
  try {
    expect(
      await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 10)),
      'READY',
    );
    return process;
  } catch (_) {
    process.kill();
    await process.exitCode;
    rethrow;
  }
}

Future<void> _release(Process process) async {
  process.stdin.writeln('release');
  await process.stdin.flush();
  await process.stdin.close();
  try {
    await process.exitCode.timeout(const Duration(seconds: 5));
  } on Object {
    process.kill();
    await process.exitCode;
  }
}

void main() {
  late Directory folder;
  late PathProviderPlatform previousPaths;
  late DpapiJsonFileMapStorage storage;
  late File file;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('lantern-dpapi-fixture-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = StableWindowsStorageProvider(
      previousPaths,
      folder.path,
    );
    storage = DpapiJsonFileMapStorage();
    file = File(p.join(folder.path, 'flutter_secure_storage.dat'));
  });
  tearDown(() async {
    PathProviderPlatform.instance = previousPaths;
    await folder.delete(recursive: true);
  });

  test('real DPAPI roundtrip preserves malformed ciphertext instead of deleting it', () async {
    await storage.save({'synthetic': 'private fixture value'}, {});
    expect(await storage.load({}), {'synthetic': 'private fixture value'});
    expect(
      latin1.decode(await file.readAsBytes()),
      isNot(contains('private fixture value')),
    );
    final corrupt = List<int>.filled(100, 42);
    await file.writeAsBytes(corrupt, flush: true);
    await expectLater(storage.load({}), throwsA(anything));
    expect(await file.readAsBytes(), corrupt);
  }, skip: !Platform.isWindows);

  test(
    'non-file credential path fails closed instead of returning an empty map',
    () async {
      await Directory(file.path).create();
      await expectLater(storage.load({}), throwsA(isA<FileSystemException>()));
      expect(await Directory(file.path).exists(), isTrue);
      await Directory(file.path).delete();
    },
    skip: !Platform.isWindows,
  );

  test('failed Windows atomic rename preserves prior ciphertext and does not retry forever', () async {
    await storage.save({'synthetic': 'original value'}, {});
    final original = await file.readAsBytes();
    final holder = await _holdFile(file.path);
    try {
      await expectLater(
        Future<void>.sync(
          () => storage.save({'synthetic': 'must not commit'}, {}),
        ).timeout(const Duration(seconds: 3)),
        throwsA(isA<FileSystemException>()),
      );
      expect(await file.readAsBytes(), original);
    } finally {
      await _release(holder);
    }
    expect(await storage.load({}), {'synthetic': 'original value'});
    expect(folder.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  }, skip: !Platform.isWindows);

  test(
    'vault OS lock has a bounded wait when another process owns it',
    () async {
      final holder = await _holdFile(
        p.join(folder.path, 'cashflow-vault.lock'),
        byteLock: true,
      );
      var entered = false;
      final elapsed = Stopwatch()..start();
      try {
        await expectLater(
          WindowsVaultLock(
            folder.path,
            timeout: const Duration(milliseconds: 100),
          ).run(() async {
            entered = true;
          }),
          throwsA(isA<FileSystemException>()),
        );
        expect(entered, isFalse);
        expect(elapsed.elapsed, lessThan(const Duration(seconds: 2)));
      } finally {
        await _release(holder);
      }
      await WindowsVaultLock(folder.path).run(() async {
        entered = true;
      });
      expect(entered, isTrue);
    },
    skip: !Platform.isWindows,
  );

  test(
    'separate guard instances serialize complete disk read-modify-write cycles',
    () async {
      await storage.save({}, {});
      await Future.wait(
        List.generate(
          12,
          (i) => WindowsVaultLock(folder.path).run(() async {
            final values = await storage.load({});
            await Future<void>.delayed(const Duration(milliseconds: 1));
            values['fixture-$i'] = '$i';
            await storage.save(values, {});
          }),
        ),
      );
      expect(await storage.load({}), {
        for (var i = 0; i < 12; i++) 'fixture-$i': '$i',
      });
    },
    skip: !Platform.isWindows,
  );
}
