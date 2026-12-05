import 'package:cashflow/app_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _RenamedProductProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async =>
      r'C:\fixture\dev.djamondaxuzm\Lantern';
  @override
  Future<String?> getTemporaryPath() async => r'C:\fixture\Temp';
  @override
  Future<String?> getApplicationCachePath() async => r'C:\fixture\cache';
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      r'C:\fixture\Documents';
}

void main() {
  test(
    'Windows rename retains the verified original company and product path',
    () {
      expect(
        legacyWindowsSupportPath(r'C:\Users\fixture\AppData\Roaming'),
        r'C:\Users\fixture\AppData\Roaming\dev.djamondaxuzm\Cashflow',
      );
    },
  );
  test(
    'app and Windows vault path-provider calls share the pinned legacy path',
    () async {
      final original = PathProviderPlatform.instance;
      final expected = legacyWindowsSupportPath(r'C:\fixture');
      PathProviderPlatform.instance = StableWindowsStorageProvider(
        _RenamedProductProvider(),
        expected,
      );
      try {
        // The Windows secure-storage FFI implementation calls this exact public
        // function. It must see the same identity as the application database.
        expect((await getStableApplicationSupportDirectory()).path, expected);
        expect((await getApplicationSupportDirectory()).path, expected);
        expect(
          await PathProviderPlatform.instance.getTemporaryPath(),
          r'C:\fixture\Temp',
        );
        expect(
          await PathProviderPlatform.instance.getApplicationDocumentsPath(),
          r'C:\fixture\Documents',
        );
        expect(
          await PathProviderPlatform.instance.getApplicationCachePath(),
          r'C:\fixture\cache',
        );
      } finally {
        PathProviderPlatform.instance = original;
      }
    },
  );
}
