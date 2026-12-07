// Development-only workflow. Never opens a financial database or starts the
// managed connector. Native caller supplies its fixed stable profile path.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/domain/bank_connection_diagnostics.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

typedef DiagnosticRunner = Future<String> Function(Map<String, Object> input);

class ReadOnlyBankDiagnostic {
  ReadOnlyBankDiagnostic({
    required this.vault,
    required this.supportDirectory,
    required this.runner,
  });
  final SecureVault vault;
  final String supportDirectory;
  final DiagnosticRunner runner;
  static const managedKey = 'cashflow.managed_bank_service.v1';
  static const backendKey = 'cashflow.bank_backend.v1';
  static const bindingKey = 'cashflow.bank_workspace.v1.production';
  static const _cipherLimit = 2 * 1024 * 1024;
  static const _secureLimit = 4 * 1024 * 1024;

  // Only synthetic tests inject a temporary directory. Native executable accepts
  // no profile/database/path override and requires explicit opt-in before access.
  Future<Map<String, Object?>> run() async {
    Uint8List? ciphertext;
    try {
      final data = p.join(supportDirectory, 'data');
      final connector = p.join(data, 'bank-connector');
      for (final path in [supportDirectory, data, connector]) {
        await _existing(path, FileSystemEntityType.directory);
      }
      final securePath = p.join(supportDirectory, 'flutter_secure_storage.dat');
      final lockPath = p.join(supportDirectory, 'cashflow-vault.lock');
      final cipherPath = p.join(connector, 'bank-credentials.enc');
      // PlatformSecureVault uses this coordination file. Require it to exist
      // so an unconfigured profile cannot create one as a side effect.
      await _existing(lockPath, FileSystemEntityType.file);
      final secureBefore = sha256.convert(
        await _readBounded(securePath, _secureLimit),
      );
      ciphertext = await _readBounded(cipherPath, _cipherLimit);
      final cipherBefore = sha256.convert(ciphertext);
      final settings = await runVaultTransaction(vault, (scoped) async {
        final managed = await scoped.read(managedKey);
        final backend = await scoped.read(backendKey);
        final binding = await scoped.read(bindingKey);
        return (managed, backend, binding);
      });
      final managed = _object(settings.$1), backend = _object(settings.$2);
      final instance = backend['instanceId'];
      if (managed['version'] != 1 ||
          managed['environment'] != 'production' ||
          backend['environment'] != 'production' ||
          backend['managed'] != true ||
          !_matches(instance, r'^[A-Za-z0-9_-]{1,128}$') ||
          settings.$3 != instance ||
          !_matches(managed['clientId'], r'^[A-Za-z0-9_-]{10,256}$') ||
          !_matches(managed['secret'], r'^[A-Za-z0-9_-]{20,256}$') ||
          !_matches(managed['vaultKey'], r'^[A-Za-z0-9_-]{43}$')) {
        throw const FormatException();
      }
      final forbidden = <String>[
        managed['clientId'] as String,
        managed['secret'] as String,
        managed['vaultKey'] as String,
        if (managed['pairingKey'] is String) managed['pairingKey'] as String,
        if (backend['pairingKey'] is String) backend['pairingKey'] as String,
      ];
      final output = await runner({
        'version': 1,
        'environment': 'production',
        'clientId': managed['clientId'] as String,
        'secret': managed['secret'] as String,
        'vaultKey': managed['vaultKey'] as String,
        'instanceId': instance as String,
        'ciphertext': base64Encode(ciphertext),
      });
      // Concurrent normal app writes are safe, but invalidate this snapshot's
      // claim of an unchanged profile. Do not silently diagnose stale identity.
      final secureAfter = sha256.convert(
        await _readBounded(securePath, _secureLimit),
      );
      final cipherAfter = sha256.convert(
        await _readBounded(cipherPath, _cipherLimit),
      );
      if (secureBefore != secureAfter || cipherBefore != cipherAfter) {
        return {
          'version': 1,
          'status': 'PROFILE_CHANGED_RETRY',
          'profileUnchanged': false,
        };
      }
      return _safeResult(output, forbidden);
    } catch (_) {
      return {
        'version': 1,
        'status': 'DIAGNOSTIC_FAILED',
        'message': 'Existing connection diagnostics could not be read safely. This helper did not change settings, authorizations, or saved financial records.',
      };
    } finally {
      ciphertext?.fillRange(0, ciphertext.length, 0);
    }
  }

  static bool _matches(Object? value, String pattern) =>
      value is String && RegExp(pattern).hasMatch(value);
  static Map<String, dynamic> _object(String? value) {
    if (value == null || value.length > 16384) throw const FormatException();
    final parsed = jsonDecode(value);
    if (parsed is! Map<String, dynamic>) throw const FormatException();
    return parsed;
  }

  static Future<void> _existing(String path, FileSystemEntityType type) async {
    if (!p.isAbsolute(path) ||
        await FileSystemEntity.type(path, followLinks: false) != type) {
      throw const FileSystemException();
    }
    final resolved = await (type == FileSystemEntityType.directory
        ? Directory(path).resolveSymbolicLinks()
        : File(path).resolveSymbolicLinks());
    final expected = p.normalize(p.absolute(path));
    if (Platform.isWindows
        ? resolved.toLowerCase() != expected.toLowerCase()
        : resolved != expected) {
      throw const FileSystemException();
    }
  }

  static Future<Uint8List> _readBounded(String path, int maximum) async {
    await _existing(path, FileSystemEntityType.file);
    final handle = await File(path).open(mode: FileMode.read);
    try {
      final length = await handle.length();
      if (length < 1 || length > maximum) throw const FileSystemException();
      final bytes = await handle.read(maximum + 1);
      if (bytes.length != length || bytes.length > maximum)
        throw const FileSystemException();
      return bytes;
    } finally {
      await handle.close();
    }
  }

  static Map<String, Object?> _safeResult(
    String output,
    List<String> forbidden,
  ) {
    if (utf8.encode(output).length > 65536 ||
        forbidden.any((secret) => secret.isNotEmpty && output.contains(secret)))
      throw const FormatException();
    final result = jsonDecode(output);
    if (result is! Map<String, dynamic> || result['version'] != 1)
      throw const FormatException();
    final status = result['status'];
    if (status == 'ERROR') {
      const codes = {
        'INVALID_DIAGNOSTIC_INPUT',
        'INVALID_ENCRYPTED_SNAPSHOT',
        'SNAPSHOT_IDENTITY_MISMATCH',
        'SNAPSHOT_CANNOT_BE_READ',
        'TOO_MANY_MATCHING_CONNECTIONS',
        'INVALID_MATCHING_CONNECTION',
        'TARGET_IDENTITY_MISMATCH',
        'DIAGNOSTIC_OPERATION_REJECTED',
        'DIAGNOSTIC_FAILED',
      };
      return {
        'version': 1,
        'status': 'DIAGNOSTIC_FAILED',
        'code': codes.contains(result['code'])
            ? result['code']
            : 'DIAGNOSTIC_FAILED',
        'profileUnchanged': true,
      };
    }
    final count = result['connectionCount'], rows = result['connections'];
    if (rows is! List ||
        count is! int ||
        rows.length != count ||
        count < 0 ||
        count > 4 ||
        (status != 'COMPLETE' && status != 'NO_MATCHING_CONNECTION') ||
        (status == 'NO_MATCHING_CONNECTION' && count != 0) ||
        (status == 'COMPLETE' && count == 0))
      throw const FormatException();
    final reports = <String>[];
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      if (row is! Map<String, dynamic> || row['ordinal'] != index + 1)
        throw const FormatException();
      if (row['status'] == 'PROVIDER_IDENTITY_MISMATCH') {
        reports.add('Connection ${index + 1}: PROVIDER_IDENTITY_MISMATCH');
        continue;
      }
      if (row['status'] != 'DIAGNOSED' || row['connectionId'] is! String)
        throw const FormatException();
      final clean = {...row}
        ..remove('status')
        ..remove('ordinal');
      final diagnostic = BankConnectionDiagnostics.fromJson(
        clean,
        expectedConnectionId: row['connectionId'] as String,
        forbiddenValues: forbidden,
      );
      reports.add(diagnostic.supportReport);
    }
    return {
      'version': 1,
      'status': status,
      'profileUnchanged': true,
      'connectionCount': count,
      'reports': reports,
    };
  }
}

/// Child has no write APIs and can be terminated safely on timeout. Inherits no
/// NODE_OPTIONS, credentials, proxies or shell environment.
Future<String> runDiagnosticChild(
  String nodeExecutable,
  String script,
  Map<String, Object> input,
) async {
  Process? child;
  try {
    child = await Process.start(
      nodeExecutable,
      [script],
      includeParentEnvironment: false,
      environment: {
        if (Platform.environment['SystemRoot'] case final String value)
          'SystemRoot': value,
        if (Platform.environment['WINDIR'] case final String value)
          'WINDIR': value,
      },
      runInShell: false,
    );
    child.stderr.listen((_) {});
    final output = child.stdout
        .fold<BytesBuilder>(BytesBuilder(copy: false), (bytes, chunk) {
          if (bytes.length + chunk.length > 65536)
            throw const FormatException();
          bytes.add(chunk);
          return bytes;
        })
        .then((bytes) => utf8.decode(bytes.takeBytes()));
    final owned = child;
    final result = await Future.wait<Object>([
      output,
      child.exitCode,
      () async {
        owned.stdin.write(jsonEncode(input));
        await owned.stdin.flush();
        await owned.stdin.close();
        return true;
      }(),
    ], eagerError: true).timeout(const Duration(seconds: 140));
    return result.first as String;
  } catch (_) {
    child?.kill();
    throw const FormatException('Diagnostic child failed.');
  } finally {
    if (child != null) await child.stdin.close().catchError((_) {});
  }
}
