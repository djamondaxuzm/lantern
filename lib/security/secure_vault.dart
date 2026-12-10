import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../app_storage.dart';
import 'windows_vault_lock.dart';

/// Only the operating system's protected credential store implements this in
/// production. Tests inject their own isolated, in-memory implementation.
abstract interface class SecureVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Keeps related settings changes and any compensation under one lock.
/// The scoped vault must only be used inside the awaited callback.
abstract interface class TransactionalSecureVault implements SecureVault {
  Future<T> transaction<T>(Future<T> Function(SecureVault vault) operation);
}

final _fallbackTransactions = Expando<Future<void>>();

Future<T> runVaultTransaction<T>(
  SecureVault vault,
  Future<T> Function(SecureVault scopedVault) operation,
) {
  if (vault is TransactionalSecureVault) return vault.transaction(operation);
  // Test/injected vaults have no platform storage to lock. Serialize callbacks
  // sharing the same injected instance without changing the fixture interface.
  final previous = _fallbackTransactions[vault] ?? Future<void>.value();
  final result = previous.then((_) => operation(vault));
  _fallbackTransactions[vault] = result.then<void>(
    (_) {},
    onError: (Object _, StackTrace _) {},
  );
  return result;
}

class SecureStorageException implements Exception {
  const SecureStorageException();

  @override
  String toString() =>
      'The device secure store is unavailable. Unlock your device and try again. '
      'Existing keys and records have not been reset.';
}

class PlatformSecureVault implements TransactionalSecureVault {
  PlatformSecureVault({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(
              resetOnError: false,
              storageNamespace: 'cashflow_secure_v1',
            ),
            iOptions: IOSOptions(
              accountName: 'dev.djamondaxuzm.cashflow',
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
            wOptions: WindowsOptions(useBackwardCompatibility: false),
          );

  final FlutterSecureStorage _storage;

  @override
  Future<T> transaction<T>(
    Future<T> Function(SecureVault vault) operation,
  ) async {
    await initializeAppStorage();
    final directory = await getStableApplicationSupportDirectory();
    // The existing lock uses dart:io file locks and also serializes this
    // isolate. Use it on every supported platform so ordinary operations and
    // multi-record updates share the same exclusion boundary.
    return WindowsVaultLock(directory.path).run(() async {
      final scoped = _UnlockedSecureVault(_storage);
      try {
        return await operation(scoped);
      } finally {
        await scoped.finish();
      }
    });
  }

  @override
  Future<String?> read(String key) async {
    try {
      return await transaction((vault) => vault.read(key));
    } catch (_) {
      throw const SecureStorageException();
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await transaction((vault) => vault.write(key, value));
    } catch (_) {
      throw const SecureStorageException();
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await transaction((vault) => vault.delete(key));
    } catch (_) {
      throw const SecureStorageException();
    }
  }
}

/// Uses the already-held lock; calling PlatformSecureVault again here would
/// deadlock. Never expose raw platform errors, which can include credentials.
class _UnlockedSecureVault implements SecureVault {
  _UnlockedSecureVault(this.storage);
  final FlutterSecureStorage storage;
  bool _active = true;
  final List<Future<void>> _pending = [];

  Future<T> _run<T>(Future<T> Function() operation) {
    if (!_active) return Future<T>.error(const SecureStorageException());
    final result = Future<T>.sync(operation).catchError(
      (Object _, StackTrace _) => throw const SecureStorageException(),
    );
    _pending.add(
      result.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    return result;
  }

  Future<void> finish() async {
    _active = false;
    await Future.wait(_pending);
  }

  @override
  Future<String?> read(String key) => _run(() => storage.read(key: key));

  @override
  Future<void> write(String key, String value) => _run(() async {
    await storage.write(key: key, value: value);
    if (await storage.read(key: key) != value) {
      throw const SecureStorageException();
    }
  });

  @override
  Future<void> delete(String key) => _run(() async {
    await storage.delete(key: key);
    if (await storage.read(key: key) != null) {
      throw const SecureStorageException();
    }
  });
}
