// Development-only native support probe, never a consumer app entry point.
// No AppController, FinanceRepository, database keys, or managed service import.
import 'dart:convert';
import 'dart:io';

import 'package:cashflow/app_storage.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'bank_diagnostic_reader.dart';

bool bankDiagnosticWasAuthorized(List<String> arguments) =>
    arguments.length == 1 && arguments.single == '--read-existing-monterey';

Future<void> main(List<String> arguments) async {
  Map<String, Object?> result = {
    'version': 1,
    'status': 'EXPLICIT_AUTHORIZATION_REQUIRED',
    'message': 'This development probe has not accessed any bank profile.',
  };
  // Building or double-clicking the executable cannot silently read real keys.
  if (bankDiagnosticWasAuthorized(arguments)) {
    try {
      if (!Platform.isWindows) throw UnsupportedError('Windows required');
      WidgetsFlutterBinding.ensureInitialized();
      await initializeAppStorage();
      // The platform path getter returns the pinned path without creating it.
      final support = await PathProviderPlatform.instance
          .getApplicationSupportPath();
      if (support == null) throw const FileSystemException();
      final packageDirectory = File(Platform.resolvedExecutable).parent.path;
      result = await ReadOnlyBankDiagnostic(
        vault: PlatformSecureVault(),
        supportDirectory: support,
        runner: (input) => runDiagnosticChild(
          p.join(packageDirectory, 'runtime', 'node.exe'),
          p.join(packageDirectory, 'backend', 'bank-diagnostic-probe.mjs'),
          input,
        ),
      ).run();
    } catch (_) {
      result = {
        'version': 1,
        'status': 'DIAGNOSTIC_FAILED',
        'message': 'The read-only diagnostic could not complete. No financial database was opened.',
      };
    }
  }
  // Only the sanitized result is written, beside this development executable.
  // Never write diagnostics or temporary plaintext anywhere in the app profile.
  try {
    final report = File(
      p.join(
        File(Platform.resolvedExecutable).parent.path,
        'monterey-diagnostic.json',
      ),
    );
    await report.writeAsString(jsonEncode(result), flush: true);
  } catch (_) {
    exit(1);
  }
  exit(
    result['status'] == 'COMPLETE' ||
            result['status'] == 'NO_MATCHING_CONNECTION'
        ? 0
        : 1,
  );
}
