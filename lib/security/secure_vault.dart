import 'dart:io';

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

class SecureStorageException implements Exception {
  const SecureStorageException();

  @override
  String toString() =>
      'The device secure store is unavailable. Unlock your device and try again. '
      'Existing keys and records have not been reset.';
}

class PlatformSecureVault implements SecureVault {
  PlatformSecureVault({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            // Never let a failed key unwrap silently erase the database key.
            aOptions: AndroidOptions(
              resetOnError: false,
              storageNamespace: 'cashflow_secure_v1',
            ),
            iOptions: IOSOptions(
              accountName: 'dev.djamondaxuzm.cashflow',
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
            // Active Windows storage is DPAPI at the pinned legacy support
            // path. Never consult the ProductName-based old C++ backend.
            wOptions: WindowsOptions(useBackwardCompatibility: false),
          );

  final FlutterSecureStorage _storage;

  Future<T> _protected<T>(Future<T> Function() action) async {
    await initializeAppStorage();
    if (!Platform.isWindows) return action();
    final directory = await getStableApplicationSupportDirectory();
    return WindowsVaultLock(directory.path).run(action);
  }

  @override
  Future<String?> read(String key) async {
    try {
      return await _protected(() => _storage.read(key: key));
    } catch (_) {
      // Platform exception details can contain the credential or query.
      throw const SecureStorageException();
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _protected(() async {
        await _storage.write(key: key, value: value);
        if (await _storage.read(key: key) != value) {
          throw const SecureStorageException();
        }
      });
    } catch (_) {
      throw const SecureStorageException();
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _protected(() async {
        await _storage.delete(key: key);
        if (await _storage.read(key: key) != null) {
          throw const SecureStorageException();
        }
      });
    } catch (_) {
      throw const SecureStorageException();
    }
  }
}
