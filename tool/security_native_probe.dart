// Standalone native-plugin check. Never starts the app or opens its databases.
// Invoked only by the development MCP client with --native-security.
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:cashflow/app_storage.dart';
import 'package:cashflow/security/database_keys.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

Future<void> main(List<String> arguments) async {
  // Release-mode packaging checks cannot use the Dart VM service. Only this
  // separate development entry point accepts a path for its synthetic report.
  String? reportPath;
  if (arguments.isNotEmpty) {
    if (arguments.length != 2 || arguments.first != '--report') exit(64);
    reportPath = arguments[1];
  }
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('Checking synthetic encrypted storage')),
    ),
  );
  final result = <String, Object?>{'complete': false};
  registerExtension('ext.cashflow.securityProbe', (_, _) async {
    return ServiceExtensionResponse.result(jsonEncode(result));
  });
  final vault = PlatformSecureVault();
  final id = 'native_probe_${DateTime.now().microsecondsSinceEpoch}';
  final entry = 'cashflow.database.v1.$id';
  Directory? directory;
  final originalPaths = PathProviderPlatform.instance;
  String? syntheticVaultPath;
  var ownsEntry = false;
  try {
    directory = await Directory.systemTemp.createTemp(
      'cashflow_native_security_',
    );
    if (Platform.isWindows) {
      // Test the real DPAPI backend under the renamed executable without
      // opening or rewriting the user's real secure-storage JSON file.
      syntheticVaultPath = legacyWindowsSupportPath(directory.path);
      PathProviderPlatform.instance = StableWindowsStorageProvider(
        originalPaths,
        syntheticVaultPath,
      );
    }
    if (await vault.read(entry) != null) {
      throw StateError('Synthetic entry collision.');
    }
    ownsEntry = true;
    final path = '${directory.path}${Platform.pathSeparator}synthetic.db';
    final first = await DatabaseKeyManager(vault)
        .keyForDatabase(path, databaseId: id);
    if (syntheticVaultPath != null) {
      if (!File(
        '$syntheticVaultPath${Platform.pathSeparator}flutter_secure_storage.dat',
      ).existsSync()) {
        throw StateError(
          'Native vault did not use its pinned isolated legacy path.',
        );
      }
      result['legacyVaultPathPreserved'] = true;
      result['isolatedVaultFile'] = true;
      if (!File(
        '$syntheticVaultPath${Platform.pathSeparator}cashflow-vault.lock',
      ).existsSync()) {
        throw StateError('Native vault did not acquire its shared file lock.');
      }
      result['vaultFileLockUsed'] = true;
    }
    final database = openEncryptedDatabase(path, first, validateLegacy: (_) {});
    try {
      result['cipherVersion'] = database
          .select('PRAGMA cipher_version')
          .single
          .values
          .single;
      result['cryptoProvider'] = database
          .select('PRAGMA cipher_provider')
          .single
          .values
          .single;
      result['cryptoProviderVersion'] = database
          .select('PRAGMA cipher_provider_version')
          .single
          .values
          .single;
      database.execute('CREATE TABLE synthetic(value INTEGER)');
      database.execute('INSERT INTO synthetic VALUES(12345)');
    } finally {
      database.close();
      first.fillRange(0, first.length, 0);
    }
    final second = await DatabaseKeyManager(PlatformSecureVault())
        .keyForDatabase(path, databaseId: id);
    final reopened = openEncryptedDatabase(
      path,
      second,
      validateLegacy: (_) {},
    );
    try {
      if (reopened.select('SELECT value FROM synthetic').single.values.single !=
              12345 ||
          hasPlaintextSqliteHeader(path)) {
        throw StateError('Synthetic ciphertext verification failed.');
      }
    } finally {
      reopened.close();
      second.fillRange(0, second.length, 0);
    }
    result['vaultRoundTrip'] = true;
    result['encryptedDatabaseReopened'] = true;
    result['success'] = true;
  } catch (_) {
    result['success'] = false;
    result['error'] = 'Native protected-storage probe failed.';
  } finally {
    try {
      if (ownsEntry) {
        await vault.delete(entry);
        if (await vault.read(entry) != null) {
          throw StateError('Synthetic entry cleanup failed.');
        }
      }
      if (directory != null) await directory.delete(recursive: true);
      result['syntheticFixturesRemoved'] = true;
    } catch (_) {
      result['success'] = false;
      result['error'] = 'Synthetic protected-storage cleanup failed.';
    }
    PathProviderPlatform.instance = originalPaths;
    result['complete'] = true;
    if (reportPath != null) {
      final report = File(reportPath);
      await report.parent.create(recursive: true);
      final stagedReport = File('$reportPath.tmp');
      await stagedReport.writeAsString(jsonEncode(result), flush: true);
      await stagedReport.rename(reportPath);
    }
  }
}
