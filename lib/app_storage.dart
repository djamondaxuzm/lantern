import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';

Future<void>? _initialization;

/// Pin the original identity before either the database or Windows DPAPI vault
/// asks path_provider for storage. ProductName is display branding, not identity.
Future<void> initializeAppStorage() => _initialization ??= _initialize();

Future<void> _initialize() async {
  try {
    if (!Platform.isWindows) return;
    final current = PathProviderPlatform.instance;
    if (current is StableWindowsStorageProvider) return;
    final roaming = await PathProviderWindows().getPath(
      WindowsKnownFolder.RoamingAppData,
    );
    if (roaming == null || roaming.isEmpty) {
      throw const FileSystemException(
        'The device application storage is unavailable.',
      );
    }
    PathProviderPlatform.instance = StableWindowsStorageProvider(
      current,
      legacyWindowsSupportPath(roaming),
    );
  } catch (_) {
    _initialization = null;
    rethrow;
  }
}

String legacyWindowsSupportPath(String roamingAppData) =>
    p.windows.join(roamingAppData, 'dev.djamondaxuzm', 'Cashflow');

Future<Directory> getStableApplicationSupportDirectory() async {
  await initializeAppStorage();
  return getApplicationSupportDirectory();
}

/// The Windows secure-storage 4.2.2 FFI backend consults this same platform
/// interface for flutter_secure_storage.dat; overriding only the app's own
/// database path would strand its encryption keys after a ProductName change.
class StableWindowsStorageProvider extends PathProviderPlatform {
  StableWindowsStorageProvider(this.delegate, this.supportPath);
  final PathProviderPlatform delegate;
  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
  @override
  Future<String?> getTemporaryPath() => delegate.getTemporaryPath();
  @override
  Future<String?> getApplicationCachePath() =>
      delegate.getApplicationCachePath();
  @override
  Future<String?> getApplicationDocumentsPath() =>
      delegate.getApplicationDocumentsPath();
  @override
  Future<String?> getLibraryPath() => delegate.getLibraryPath();
  @override
  Future<String?> getDownloadsPath() => delegate.getDownloadsPath();
  @override
  Future<String?> getExternalStoragePath() => delegate.getExternalStoragePath();
  @override
  Future<List<String>?> getExternalCachePaths() =>
      delegate.getExternalCachePaths();
  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) =>
      delegate.getExternalStoragePaths(type: type);
}
