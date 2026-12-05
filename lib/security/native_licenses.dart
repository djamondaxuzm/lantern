import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _registered = false;

void registerNativeLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    for (final entry in const {
      'SQLCipher': 'licenses/SQLCipher-4.20.0-LICENSE.md',
      'SQLite': 'licenses/SQLite-LICENSE.md',
      'OpenSSL': 'licenses/OpenSSL-4.1.0-LICENSE.txt',
    }.entries) {
      yield LicenseEntryWithLineBreaks([
        entry.key,
      ], await rootBundle.loadString(entry.value));
    }
  });
}
