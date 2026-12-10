// An explicit packaging check, separate from the app's normal unit/widget suite.
// Run using the official Dart MCP run_tests tool after making a portable folder.
import 'dart:convert';
import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final root = Directory.current.absolute.path;
  final artifact =
      Platform.environment['CASHFLOW_PORTABLE_DIR'] ??
      p.join(root, 'outputs', 'Windows-security-probe');
  final available =
      Platform.isWindows &&
      File(p.join(artifact, 'Lantern.exe')).existsSync() &&
      File(p.join(artifact, 'cashflow-native-probe.json')).existsSync();
  test(
    'isolated release probe loads bundled runtime and native encrypted storage',
    () async {
      final powershell = p.join(
        Platform.environment['SystemRoot'] ?? r'C:\Windows',
        'System32',
        'WindowsPowerShell',
        'v1.0',
        'powershell.exe',
      );
      final reportPath = p.join(
        root,
        'outputs',
        'validation',
        'portable-runtime-probe.json',
      );
      final result = await Process.run(powershell, [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        p.join(root, 'tool', 'windows_runtime_probe.ps1'),
        '-ArtifactDirectory',
        artifact,
        '-ReportPath',
        reportPath,
      ]).timeout(const Duration(seconds: 30));
      expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
      final report = jsonDecode(
        await File(reportPath).readAsString(),
      ) as Map<String, dynamic>;
      expect(report['success'], isTrue);
      expect(report['stoppedOwnProcess'], isTrue);
      expect(report['modules'], hasLength(3));
      expect(report['databaseAsset'], ['absolute', 'sqlcipher.dll']);
      expect((report['databaseModule'] as Map)['name'], 'sqlcipher.dll');
      expect(report['vanillaSqliteLoaded'], isFalse);
      final security = report['nativeSecurity'] as Map<String, dynamic>;
      expect(security['success'], isTrue);
      expect(security['syntheticFixturesRemoved'], isTrue);
      expect(security['encryptedDatabaseReopened'], isTrue);
      expect(security['legacyVaultPathPreserved'], isTrue);
      expect(security['isolatedVaultFile'], isTrue);
      expect(security['vaultFileLockUsed'], isTrue);
      expect(security['repositorySchemaVersion'], currentFinanceSchemaVersion);
      expect(security['repositoryExactBalanceMinor'], 8766);
      expect(security['repositoryReopened'], isTrue);
    },
    skip: available ? false : 'Requires an isolated Windows probe artifact, never the personal-data app.',
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
