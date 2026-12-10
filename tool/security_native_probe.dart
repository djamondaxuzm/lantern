// Standalone native-plugin check. Never starts the app or opens its databases.
// Invoked only by the development MCP client with --native-security.
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:cashflow/app_storage.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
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
    if ((arguments.length != 2 && arguments.length != 3) ||
        arguments.first != '--report' ||
        (arguments.length == 3 && arguments.last != '--inspect-modules')) {
      exit(64);
    }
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
  var ownsLedgerEntry = false;
  final ledgerId = '${id}_ledger';
  final ledgerVaultEntry = 'cashflow.database.v1.$ledgerId';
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
    final ledgerPath =
        '${directory.path}${Platform.pathSeparator}synthetic-ledger.sqlite';
    if (await vault.read(ledgerVaultEntry) != null)
      throw StateError('Synthetic ledger key collision.');
    ownsLedgerEntry = true;
    final ledgerKey = await DatabaseKeyManager(vault)
        .keyForDatabase(ledgerPath, databaseId: ledgerId);
    FinanceRepository? repository;
    try {
      repository = await FinanceRepository.open(
        ledgerPath,
        encryptionKey: ledgerKey,
      );
      await repository.addAccount(
        name: 'Synthetic release checking',
        institution: 'Synthetic fixture',
        kind: AccountKind.checking,
        openingBalanceMinor: 10000,
      );
      final account = (await repository.getAccounts()).single;
      await repository.addEntry(
        accountId: account.id,
        occurredOn: DateTime.now(),
        payee: 'Synthetic release expense',
        category: 'Fixture',
        kind: FlowKind.expense,
        amountMinor: -1234,
      );
      if ((await repository.getAccounts()).single.balanceMinor != 8766 ||
          (await repository.report(DateRange())).expenseMinor != 1234)
        throw StateError('Synthetic repository totals did not reconcile.');
      await repository.close();
      repository = null;
      if (hasPlaintextSqliteHeader(ledgerPath))
        throw StateError('Synthetic repository was not encrypted.');
      repository = await FinanceRepository.open(
        ledgerPath,
        encryptionKey: ledgerKey,
      );
      if ((await repository.getAccounts()).single.balanceMinor != 8766 ||
          (await repository.transactions(DateRange()))
                  .entries
                  .single
                  .amountMinor !=
              -1234)
        throw StateError('Synthetic repository did not reopen consistently.');
      await repository.close();
      repository = null;
      final checked = openEncryptedDatabase(
        ledgerPath,
        ledgerKey,
        validateLegacy: (_) {},
      );
      try {
        if (checked.userVersion != currentFinanceSchemaVersion ||
            checked.select('PRAGMA foreign_key_check').isNotEmpty)
          throw StateError('Synthetic repository schema verification failed.');
        result['repositorySchemaVersion'] = checked.userVersion;
      } finally {
        checked.close();
      }
      result['repositoryExactBalanceMinor'] = 8766;
      result['repositoryReopened'] = true;
    } finally {
      await repository?.close();
      ledgerKey.fillRange(0, ledgerKey.length, 0);
    }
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
      if (ownsLedgerEntry) {
        await vault.delete(ledgerVaultEntry);
        if (await vault.read(ledgerVaultEntry) != null)
          throw StateError('Synthetic ledger key cleanup failed.');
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
      // The release inspector must enumerate loaded DLLs after these checks.
      // Opt in to a bounded inspection window; standalone reports still exit
      // immediately, and a crashed inspector cannot leave this helper alive.
      if (arguments.contains('--inspect-modules')) {
        await Future<void>.delayed(const Duration(seconds: 20));
      }
      // Report-mode probes are noninteractive helpers. The MCP/VM-service
      // mode (without --report) stays alive until its caller stops it.
      exit(result['success'] == true ? 0 : 1);
    }
  }
}
