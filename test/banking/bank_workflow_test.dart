import 'dart:convert';
import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/banking/bank_backend.dart';
import 'package:cashflow/domain/models.dart';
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
  String environment = 'sandbox';
  String instanceId = 'fixture-backend-one';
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
              'version': 1,
              'provider': 'plaid',
              'environment': environment,
              'instanceId': instanceId,
            };
          case '/v1/connections':
            response = {
              'connections': connected
                  ? [
                      {'id': 'item-1', 'institution': 'Fixture Bank'},
                    ]
                  : [],
            };
          case '/v1/link':
            response = {
              'sessionId': 'session-1',
              'url': 'https://cdn.plaid.com/link/fixture',
            };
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

void main() {
  late Directory directory;
  late FixtureBackend backend;
  late TestVault vault;
  late AppController controller;
  final today = DateTime(2026, 12, 4, 12);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'cashflow-bank-workflow-',
    );
    vault = TestVault();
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

  test('backend endpoint validation blocks remote plaintext and embedded credentials', () {
    for (final value in [
      'http://bank.example',
      'https://user:pass@bank.example',
      'https://bank.example?token=secret',
      'file:///private',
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
}
