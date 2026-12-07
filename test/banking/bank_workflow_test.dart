import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/banking/bank_backend.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_vault.dart';

const pairingKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

/// Real local HTTP boundary, fake provider data, real encrypted repository.
class FixtureBackend {
  late HttpServer server;
  bool connected = false;
  bool failSync = false;
  bool invalidDate = false;
  bool wrongConnection = false;
  bool invalidPending = false;
  bool failConnectionList = false;
  bool malformedConnectionList = false;
  int? rawStatus;
  bool holdStatusBody = false;
  int protocolVersion = 1;
  String environment = 'sandbox';
  String instanceId = 'fixture-backend-one';
  String linkUrl = 'https://cdn.plaid.com/link/fixture';
  int syncCalls = 0;
  int bankBalance = 100000;
  final requests = <Map<String, dynamic>>[];
  String get url => 'http://127.0.0.1:${server.port}';
  Map<String, Object?> account({bool entries = false}) => {
    'id': 'checking',
    'name': 'Bank checking',
    'institution': 'Fixture Bank',
    'currency': 'USD',
    'kind': 'checking',
    'balanceMinor': bankBalance,
    'availableBalanceMinor': 99900,
    'transactionsComplete': false,
    'transactions': entries
        ? [
            {
              'id': 'entry-1',
              'occurredOn': invalidDate ? '2026-02-31' : '2026-12-04',
              'amountMinor': -1250,
              'description': 'Lunch',
              'isPending': invalidPending ? 'false' : false,
              'kindHint': 'expense',
              'categoryHint': 'Food',
            },
          ]
        : [],
    'removedTransactionIds': [],
  };

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final input = await utf8.decoder.bind(request).join();
      final body = input.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(input) as Map<String, dynamic>;
      requests.add({
        'path': request.uri.path,
        'method': request.method,
        ...body,
      });
      if (request.uri.path == '/v1/status' && rawStatus != null) {
        request.response.statusCode = rawStatus!;
        request.response.headers.contentType = ContentType.html;
        request.response.write('<html>Synthetic proxy response</html>');
        if (holdStatusBody) {
          unawaited(
            request.response.done.then<void>(
              (_) {},
              onError: (Object _, StackTrace __) {},
            ),
          );
          await request.response.flush();
          return;
        }
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.json;
      Object response;
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $pairingKey') {
        request.response.statusCode = 401;
        response = {
          'error': {'code': 'UNAUTHORIZED', 'message': 'Pairing key rejected'},
        };
      } else {
        switch (request.uri.path) {
          case '/v1/status':
            response = {
              'version': protocolVersion,
              'provider': 'plaid',
              'environment': environment,
              'instanceId': instanceId,
            };
          case '/v1/connections':
            if (failConnectionList) {
              request.response.statusCode = 503;
              response = {
                'error': {
                  'code': 'PROVIDER_UNAVAILABLE',
                  'message': 'Synthetic discovery unavailable',
                },
              };
              break;
            }
            response = {
              'connections': malformedConnectionList
                  ? 'invalid'
                  : connected
                  ? [
                      {'id': 'item-1', 'institution': 'Fixture Bank'},
                    ]
                  : [],
            };
          case '/v1/link':
            response = {'sessionId': 'session-1', 'url': linkUrl};
          case '/v1/link/session-1':
            connected = true;
            response = request.method == 'DELETE'
                ? {'cancelled': true}
                : {
                    'status': 'ready',
                    'connectionId': 'item-1',
                    'accounts': [account()],
                    'warnings': [],
                  };
          case '/v1/connections/item-1/accounts':
            response = {
              'connectionId': 'item-1',
              'accounts': [account()],
              'warnings': [],
            };
          case '/v1/connections/item-1':
            connected = false;
            response = {'disconnected': true};
          case '/v1/sync':
            syncCalls++;
            if (failSync) {
              request.response.statusCode = 503;
              response = {
                'error': {
                  'code': 'PROVIDER_UNAVAILABLE',
                  'message': 'Synthetic bank is temporarily unavailable.',
                },
              };
            } else {
              response = {
                'connectionId': wrongConnection ? 'wrong-item' : 'item-1',
                'accounts': [account(entries: true)],
                'nextCursor': 'cursor-1',
                'fetchedAt': '2026-12-04T12:00:00Z',
                'warnings': [],
              };
            }
          default:
            request.response.statusCode = 404;
            response = {
              'error': {'code': 'NOT_FOUND', 'message': 'Unknown test route'},
            };
        }
      }
      request.response.write(jsonEncode(response));
      await request.response.close();
    });
  }

  Future<void> close() => server.close(force: true);
}

class SetupFaultVault extends TestVault {
  Future<void> Function(String key, String value)? beforeWrite;
  Future<void> Function(String key, String value)? afterWrite;

  @override
  Future<void> write(String key, String value) async {
    await beforeWrite?.call(key, value);
    await super.write(key, value);
    await afterWrite?.call(key, value);
  }
}

void main() {
  late Directory directory;
  late FixtureBackend backend;
  late SetupFaultVault vault;
  late AppController controller;
  final today = DateTime(2026, 12, 4, 12);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'cashflow-bank-workflow-',
    );
    vault = SetupFaultVault();
    backend = FixtureBackend();
    await backend.start();
    controller = await AppController.open(
      directory: directory.path,
      demo: false,
      vault: vault,
      now: today,
    );
  });
  tearDown(() async {
    await controller.close();
    controller.dispose();
    await backend.close();
    await directory.delete(recursive: true);
  });

  Future<Set<String>> selectBank() async {
    await controller.configureBankBackend(backend.url, pairingKey);
    await controller.beginBankLink();
    final preview = (await controller.completeBankLink())!;
    return {preview.accounts.single.accountKey};
  }

  test(
    'a stale Lantern window cannot replace newer saved bank settings',
    () async {
      final otherDirectory = await Directory.systemTemp.createTemp(
        'lantern-stale-settings-',
      );
      final stale = await AppController.open(
        directory: otherDirectory.path,
        demo: false,
        vault: vault,
        now: today,
      );
      try {
        await controller.configureBankBackend(backend.url, pairingKey);
        final original = vault.values['cashflow.bank_backend.v1'];
        await expectLater(
          stale.configureBankBackend(backend.url, pairingKey),
          throwsA(
            isA<BankConnectionException>().having(
              (error) => error.code,
              'code',
              'BACKEND_SETTINGS_CHANGED',
            ),
          ),
        );
        expect(vault.values['cashflow.bank_backend.v1'], original);
        expect(stale.backendConfigured, isFalse);
        expect(controller.backendConfigured, isTrue);
        expect(
          backend.requests.where((request) => request['path'] == '/v1/link'),
          isEmpty,
        );
      } finally {
        await stale.close();
        stale.dispose();
        await otherDirectory.delete(recursive: true);
      }
    },
  );

  test(
    'authorization, encrypted import, reconnect, and history survive reopen',
    () async {
      await controller.confirmBankConnection(await selectBank());
      expect(controller.bankLinked, isTrue);
      expect(controller.bankEnvironment, 'sandbox');
      expect(controller.report.expenseMinor, 1250);
      expect(controller.accounts.single.balanceMinor, 100000);
      expect(controller.netWorth.assetsMinor, 100000);
      expect(controller.netWorth.netMinor, 100000);
      expect(controller.accounts.single.ledgerBalanceMinor, -1250);
      expect(controller.entries.single.isImported, isTrue);
      expect(
        backend.requests.lastWhere(
          (r) => r['path'] == '/v1/sync',
        )['selectedAccountIds'],
        ['checking'],
      );
      final bytes = await File(controller.databasePath).readAsBytes();
      expect(
        utf8.decode(bytes, allowMalformed: true),
        isNot(contains('Lunch')),
      );
      expect(
        utf8.decode(bytes.take(16).toList(), allowMalformed: true),
        isNot(startsWith('SQLite format 3')),
      );

      await controller.beginBankReconnect('item-1');
      expect(backend.requests.last['reconnectId'], 'item-1');
      final repaired = (await controller.completeBankLink())!;
      await controller.confirmBankConnection({
        repaired.accounts.single.accountKey,
      });
      expect(controller.entries, hasLength(1));

      await controller.close();
      controller.dispose();
      backend.bankBalance = -5000;
      controller = await AppController.open(
        directory: directory.path,
        demo: false,
        vault: vault,
        now: today.add(const Duration(minutes: 20)),
      );
      await controller.syncBanks();
      expect(controller.netWorth.assetsMinor, 0);
      expect(controller.netWorth.debtsMinor, 5000);
      expect(controller.netWorth.netMinor, -5000);
      expect(
        backend.requests.lastWhere((r) => r['path'] == '/v1/sync')['cursor'],
        'cursor-1',
      );
      expect(controller.entries, hasLength(1));
      expect(controller.bankSyncError, isNull);
      await controller.disconnectBank();
      expect(controller.bankLinked, isFalse);
      expect(controller.entries, hasLength(1));
      expect(backend.connected, isFalse);
    },
  );

  test(
    'failed first sync shows saved connection and retry uses unadvanced cursor',
    () async {
      final selected = await selectBank();
      backend.failSync = true;
      await expectLater(
        controller.confirmBankConnection(selected),
        throwsA(isA<BankConnectionException>()),
      );
      expect(controller.bankLinked, isTrue);
      expect(controller.lastBankSync, isNull);
      expect(controller.entries, isEmpty);
      expect(controller.bankSyncError, contains('unavailable'));
      await controller.close();
      controller.dispose();
      backend.failSync = false;
      controller = await AppController.open(
        directory: directory.path,
        demo: false,
        vault: vault,
        now: today.add(const Duration(minutes: 20)),
      );
      await controller.syncBanks();
      expect(
        backend.requests.lastWhere((r) => r['path'] == '/v1/sync')['cursor'],
        isNull,
      );
      expect(controller.report.expenseMinor, 1250);
    },
  );

  test(
    'bad calendar dates and mismatched connections never import partial data',
    () async {
      final selected = await selectBank();
      backend.invalidDate = true;
      await expectLater(
        controller.confirmBankConnection(selected),
        throwsA(isA<BankConnectionException>()),
      );
      expect(controller.entries, isEmpty);
      expect(controller.lastBankSync, isNull);
    },
  );

  test('completed draft remains recoverable when setup is cancelled', () async {
    await selectBank();
    await controller.cancelBankConnection();
    expect(backend.connected, isTrue);
    expect(controller.hasPendingBankConnection, isTrue);
    final recovered = await controller.completeBankLink();
    expect(recovered?.connectionId, 'item-1');
    expect(
      backend.requests.where(
        (r) => r['method'] == 'DELETE' && r['path'] == '/v1/connections/item-1',
      ),
      isEmpty,
    );
  });

  test('duplicate sync starts are coalesced and new backend cannot replace linked source', () async {
    await controller.confirmBankConnection(await selectBank());
    final prior = backend.syncCalls;
    await Future.wait([
      controller.syncBanks(),
      controller.syncBanks(force: true),
    ]);
    expect(backend.syncCalls, prior);
    await expectLater(
      controller.configureBankBackend('http://127.0.0.1:1', pairingKey),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.backendUrl, backend.url);
  });

  test(
    'sandbox and personal workspaces preserve separate encrypted records',
    () async {
      await controller.addAccount(
        name: 'Real cash',
        institution: '',
        kind: AccountKind.cash,
        openingBalanceMinor: 5000,
      );
      await controller.confirmBankConnection(await selectBank());
      expect(controller.databasePath, endsWith('sandbox.sqlite'));
      expect(controller.accounts.any((a) => a.name == 'Real cash'), isFalse);
      backend.environment = 'production';
      backend.connected = false;
      backend.instanceId = 'production-backend';
      await controller.configureBankBackend(backend.url, pairingKey);
      expect(controller.databasePath, endsWith('personal.sqlite'));
      expect(controller.accounts.single.name, 'Real cash');
      expect(controller.accounts.single.balanceMinor, 5000);
      expect(controller.entries, isEmpty);
      backend.environment = 'sandbox';
      backend.connected = true;
      backend.instanceId = 'fixture-backend-one';
      await controller.configureBankBackend(backend.url, pairingKey);
      expect(controller.entries.single.payee, 'Lunch');
      expect(controller.accounts.any((a) => a.name == 'Real cash'), isFalse);
    },
  );

  test(
    'changed backend identity stops sync before any ledger request',
    () async {
      await controller.confirmBankConnection(await selectBank());
      backend.instanceId = 'replaced-backend';
      await controller.syncBanks(force: true);
      expect(controller.bankSyncError, contains('identity'));
      expect(backend.syncCalls, 1);
      expect(controller.entries, hasLength(1));
    },
  );

  test(
    'mismatched item and malformed pending flag reject the entire update',
    () async {
      final client = BankBackend(backend.url, pairingKey);
      addTearDown(client.close);
      final selected = await selectBank();
      backend.wrongConnection = true;
      await expectLater(
        controller.confirmBankConnection(selected),
        throwsA(isA<BankConnectionException>()),
      );
      expect(controller.entries, isEmpty);
      backend.wrongConnection = false;
      backend.invalidPending = true;
      await expectLater(
        client.sync(controller.bankConnections.single, today),
        throwsA(isA<BankConnectionException>()),
      );
      expect(controller.lastBankSync, isNull);
    },
  );

  test('sample workspace cannot configure or connect any bank', () async {
    await controller.switchDataMode(true);
    await expectLater(
      controller.configureBankBackend(backend.url, pairingKey),
      throwsA(isA<BankConnectionException>()),
    );
    expect(backend.requests, isEmpty);
  });

  test('setup authentication and unreachable-service errors preserve saved configuration and records', () async {
    await controller.confirmBankConnection(await selectBank());
    final saved = Map<String, String>.from(vault.values);
    final balance = controller.netWorth.netMinor;
    final database = controller.databasePath;
    final wrongKey = List.filled(43, 'b').join();
    await expectLater(
      controller.configureBankBackend(backend.url, wrongKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'UNAUTHORIZED',
        ),
      ),
    );
    expect(controller.bankSyncError, isNot(contains(wrongKey)));
    final unavailable = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final port = unavailable.port;
    await unavailable.close();
    await expectLater(
      controller.configureBankBackend('http://127.0.0.1:$port', pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_UNREACHABLE',
        ),
      ),
    );
    expect(vault.values, saved);
    expect(controller.backendUrl, backend.url);
    expect(controller.databasePath, database);
    expect(controller.netWorth.netMinor, balance);
    expect(controller.entries.single.payee, 'Lunch');
  });

  test('connection-list preflight failures do not replace a working service or start authorization', () async {
    await controller.confirmBankConnection(await selectBank());
    final saved = Map<String, String>.from(vault.values);
    final database = controller.databasePath;
    final replacement = FixtureBackend()
      ..environment = 'production'
      ..instanceId = 'replacement-service'
      ..failConnectionList = true;
    await replacement.start();
    addTearDown(replacement.close);
    await expectLater(
      controller.configureBankBackend(replacement.url, pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'PROVIDER_UNAVAILABLE',
        ),
      ),
    );
    replacement.failConnectionList = false;
    replacement.malformedConnectionList = true;
    await expectLater(
      controller.configureBankBackend(replacement.url, pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_INVALID_RESPONSE',
        ),
      ),
    );
    expect(vault.values, saved);
    expect(controller.backendUrl, backend.url);
    expect(controller.databasePath, database);
    expect(controller.entries.single.payee, 'Lunch');
    expect(replacement.requests.every((r) => r['method'] == 'GET'), isTrue);
    expect(replacement.requests.any((r) => r['path'] == '/v1/link'), isFalse);
  });

  test('pending authorization cannot move to a new identity or environment at the same address', () async {
    await controller.configureBankBackend(backend.url, pairingKey);
    await controller.beginBankLink();
    final saved = Map<String, String>.from(vault.values);
    backend.instanceId = 'replacement-service';
    await expectLater(
      controller.configureBankBackend(backend.url, pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_AUTHORIZATION_PENDING',
        ),
      ),
    );
    backend.instanceId = 'fixture-backend-one';
    backend.environment = 'production';
    await expectLater(
      controller.configureBankBackend(backend.url, pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_AUTHORIZATION_PENDING',
        ),
      ),
    );
    expect(vault.values, saved);
    expect(controller.hasPendingBankConnection, isTrue);
    expect(controller.bankEnvironment, 'sandbox');
    backend.environment = 'sandbox';
    expect((await controller.completeBankLink())?.connectionId, 'item-1');
  });

  for (final failAfterPersistence in [false, true]) {
    test(
      'settings-write failure afterPersistence=$failAfterPersistence restores both prior vault values',
      () async {
        await controller.configureBankBackend(backend.url, pairingKey);
        await controller.addAccount(
          name: 'Local cash',
          institution: '',
          kind: AccountKind.cash,
          openingBalanceMinor: 12345,
        );
        final saved = Map<String, String>.from(vault.values);
        expect(
          saved['cashflow.bank_workspace.v1.sandbox'],
          'fixture-backend-one',
        );
        final replacement = FixtureBackend()
          ..instanceId = 'replacement-service';
        await replacement.start();
        addTearDown(replacement.close);
        var failed = false;
        Future<void> failOnce(String key, String value) async {
          if (key == 'cashflow.bank_backend.v1' && !failed) {
            failed = true;
            throw const SecureStorageException();
          }
        }

        if (failAfterPersistence) {
          vault.afterWrite = failOnce;
        } else {
          vault.beforeWrite = failOnce;
        }
        await expectLater(
          controller.configureBankBackend(replacement.url, pairingKey),
          throwsA(isA<SecureStorageException>()),
        );
        expect(failed, isTrue);
        expect(vault.values, saved);
        expect(controller.backendUrl, backend.url);
        expect(controller.backendConfigured, isTrue);
        expect(controller.netWorth.netMinor, 12345);
        vault.beforeWrite = null;
        vault.afterWrite = null;
        await controller.beginBankLink();
        expect(backend.requests.last['path'], '/v1/link');
      },
    );
  }

  test('unverifiable settings rollback pauses bank sync and preserves financial records', () async {
    await controller.configureBankBackend(backend.url, pairingKey);
    await controller.addAccount(
      name: 'Local cash',
      institution: '',
      kind: AccountKind.cash,
      openingBalanceMinor: 12345,
    );
    final replacement = FixtureBackend()..instanceId = 'replacement-service';
    await replacement.start();
    addTearDown(replacement.close);
    vault.beforeWrite = (key, value) async {
      if (key == 'cashflow.bank_backend.v1' ||
          (key == 'cashflow.bank_workspace.v1.sandbox' &&
              value == 'fixture-backend-one')) {
        throw const SecureStorageException();
      }
    };
    await expectLater(
      controller.configureBankBackend(replacement.url, pairingKey),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_SETTINGS_RECOVERY_REQUIRED',
        ),
      ),
    );
    expect(controller.backendConfigured, isFalse);
    expect(controller.bankSyncError, contains('Bank sync is paused'));
    expect(controller.bankSyncError, isNot(contains(pairingKey)));
    expect(controller.accounts.single.balanceMinor, 12345);
    expect(controller.netWorth.netMinor, 12345);
    expect(controller.entries, isEmpty);
  });

  test('HTTP and protocol setup failures remain specific even when responses are not JSON', () async {
    final client = BankBackend(backend.url, pairingKey);
    addTearDown(client.close);
    for (final entry in {
      401: 'UNAUTHORIZED',
      403: 'FORBIDDEN',
      404: 'BACKEND_ADDRESS_INVALID',
      302: 'BACKEND_REDIRECTED',
      429: 'RATE_LIMIT',
      503: 'BACKEND_UNAVAILABLE',
      200: 'BACKEND_INVALID_RESPONSE',
    }.entries) {
      backend.rawStatus = entry.key;
      await expectLater(
        client.check(),
        throwsA(
          isA<BankConnectionException>().having(
            (e) => e.code,
            'code',
            entry.value,
          ),
        ),
      );
    }
    backend.rawStatus = null;
    backend.protocolVersion = 2;
    await expectLater(
      client.check(),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BACKEND_INCOMPATIBLE',
        ),
      ),
    );
  });

  test('repeated rejected responses cancel unfinished bodies and release connection slots', () async {
    final client = BankBackend(backend.url, pairingKey);
    addTearDown(client.close);
    backend.rawStatus = 401;
    backend.holdStatusBody = true;
    for (var attempt = 0; attempt < 4; attempt++) {
      await expectLater(
        client.check().timeout(const Duration(seconds: 3)),
        throwsA(
          isA<BankConnectionException>().having(
            (e) => e.code,
            'code',
            'UNAUTHORIZED',
          ),
        ),
      );
    }
    backend.rawStatus = null;
    backend.holdStatusBody = false;
    expect(await client.check().timeout(const Duration(seconds: 3)), 'sandbox');
  });

  test('backend endpoint validation blocks remote plaintext and embedded credentials', () {
    for (final value in [
      'http://bank.example',
      'https://user:pass@bank.example',
      'https://bank.example?token=secret',
      'file:///private',
      'https://bank.example:70000',
    ]) {
      expect(
        () => BankBackend.validateEndpoint(value),
        throwsA(isA<BankConnectionException>()),
      );
    }
    expect(
      BankBackend.validateEndpoint('https://bank.example/api/').toString(),
      'https://bank.example/api',
    );
  });
  test(
    'bank authorization rejects unsafe ports and encoded control characters',
    () async {
      final client = BankBackend(backend.url, pairingKey);
      addTearDown(client.close);
      for (final url in [
        'https://secure.plaid.com:8443/link',
        'https://secure.plaid.com/link%0Aother',
        'https://user:secret@secure.plaid.com/link',
        'https://secure.plaid.com.evil.invalid/link',
      ]) {
        backend.linkUrl = url;
        await expectLater(
          client.beginLink(),
          throwsA(isA<BankConnectionException>()),
        );
      }
      backend.linkUrl = 'https://secure.plaid.com:443/link';
      expect((await client.beginLink()).url.host, 'secure.plaid.com');
    },
  );
}
