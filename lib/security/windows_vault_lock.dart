import 'dart:io';

import 'package:path/path.dart' as p;

/// Serializes the DPAPI JSON read/modify/write cycle across app instances.
/// The upstream backend reloads from disk on every operation; it has no map
/// cache, but its own mutex protects only a single Dart process.
class WindowsVaultLock {
  WindowsVaultLock(this.directory, {this.timeout = const Duration(seconds: 5)});
  final String directory;
  final Duration timeout;
  static Future<void> _pending = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final result = _pending.then((_) => _locked(action));
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<T> _locked<T>(Future<T> Function() action) async {
    await Directory(directory).create(recursive: true);
    final file = await File(p.join(directory, 'cashflow-vault.lock'))
        .open(mode: FileMode.append);
    var locked = false;
    final elapsed = Stopwatch()..start();
    try {
      while (true) {
        try {
          // Nonblocking lock: contention waits asynchronously, never in FFI.
          await file.lock(FileLock.exclusive, 0, 1);
          locked = true;
          break;
        } on FileSystemException catch (error) {
          if (![11, 32, 33].contains(error.osError?.errorCode) ||
              elapsed.elapsed >= timeout) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
      return await action();
    } finally {
      if (locked) await file.unlock(0, 1);
      await file.close();
    }
  }
}
