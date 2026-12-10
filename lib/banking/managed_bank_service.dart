import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../security/secure_vault.dart';
import 'bank_backend.dart';

class LocalBankEndpoint {
  const LocalBankEndpoint(
    this.url,
    this.pairingKey,
    this.instanceId,
    this.environment,
  );
  final String url;
  final String pairingKey;
  final String instanceId;
  final String environment;
}

/// Owns only the connector launched by this app. Existing remote services and
/// legacy protected configurations are never stopped, deleted, or migrated.
class ManagedBankService {
  ManagedBankService({
    required this.vault,
    required this.directory,
    String? nodeExecutable,
    String? serverScript,
  }) : nodeExecutable =
           nodeExecutable ??
           p.join(
             File(Platform.resolvedExecutable).parent.path,
             'runtime',
             Platform.isWindows ? 'node.exe' : 'node',
           ),
       serverScript =
           serverScript ??
           p.join(
             File(Platform.resolvedExecutable).parent.path,
             'backend',
             'managed-server.mjs',
           );

  static const settingKey = 'cashflow.managed_bank_service.v1';
  final SecureVault vault;
  final String directory;
  final String nodeExecutable;
  final String serverScript;
  Process? _child;
  LocalBankEndpoint? _endpoint;
  Future<LocalBankEndpoint>? _starting;
  bool _closed = false;

  Future<bool> get available async =>
      await File(nodeExecutable).exists() && await File(serverScript).exists();

  Future<bool> get configured async => await vault.read(settingKey) != null;

  String _randomKey() {
    final random = Random.secure();
    return base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  Future<void> configure({
    required String clientId,
    required String secret,
    String environment = 'production',
  }) async {
    if (_starting != null || _closed) {
      throw const BankConnectionException(
        'Restart Lantern before changing its local bank credentials.',
      );
    }
    clientId = clientId.trim();
    secret = secret.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{10,256}$').hasMatch(clientId) ||
        !RegExp(r'^[A-Za-z0-9_-]{20,256}$').hasMatch(secret) ||
        !['production', 'sandbox'].contains(environment)) {
      throw const BankConnectionException(
        'Enter the client ID and matching Plaid API secret from your own Plaid account.',
      );
    }
    if (!await available) {
      throw const BankConnectionException(
        'This installation is missing its bank connector. Install the complete Lantern package and try again.',
      );
    }
    final running = _child;
    if (running != null) await _stop(running);
    await runVaultTransaction(vault, (scoped) async {
      final saved = await scoped.read(settingKey);
      final previous = saved == null ? null : _decode(saved);
      if (previous != null &&
          (previous['clientId'] != clientId ||
              previous['environment'] != environment)) {
        throw const BankConnectionException(
          'This local connector belongs to a different Plaid account or environment. Its saved bank connections were kept.',
        );
      }
      if (previous == null &&
          await File(p.join(directory, 'bank-credentials.enc')).exists()) {
        throw const BankConnectionException(
          'Existing encrypted bank credentials need their original protected settings. No replacement keys were created.',
        );
      }
      final next = <String, dynamic>{
        'version': 1,
        'clientId': clientId,
        'secret': secret,
        'environment': environment,
        'pairingKey': previous?['pairingKey'] ?? _randomKey(),
        'vaultKey': previous?['vaultKey'] ?? _randomKey(),
      };
      // A failed verified write can still have persisted; never regenerate its
      // keys on retry. A subsequent start reads the actual protected record.
      await scoped.write(settingKey, jsonEncode(next));
    });
  }

  Map<String, dynamic> _decode(String saved) {
    try {
      final value = jsonDecode(saved) as Map<String, dynamic>;
      if (value['version'] != 1 ||
          !['production', 'sandbox'].contains(value['environment']) ||
          !RegExp(r'^[A-Za-z0-9_-]{10,256}$')
              .hasMatch(value['clientId'] as String) ||
          !RegExp(r'^[A-Za-z0-9_-]{20,256}$')
              .hasMatch(value['secret'] as String) ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$')
              .hasMatch(value['pairingKey'] as String) ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$')
              .hasMatch(value['vaultKey'] as String)) {
        throw const FormatException();
      }
      return value;
    } catch (_) {
      throw const BankConnectionException(
        'The protected local bank settings cannot be read. Existing credentials were kept; no replacement keys were created.',
      );
    }
  }

  Future<LocalBankEndpoint> start() {
    if (_closed)
      return Future.error(
        const BankConnectionException('The local connector is closed.'),
      );
    if (_endpoint != null && _child != null) return Future.value(_endpoint);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<LocalBankEndpoint> _start() async {
    if (!await available) {
      throw const BankConnectionException(
        'The bundled bank connector is missing. Install the complete Lantern package to enable bank updates.',
      );
    }
    final saved = await vault.read(settingKey);
    if (saved == null) {
      throw const BankConnectionException(
        'Set up your Plaid account in Lantern before connecting a bank.',
      );
    }
    final config = _decode(saved);
    final type = await FileSystemEntity.type(directory, followLinks: false);
    if (!p.isAbsolute(directory) || type == FileSystemEntityType.link) {
      throw const BankConnectionException(
        'The local bank storage location is not valid. Existing files were kept.',
      );
    }
    await Directory(directory).create(recursive: true);
    Process? child;
    try {
      if (_closed) throw StateError('Closed');
      child = await Process.start(
        nodeExecutable,
        [serverScript],
        workingDirectory: p.dirname(serverScript),
        includeParentEnvironment: false,
        environment: {
          if (Platform.environment['SystemRoot'] case final String value)
            'SystemRoot': value,
          if (Platform.environment['WINDIR'] case final String value)
            'WINDIR': value,
        },
        runInShell: false,
      );
      _child = child;
      final owned = child;
      unawaited(
        child.exitCode.then((_) {
          if (identical(_child, owned)) {
            _child = null;
            _endpoint = null;
          }
        }),
      );
      // Drain diagnostics without persisting or exposing provider secrets.
      child.stderr.listen((_) {});
      final firstLine = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 20));
      // Listen for both failures immediately: a child that exits early can
      // fail its output and its stdin pipe independently.
      final startup = await Future.wait<String>([
        firstLine,
        () async {
          owned.stdin.writeln(jsonEncode({...config, 'directory': directory}));
          await owned.stdin.flush();
          return '';
        }(),
      ], eagerError: true);
      final ready = jsonDecode(startup.first) as Map<String, dynamic>;
      if (_closed ||
          ready['version'] != 1 ||
          ready['status'] != 'ready' ||
          ready['environment'] != config['environment'] ||
          ready['port'] is! int ||
          (ready['port'] as int) < 1 ||
          (ready['port'] as int) > 65535 ||
          ready['instanceId'] is! String ||
          (ready['instanceId'] as String).isEmpty) {
        throw StateError('Invalid startup response');
      }
      final endpoint = LocalBankEndpoint(
        'http://127.0.0.1:${ready['port']}',
        config['pairingKey'] as String,
        ready['instanceId'] as String,
        ready['environment'] as String,
      );
      final probe = BankBackend(endpoint.url, endpoint.pairingKey);
      try {
        if (await probe.check() != endpoint.environment ||
            probe.instanceId != endpoint.instanceId) {
          throw StateError('Connector identity mismatch');
        }
      } finally {
        probe.close();
      }
      _endpoint = endpoint;
      return endpoint;
    } catch (_) {
      if (child != null) await _stop(child);
      throw const BankConnectionException(
        'Lantern could not start its bank connector. Close any other Lantern window and try again. Your saved credentials and transactions were kept.',
      );
    } finally {
      config.remove('secret');
      config.remove('vaultKey');
      config.remove('pairingKey');
    }
  }

  Future<void> _stop(Process child) async {
    try {
      await child.stdin.close();
    } catch (_) {}
    try {
      await child.exitCode.timeout(const Duration(seconds: 90));
    } on TimeoutException {
      // The child will finish its bounded provider operation and release the
      // encrypted vault itself. Never kill it during token persistence.
      throw const BankConnectionException(
        'The bank connector is still finishing an update. Wait briefly before reopening Lantern.',
      );
    }
    if (identical(_child, child)) {
      _child = null;
      _endpoint = null;
    }
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _starting;
    } catch (_) {}
    final child = _child;
    if (child != null) await _stop(child);
  }
}
