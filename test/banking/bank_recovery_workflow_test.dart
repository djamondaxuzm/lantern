import 'dart:convert';
import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/banking/bank_backend.dart';
import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/bank_import_duplicate_review.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_vault.dart';

const _pairing = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// Loopback HTTP + real encrypted database, with synthetic provider facts only.
class _RecoveryBackend {
  _RecoveryBackend(this.today);
  late HttpServer server;
  final ids = <String>{};
  final failedSyncIds = <String>{};
  final failedDisconnectIds = <String>{};
  final disconnectRequests = <String>[];
  final droppedDisconnectReplies = <String>{};
  final removedSessions = <String>{};
  final removalReceipts = <String, List<String>>{};
  List<String> connectionWarnings = [];
  int linkStarts = 0;
  bool hideLoan = false, wrongDisconnectAck = false;
  final syncRequests = <Map<String, dynamic>>[];
  final previewDuplicates = <String, List<String>>{};
  String nextId = 'item-old';
  String? invalidId;
  bool loanOnly = false, invalidBalanceCursor = false;
  int loanBalance = -1000000;
  String get url => 'http://127.0.0.1:${server.port}';
  final DateTime today;

  List<Map<String, Object?>> accounts({bool transactions = false}) => [
    if (!loanOnly)
      {
        'id': 'savings',
        'name': 'Member savings',
        'institution': 'Synthetic Credit Union',
        'currency': 'USD',
        'kind': 'savings',
        'balanceMinor': 2500,
        'supportsTransactions': true,
        'transactionsComplete': false,
        'transactions': transactions
            ? [
                {
                  'id': 'purchase-1',
                  'occurredOn': today.toIso8601String().substring(0, 10),
                  'amountMinor': -1250,
                  'description': 'Synthetic grocery',
                  'isPending': false,
                  'kindHint': 'expense',
                  'categoryHint': 'Groceries',
                },
              ]
            : [],
        'removedTransactionIds': [],
      },
    if (!hideLoan)
      {
        'id': 'loan',
        'name': 'Member loan',
        'institution': 'Synthetic Credit Union',
        'currency': 'USD',
        'kind': 'liability',
        'balanceMinor': loanBalance,
        'supportsTransactions': false,
        'transactionsComplete': false,
        'transactions': [],
        'removedTransactionIds': [],
      },
  ];

  Map<String, Object?> preview(String id) => {
    'status': 'ready',
    'connectionId': id,
    'accounts': accounts(),
    'warnings': [],
    'duplicateConnectionIds': previewDuplicates[id] ?? [],
  };

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final input = await utf8.decoder.bind(request).join();
      final body = input.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(input) as Map<String, dynamic>;
      final path = request.uri.path;
      request.response.headers.contentType = ContentType.json;
      Object response;
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $_pairing') {
        request.response.statusCode = 401;
        response = {
          'error': {
            'code': 'UNAUTHORIZED',
            'message': 'Synthetic credential rejected',
          },
        };
      } else if (path == '/v1/status') {
        response = {
          'version': 1,
          'provider': 'plaid',
          'environment': 'sandbox',
          'instanceId': 'synthetic-recovery-connector',
        };
      } else if (path == '/v1/connections') {
        response = {
          'warnings': connectionWarnings,
          'connections': [
            for (final id in ids)
              {'id': id, 'institution': 'Synthetic Credit Union'},
          ],
        };
      } else if (path == '/v1/connections/review') {
        response = {
          'connections': [
            for (final id in ids)
              {
                'id': id, 'institution': 'Synthetic Credit Union',
                'accounts': id == invalidId ? [] : accounts(),
                // Old stored tokens had no durable account identity metadata.
                'duplicateConnectionIds': previewDuplicates[id] ?? [],
                if (id == invalidId)
                  'error': 'Synthetic authorization needs repair',
              },
          ],
        };
      } else if (path == '/v1/link') {
        linkStarts++;
        if (body['reconnectId'] is String)
          nextId = body['reconnectId'] as String;
        response = {
          'sessionId': 'session-$nextId',
          'url': 'https://cdn.plaid.com/link/synthetic',
        };
      } else if (path.startsWith('/v1/link/session-')) {
        final id = path.substring('/v1/link/session-'.length);
        if (request.method == 'DELETE') {
          response = {'cancelled': true};
        } else if (removedSessions.contains('session-' + id)) {
          request.response.statusCode = 410;
          response = {
            'error': {
              'code': 'BANK_CONNECTION_REMOVED',
              'message': 'This bank was already disconnected.',
            },
          };
        } else {
          ids.add(id);
          response = preview(id);
        }
      } else if (request.method == 'DELETE' &&
          path.startsWith('/v1/connections/')) {
        final id = path.split('/')[3];
        disconnectRequests.add(id);
        if (failedDisconnectIds.contains(id)) {
          request.response.statusCode = 502;
          response = {
            'error': {
              'code': 'PROVIDER_UNAVAILABLE',
              'message': 'Synthetic provider could not confirm removal.',
            },
          };
        } else {
          ids.remove(id);
          removalReceipts.putIfAbsent(id, () => ['session-' + id]);
          removedSessions.addAll(removalReceipts[id]!);
          if (droppedDisconnectReplies.remove(id)) {
            final socket = await request.response.detachSocket(
              writeHeaders: false,
            );
            socket.destroy();
            return;
          }
          response = {
            'disconnected': true,
            'connectionId': wrongDisconnectAck ? 'wrong-bank' : id,
            'removedSessionIds': removalReceipts[id],
          };
        }
      } else if (path.startsWith('/v1/connections/') &&
          path.endsWith('/accounts')) {
        final id = path.split('/')[3];
        response = preview(id);
      } else if (path == '/v1/sync') {
        syncRequests.add(Map.of(body));
        final id = body['connectionId'] as String;
        if (id == invalidId || failedSyncIds.contains(id)) {
          request.response.statusCode = 409;
          response = {
            'error': {
              'code': 'ITEM_LOGIN_REQUIRED',
              'message': 'Synthetic authorization needs repair',
            },
          };
        } else {
          response = {
            'connectionId': id,
            'accounts': accounts(transactions: !loanOnly),
            'transactionsSynced': !loanOnly,
            'nextCursor': loanOnly
                ? (invalidBalanceCursor
                      ? 'unexpected-new-cursor'
                      : body['cursor'])
                : 'cursor-$id',
            'warnings': [],
          };
        }
      } else {
        request.response.statusCode = 404;
        response = {
          'error': {'code': 'NOT_FOUND', 'message': 'Unknown synthetic route'},
        };
      }
      request.response.write(jsonEncode(response));
      await request.response.close();
    });
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  late Directory directory;
  late _RecoveryBackend backend;
  late TestVault vault;
  late AppController controller;
  // Reopen advances the synthetic clock while keeping all observations in the
  // real past; the repository correctly rejects future bank observations.
  final now = DateTime.now().subtract(const Duration(hours: 1));

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-recovery-workflow-',
    );
    backend = _RecoveryBackend(calendarDate(now));
    await backend.start();
    vault = TestVault();
    controller = await AppController.open(
      directory: directory.path,
      demo: false,
      vault: vault,
      now: now,
    );
    await controller.configureBankBackend(backend.url, _pairing);
  });
  tearDown(() async {
    await controller.close();
    controller.dispose();
    await backend.close();
    await directory.delete(recursive: true);
  });

  Future<void> link(String id) async {
    backend.nextId = id;
    await controller.beginBankLink();
    final preview = (await controller.completeBankLink())!;
    final keys = preview.accounts.map((a) => a.accountKey).toSet();
    // Fixtures deliberately represent separate accounts with the same generic
    // names. Exercise the explicit user acknowledgment, never a global bypass.
    final review = await controller.reviewBankImport(keys);
    await controller.confirmBankConnection(keys, duplicateReview: review);
  }

  Future<void> reopen({int minutes = 20}) async {
    await controller.close();
    controller.dispose();
    controller = await AppController.open(
      directory: directory.path,
      demo: false,
      vault: vault,
      now: now.add(Duration(minutes: minutes)),
    );
  }

  test('old duplicate recovery preserves encrypted history, keys and cursor across reopen', () async {
    await link('item-old');
    await link('item-new');
    expect(controller.netWorth.netMinor, -1995000);
    expect(controller.report.expenseMinor, 2500);
    final originalIds = controller.entries.map((e) => e.id).toSet();
    final secretsBefore = Map<String, String>.of(vault.values);
    final path = controller.databasePath;
    backend.invalidId = 'item-old';

    final review = await controller.reviewBankConnections();
    final old = review.singleWhere((r) => r.id == 'item-old');
    expect(old.accounts, isEmpty);
    expect(old.savedAccounts, hasLength(2));
    expect(old.duplicateConnectionIds, contains('item-new'));
    expect(old.error, isNotNull);
    await controller.excludeDuplicateBank('item-old', 'item-new');
    expect(controller.accounts, hasLength(2));
    expect(controller.netWorth.assetsMinor, 2500);
    expect(controller.netWorth.debtsMinor, 1000000);
    expect(controller.netWorth.netMinor, -997500);
    expect(controller.report.expenseMinor, 1250);
    expect(controller.hasPendingBankConnection, false);

    await reopen();
    expect(controller.databasePath, path);
    expect(vault.values, secretsBefore);
    expect(controller.hasPendingBankConnection, false);
    expect(controller.bankConnections.single.connectionId, 'item-new');
    expect(controller.entries, hasLength(1));
    backend.syncRequests.clear();
    await controller.syncBanks();
    expect(controller.bankSyncError, isNull);
    expect(backend.syncRequests.map((r) => r['connectionId']), ['item-new']);
    expect(backend.syncRequests.single['cursor'], 'cursor-item-new');
    final includedIds = controller.entries.map((e) => e.id).toSet();
    expect(originalIds.containsAll(includedIds), true);

    // Read the same temporary encrypted fixture to verify excluded state,
    // without using or exposing any real workspace key.
    await controller.close();
    final key = base64Decode(vault.values['cashflow.database.v1.sandbox']!);
    final repo = await FinanceRepository.open(path, encryptionKey: key);
    key.fillRange(0, key.length, 0);
    try {
      final state = await repo.getBankSyncState('item-old');
      expect(state.excluded, true);
      expect(state.enabled, false);
      expect(state.cursor, 'cursor-item-old');
      expect(
        (await repo.getStoredBankConnections())
            .singleWhere((r) => r.id == 'item-old')
            .accounts
            .fold<int>(0, (n, a) => n + a.transactionCount),
        1,
      );
    } finally {
      await repo.close();
    }
    controller.dispose();
    controller = await AppController.open(
      directory: directory.path,
      demo: false,
      vault: vault,
      now: now.add(const Duration(minutes: 21)),
    );
    await controller.restoreExcludedBank('item-old');
    expect(controller.entries.map((e) => e.id).toSet(), originalIds);
    expect(controller.netWorth.netMinor, -1995000);
    expect(controller.report.expenseMinor, 2500);
    expect(vault.values, secretsBefore);
    final bytes = await File(path).readAsBytes();
    expect(
      utf8.decode(bytes.take(16).toList(), allowMalformed: true),
      isNot(startsWith('SQLite format 3')),
    );
  });

  test(
    'duplicate preview is rejected before imported balances or history change',
    () async {
      await link('item-old');
      final entries = controller.entries.map((e) => e.id).toSet();
      final calls = backend.syncRequests.length;
      backend.nextId = 'item-duplicate';
      backend.previewDuplicates['item-duplicate'] = ['item-old'];
      await controller.beginBankLink();
      final preview = (await controller.completeBankLink())!;
      await expectLater(
        controller.confirmBankConnection(
          preview.accounts.map((a) => a.accountKey).toSet(),
        ),
        throwsA(
          isA<BankConnectionException>().having(
            (e) => e.code,
            'code',
            'DUPLICATE_REVIEW_REQUIRED',
          ),
        ),
      );
      expect(backend.syncRequests.length, calls);
      expect(controller.entries.map((e) => e.id).toSet(), entries);
      expect(controller.accounts, hasLength(2));
      expect(controller.netWorth.netMinor, -997500);
      expect(controller.bankConnections.single.connectionId, 'item-old');
    },
  );

  test(
    'loan-only HTTP updates accept a null cursor and survive app updates',
    () async {
      backend.loanOnly = true;
      await link('loan-item');
      expect(controller.accounts.single.kind, AccountKind.liability);
      expect(controller.accounts.single.balanceMinor, -1000000);
      expect(controller.netWorth.debtsMinor, 1000000);
      expect(controller.netWorth.netMinor, -1000000);
      expect(controller.entries, isEmpty);
      expect(controller.bankConnections.single.cursor, isNull);
      final secrets = Map<String, String>.of(vault.values);
      await reopen();
      backend.loanBalance = -990000;
      await controller.syncBanks();
      expect(controller.bankSyncError, isNull);
      expect(controller.netWorth.debtsMinor, 990000);
      expect(controller.bankConnections.single.cursor, isNull);
      expect(backend.syncRequests.last['cursor'], isNull);
      expect(vault.values, secrets);
      expect(controller.entries, isEmpty);
    },
  );

  test('balance-only HTTP response cannot advance cursor or overwrite balance on failure', () async {
    backend.loanOnly = true;
    await link('loan-item');
    await reopen();
    backend.loanBalance = -1;
    backend.invalidBalanceCursor = true;
    await controller.syncBanks();
    expect(controller.bankSyncError, isNotNull);
    expect(controller.netWorth.debtsMinor, 1000000);
    expect(controller.bankConnections.single.cursor, isNull);
    expect(controller.entries, isEmpty);
  });
  test('replacement recovers an invalid older link without first importing duplicates', () async {
    await link('item-old');
    final oldAccounts = controller.accounts.map((a) => a.id).toSet();
    final keys = Map.fromEntries(
      vault.values.entries.where((e) => e.key.startsWith('cashflow.database.')),
    );
    backend.invalidId = 'item-old';
    backend.nextId = 'item-new';
    backend.previewDuplicates['item-new'] = ['item-old'];
    await controller.beginBankLink();
    await controller.completeBankLink();
    final reviews = await controller.reviewBankConnections();
    expect(
      reviews.singleWhere((r) => r.id == 'item-old').duplicateConnectionIds,
      contains('item-new'),
    );
    final preview = await controller.previewBankReplacement(
      'item-old',
      'item-new',
    );
    expect(controller.accounts.map((a) => a.id).toSet(), oldAccounts);
    expect(controller.report.expenseMinor, 1250);
    await controller.replaceBankConnection(
      'item-old',
      preview,
      preview.accounts.map((a) => a.accountKey).toSet(),
    );
    expect(controller.bankSyncError, isNull);
    expect(controller.bankConnections.single.connectionId, 'item-new');
    expect(controller.bankConnections.single.cursor, 'cursor-item-new');
    expect(
      controller.accounts.map((a) => a.id).toSet().intersection(oldAccounts),
      isEmpty,
    );
    expect(controller.netWorth.netMinor, -997500);
    expect(controller.entries, hasLength(1));
    expect(controller.report.expenseMinor, 1250);
    expect(controller.hasPendingBankConnection, false);
    final newIds = controller.entries.map((e) => e.id).toSet();
    await reopen();
    expect(controller.entries.map((e) => e.id).toSet(), newIds);
    expect(controller.hasPendingBankConnection, false);
    expect(
      Map.fromEntries(
        vault.values.entries.where(
          (e) => e.key.startsWith('cashflow.database.'),
        ),
      ),
      keys,
    );
    final old = (await controller.reviewBankConnections()).singleWhere(
      (r) => r.id == 'item-old',
    );
    expect(old.excluded, true);
    expect(old.enabled, false);
    expect(old.savedAccounts.fold<int>(0, (n, a) => n + a.transactionCount), 1);
  });

  test('failed replacement leaves old balance history cursor and pending authorization intact', () async {
    await link('item-old');
    final oldAccounts = controller.accounts.map((a) => a.id).toSet();
    final oldEntries = controller.entries.map((e) => e.id).toSet();
    backend.invalidId = 'item-old';
    backend.nextId = 'item-new';
    backend.previewDuplicates['item-new'] = ['item-old'];
    await controller.beginBankLink();
    await controller.completeBankLink();
    await controller.reviewBankConnections();
    final preview = await controller.previewBankReplacement(
      'item-old',
      'item-new',
    );
    final secrets = Map<String, String>.of(vault.values);
    backend.failedSyncIds.add('item-new');
    await expectLater(
      controller.replaceBankConnection(
        'item-old',
        preview,
        preview.accounts.map((a) => a.accountKey).toSet(),
      ),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.accounts.map((a) => a.id).toSet(), oldAccounts);
    expect(controller.entries.map((e) => e.id).toSet(), oldEntries);
    expect(controller.netWorth.netMinor, -997500);
    expect(controller.bankConnections.single.connectionId, 'item-old');
    expect(controller.bankConnections.single.cursor, 'cursor-item-old');
    expect(controller.hasPendingBankConnection, true);
    expect(vault.values, secrets);
    // A successful retry can use the already-authorized account selection.
    backend.failedSyncIds.clear();
    await controller.replaceBankConnection(
      'item-old',
      preview,
      preview.accounts.map((a) => a.accountKey).toSet(),
    );
    expect(controller.bankSyncError, isNull);
    expect(controller.bankConnections.single.connectionId, 'item-new');
    expect(controller.hasPendingBankConnection, false);
    expect(controller.report.expenseMinor, 1250);
  });
  test('disconnect one bank preserves every saved record and other bank sync across reopen', () async {
    await link('bank-a');
    await link('bank-b');
    final entries = controller.entries.map((e) => e.id).toSet();
    final accounts = controller.accounts.map((a) => a.id).toSet();
    final keys = Map.of(vault.values);
    await controller.disconnectBankConnection('bank-a');
    expect(backend.disconnectRequests, ['bank-a']);
    expect(backend.ids, {'bank-b'});
    expect(controller.authorizedBankConnections.keys, ['bank-b']);
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(controller.accounts.map((a) => a.id).toSet(), accounts);
    expect(controller.entries.map((e) => e.id).toSet(), entries);
    expect(controller.netWorth.netMinor, -1995000);
    expect(vault.values, keys);
    await reopen();
    final review = await controller.reviewBankConnections();
    final removed = review.singleWhere((r) => r.id == 'bank-a');
    expect(removed.enabled, false);
    expect(removed.authorizationPresent, false);
    expect(removed.institution, 'Synthetic Credit Union');
    expect(removed.savedAccounts, hasLength(2));
    backend.syncRequests.clear();
    await controller.syncBanks(force: true);
    expect(backend.syncRequests.map((r) => r['connectionId']), ['bank-b']);
    expect(controller.entries.map((e) => e.id).toSet(), entries);
  });

  test('failed removal pauses only selected bank and keeps access available for retry', () async {
    await link('bank-a');
    await link('bank-b');
    backend.failedDisconnectIds.add('bank-a');
    await expectLater(
      controller.disconnectBankConnection('bank-a'),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(controller.authorizedBankConnections.keys.toSet(), {
      'bank-a',
      'bank-b',
    });
    expect(
      controller.bankSyncError,
      contains('Updates for this bank are paused'),
    );
    expect(controller.accounts, hasLength(4));
    expect(controller.netWorth.netMinor, -1995000);
    backend.failedDisconnectIds.clear();
    await controller.disconnectBankConnection('bank-a');
    expect(backend.disconnectRequests, ['bank-a', 'bank-a']);
    expect(backend.ids, {'bank-b'});
    expect(controller.bankSyncError, isNull);
  });

  test(
    'individual disconnect never cancels another unfinished bank authorization',
    () async {
      await link('bank-a');
      await link('bank-b');
      backend.nextId = 'bank-c';
      await controller.beginBankLink();
      final settings = Map.of(vault.values);
      await controller.disconnectBankConnection('bank-a');
      expect(controller.hasPendingBankConnection, true);
      expect(vault.values, settings);
      final preview = (await controller.completeBankLink())!;
      expect(preview.connectionId, 'bank-c');
      final keys = preview.accounts.map((a) => a.accountKey).toSet();
      final review = await controller.reviewBankImport(keys);
      await controller.confirmBankConnection(keys, duplicateReview: review);
      expect(controller.bankConnections.map((b) => b.connectionId).toSet(), {
        'bank-b',
        'bank-c',
      });
    },
  );

  test('lost disconnect reply retries matching pending cleanup without changing another bank', () async {
    await link('bank-a');
    await link('bank-b');
    await controller.beginBankReconnect('bank-a');
    backend.droppedDisconnectReplies.add('bank-a');
    await expectLater(
      controller.disconnectBankConnection('bank-a'),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.hasPendingBankConnection, true);
    expect(backend.ids, {'bank-b'});
    expect(controller.accounts, hasLength(4));
    await controller.disconnectBankConnection('bank-a');
    expect(controller.hasPendingBankConnection, false);
    expect(controller.authorizedBankConnections.keys, ['bank-b']);
    expect(controller.netWorth.netMinor, -1995000);
    expect(backend.disconnectRequests, ['bank-a', 'bank-a']);
  });

  test('restart after lost disconnect reply clears precisely its removed pending setup', () async {
    await link('bank-a');
    await link('bank-b');
    await controller.beginBankReconnect('bank-a');
    backend.droppedDisconnectReplies.add('bank-a');
    await expectLater(
      controller.disconnectBankConnection('bank-a'),
      throwsA(isA<BankConnectionException>()),
    );
    await reopen();
    expect(controller.hasPendingBankConnection, true);
    // App startup intentionally restores local state first; main.dart then
    // starts sync/discovery without making opening the database wait on a bank.
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(backend.ids, {'bank-b'});
    await controller.syncBanks(force: true);
    expect(controller.authorizedBankConnections.keys, ['bank-b']);
    await expectLater(
      controller.completeBankLink(),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'BANK_CONNECTION_REMOVED',
        ),
      ),
    );
    expect(controller.hasPendingBankConnection, false);
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(controller.authorizedBankConnections.keys, ['bank-b']);
    expect(controller.accounts, hasLength(4));
    expect(controller.entries, hasLength(2));
    expect(
      vault.values.values.any((value) => value.contains('session-bank-a')),
      false,
    );
  });

  test('relink after disconnect requires review and failed replacement keeps offline history intact', () async {
    await link('item-old');
    final oldAccounts = controller.accounts.map((a) => a.id).toSet();
    final oldEntries = controller.entries.map((e) => e.id).toSet();
    await controller.disconnectBankConnection('item-old');
    backend.nextId = 'item-new';
    await controller.beginBankLink();
    final candidate = (await controller.completeBankLink())!;
    expect(
      candidate.duplicateConnectionIds,
      isEmpty,
    ); // Old remote identity was removed.
    final keys = candidate.accounts.map((a) => a.accountKey).toSet();
    await expectLater(
      controller.confirmBankConnection(keys),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'DUPLICATE_REVIEW_REQUIRED',
        ),
      ),
    );
    expect(controller.netWorth.netMinor, -997500);
    final review = await controller.reviewBankImport(keys);
    expect(review!.matches.single.id, 'item-old');
    expect(review.matches.single.enabled, false);
    expect(controller.accounts.map((a) => a.id).toSet(), oldAccounts);
    await controller.reviewBankConnections();
    final replacement = await controller.previewBankReplacement(
      'item-old',
      'item-new',
    );
    backend.failedSyncIds.add('item-new');
    await expectLater(
      controller.replaceBankConnection('item-old', replacement, keys),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.accounts.map((a) => a.id).toSet(), oldAccounts);
    expect(controller.entries.map((e) => e.id).toSet(), oldEntries);
    expect(controller.netWorth.netMinor, -997500);
    expect(controller.bankConnections, isEmpty);
    expect(controller.hasPendingBankConnection, true);
    final failed = (await controller.reviewBankConnections()).singleWhere(
      (r) => r.id == 'item-old',
    );
    expect(failed.enabled, false);
    expect(failed.excluded, false);
    backend.failedSyncIds.clear();
    await controller.replaceBankConnection('item-old', replacement, keys);
    expect(controller.netWorth.netMinor, -997500);
    expect(controller.entries, hasLength(1));
    expect(controller.bankConnections.single.connectionId, 'item-new');
    expect(controller.hasPendingBankConnection, false);
    await reopen();
    final old = (await controller.reviewBankConnections()).singleWhere(
      (r) => r.id == 'item-old',
    );
    expect(old.authorizationPresent, false);
    expect(old.excluded, true);
    expect(old.savedAccounts.fold<int>(0, (n, a) => n + a.transactionCount), 1);
    expect(controller.netWorth.netMinor, -997500);
  });

  test('separate-account acknowledgment binds exact preview, selection and current saved matches', () async {
    await link('bank-a');
    backend.nextId = 'bank-b';
    await controller.beginBankLink();
    final preview = (await controller.completeBankLink())!;
    final keys = preview.accounts.map((a) => a.accountKey).toSet();
    final review = (await controller.reviewBankImport(keys))!;
    expect(review.matches.single.id, 'bank-a');
    final forged = BankImportDuplicateReview(
      connectionId: review.connectionId,
      matches: review.matches,
    );
    await expectLater(
      controller.confirmBankConnection(keys, duplicateReview: forged),
      throwsA(isA<BankConnectionException>()),
    );
    await expectLater(
      controller.confirmBankConnection({keys.first}, duplicateReview: review),
      throwsA(isA<BankConnectionException>()),
    );
    // State changed during the confirmation: an old approval cannot override it.
    await controller.disconnectBankConnection('bank-a');
    await expectLater(
      controller.confirmBankConnection(keys, duplicateReview: review),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.netWorth.netMinor, -997500);
    final refreshed = (await controller.reviewBankImport(keys))!;
    await controller.confirmBankConnection(keys, duplicateReview: refreshed);
    expect(
      controller.netWorth.netMinor,
      -1995000,
    ); // Explicitly separate accounts.
    final rows = await controller.reviewBankConnections();
    expect(rows.every((row) => !row.excluded), true);
    expect(
      rows.singleWhere((row) => row.id == 'bank-a').authorizationPresent,
      false,
    );
    expect(controller.hasPendingBankConnection, false);
  });

  test('disconnect all refuses unresolved authorization before revoking any known bank', () async {
    await link('bank-a');
    await link('bank-b');
    backend.nextId = 'bank-c';
    await controller.beginBankLink();
    backend.connectionWarnings = [
      'An unfinished bank authorization could not be recovered yet.',
    ];
    final protectedSettings = Map.of(vault.values);
    final accountIds = controller.accounts.map((a) => a.id).toSet();
    final entryIds = controller.entries.map((e) => e.id).toSet();
    await expectLater(
      controller.disconnectBank(),
      throwsA(
        isA<BankConnectionException>().having(
          (e) => e.code,
          'code',
          'UNRESOLVED_BANK_AUTHORIZATION',
        ),
      ),
    );
    expect(backend.disconnectRequests, isEmpty);
    expect(backend.ids, {'bank-a', 'bank-b'});
    expect(controller.bankConnections.map((b) => b.connectionId).toSet(), {
      'bank-a',
      'bank-b',
    });
    expect(controller.hasPendingBankConnection, true);
    expect(vault.values, protectedSettings);
    expect(controller.accounts.map((a) => a.id).toSet(), accountIds);
    expect(controller.entries.map((e) => e.id).toSet(), entryIds);
    // Targeted removal remains available without dropping unrelated setup.
    await controller.disconnectBankConnection('bank-a');
    expect(backend.ids, {'bank-b'});
    expect(controller.hasPendingBankConnection, true);
    expect(vault.values, protectedSettings);
    // Once recovery is resolved the established successful all-disconnect path works.
    backend.connectionWarnings = [];
    final preview = (await controller.completeBankLink())!;
    final keys = preview.accounts.map((a) => a.accountKey).toSet();
    final review = await controller.reviewBankImport(keys);
    await controller.confirmBankConnection(keys, duplicateReview: review);
    await controller.disconnectBank();
    expect(backend.ids, isEmpty);
    expect(controller.bankConnections, isEmpty);
    expect(controller.hasPendingBankConnection, false);
    expect(controller.accounts, hasLength(6));
    expect(controller.entries, hasLength(3));
  });

  test('individual disconnect clears only its own pending repair', () async {
    await link('bank-a');
    await link('bank-b');
    await controller.beginBankReconnect('bank-a');
    expect(controller.hasPendingBankConnection, true);
    await controller.disconnectBankConnection('bank-a');
    expect(controller.hasPendingBankConnection, false);
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(vault.values.values.any((v) => v.contains('session-bank-a')), false);
  });

  test('stale remote connection removal is idempotent and does not delete saved accounts', () async {
    await link('bank-a');
    backend.ids.remove('bank-a');
    final row = (await controller.reviewBankConnections()).single;
    expect(row.authorizationPresent, false);
    expect(row.enabled, true);
    await controller.disconnectBankConnection('bank-a');
    await controller.disconnectBankConnection('bank-a');
    expect(controller.bankConnections, isEmpty);
    expect(controller.accounts, hasLength(2));
    expect(controller.entries, hasLength(1));
  });

  test('mismatched disconnect acknowledgement cannot be accepted as another bank removal', () async {
    await link('bank-a');
    await link('bank-b');
    backend.wrongDisconnectAck = true;
    await expectLater(
      controller.disconnectBankConnection('bank-a'),
      throwsA(isA<BankConnectionException>()),
    );
    expect(controller.bankConnections.single.connectionId, 'bank-b');
    expect(controller.authorizedBankConnections.keys, contains('bank-a'));
    backend.wrongDisconnectAck = false;
    await controller.disconnectBankConnection('bank-a');
    expect(controller.authorizedBankConnections.keys, ['bank-b']);
  });

  test(
    'restoring excluded disconnected history does not reactivate bank updates',
    () async {
      await link('bank-a');
      await link('bank-b');
      backend.previewDuplicates['bank-a'] = ['bank-b'];
      await controller.reviewBankConnections();
      await controller.excludeDuplicateBank('bank-a', 'bank-b');
      await controller.disconnectBankConnection('bank-a');
      await controller.restoreExcludedBank('bank-a');
      final row = (await controller.reviewBankConnections()).singleWhere(
        (r) => r.id == 'bank-a',
      );
      expect(row.excluded, false);
      expect(row.enabled, false);
      expect(row.authorizationPresent, false);
      expect(controller.accounts, hasLength(4));
      expect(controller.bankConnections.single.connectionId, 'bank-b');
      await reopen();
      expect(controller.bankConnections.single.connectionId, 'bank-b');
    },
  );

  test(
    'newly returned loan can join existing sync without another Plaid link',
    () async {
      backend.hideLoan = true;
      await link('bank-a');
      expect(controller.netWorth.debtsMinor, 0);
      final starts = backend.linkStarts;
      backend.hideLoan = false;
      final preview = await controller.previewExistingBankAccounts('bank-a');
      expect(preview.accounts, hasLength(2));
      expect(backend.linkStarts, starts);
      await controller.confirmBankConnection(
        preview.accounts.map((a) => a.accountKey).toSet(),
      );
      expect(controller.netWorth.debtsMinor, 1000000);
      expect(controller.bankConnections, hasLength(1));
      await reopen();
      backend.loanBalance = -990000;
      await controller.syncBanks(force: true);
      expect(controller.netWorth.debtsMinor, 990000);
      expect(backend.linkStarts, starts);
    },
  );
}
