import 'dart:convert';
import 'dart:io';

import 'package:cashflow/banking/bank_backend.dart';
import 'package:cashflow/domain/bank_connection_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'bank_diagnostics_fixture.dart';

void main() {
  const pairing = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  BankConnectionDiagnostics parse(Map<String, dynamic> value) =>
      BankConnectionDiagnostics.fromJson(
        value,
        expectedConnectionId: 'item-selected',
      );

  test('every backend outcome parses without deriving coverage from consent scopes', () {
    for (final classification in [
      'LOAN_AVAILABLE',
      'LOAN_NOT_RETURNED',
      'LOAN_FILTERED',
      'NO_ACCOUNTS',
      'CONNECTION_NEEDS_REPAIR',
      'CONNECTION_ERROR',
      'DIAGNOSTICS_INCOMPLETE',
    ]) {
      final result = parse(
        bankDiagnosticsFixture(classification: classification),
      );
      expect(result.classification, classification);
      expect(result.item.consentedProducts.contains('liabilities'), isFalse);
    }
    final result = parse(bankDiagnosticsFixture());
    expect(result.accounts.supportedLoanCount, 1);
    expect(
      result.item.lastSuccessfulTransactionsUpdate,
      DateTime.utc(2026, 12, 7, 5),
    );
    expect(result.item.lastSuccessfulTransactionsUpdate!.isUtc, isTrue);
  });

  test(
    'unavailable account checks keep unknown counts instead of zero debt',
    () {
      final value = bankDiagnosticsFixture(
        classification: 'DIAGNOSTICS_INCOMPLETE',
      );
      value['accounts'] = {
        'status': 'error',
        'errorCode': 'INSTITUTION_DOWN',
        'requestId': null,
        'totalCount': null,
        'loanCount': null,
        'supportedCount': null,
        'supportedLoanCount': null,
        'groups': <Object>[],
      };
      final result = parse(value);
      expect(result.accounts.loanCount, isNull);
      expect(result.accounts.supportedLoanCount, isNull);
      expect(result.supportReport, contains('Provider loans: unknown'));
    },
  );

  test('parsed nested lists are immutable and detached from response JSON', () {
    final value = bankDiagnosticsFixture();
    final result = parse(value);
    (value['accounts']['groups'] as List).clear();
    (value['item']['products'] as List).clear();
    expect(result.accounts.groups, hasLength(2));
    expect(result.item.products, ['transactions']);
    expect(() => result.accounts.groups.clear(), throwsUnsupportedError);
    expect(() => result.item.products.clear(), throwsUnsupportedError);
    expect(() => result.item.consentedProducts.clear(), throwsUnsupportedError);
    expect(
      () => result.item.consentedDataScopes.clear(),
      throwsUnsupportedError,
    );
  });

  test('support report contains validated support IDs and counts only', () {
    final result = parse(bankDiagnosticsFixture());
    expect(result.supportReport, contains('accounts-request-123'));
    expect(result.supportReport, contains('item-request-456'));
    expect(
      result.supportReport,
      contains('loan/auto, USD, SUPPORTED, count 1'),
    );
    expect(result.supportReport, contains('2026-12-07T05:00:00.000Z'));
    for (final forbidden in [
      'balanceMinor',
      'account_id',
      'access_token',
      'secret',
      '9876',
    ]) {
      expect(result.supportReport.contains(forbidden), isFalse);
    }
  });

  test(
    'missing provider update time stays unknown instead of becoming fetch time',
    () {
      final value = bankDiagnosticsFixture();
      value['item']['lastSuccessfulTransactionsUpdate'] = null;
      value['item']['lastFailedTransactionsUpdate'] = null;
      final result = parse(value);
      expect(result.item.lastSuccessfulTransactionsUpdate, isNull);
      expect(
        result.supportReport,
        contains('Last successful Transactions update: unknown'),
      );
    },
  );

  test(
    'latest failed extraction is validated consistently with backend outcome',
    () {
      final value = bankDiagnosticsFixture();
      value['item']['lastFailedTransactionsUpdate'] =
          '2026-12-07T06:00:00.000Z';
      expect(() => parse(value), throwsFormatException);
      value['classification'] = 'CONNECTION_ERROR';
      value['nextAction'] = 'RETRY_DIAGNOSTIC';
      expect(parse(value).classification, 'CONNECTION_ERROR');
    },
  );

  test('malformed schemas, count inconsistencies, status tampering and arbitrary text are rejected', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (row) => row['version'] = 2,
      (row) => row['version'] = 1.0,
      (row) => row['connectionId'] = 'other-bank',
      (row) => row['item']['itemId'] = 'other-bank',
      (row) => row['item']['itemId'] = null,
      (row) => row['accounts']['loanCount'] = -1,
      (row) => row['accounts']['loanCount'] = 0,
      (row) => row['accounts']['totalCount'] = 3,
      (row) => row['accounts']['supportedCount'] = 1.5,
      (row) => row['accounts']['groups'].add(row['accounts']['groups'][0]),
      (row) =>
          row['accounts']['groups'][1]['supportStatus'] = 'UNSUPPORTED_TYPE',
      (row) => row['accounts']['groups'][1]['currency'] = 'EUR',
      (row) => row['accounts']['groups'][1]['count'] = 251,
      (row) =>
          row['accounts']['groups'][1]['subtype'] = 'arbitrary private text',
      (row) => row['item']['products'] = ['transactions', 'private-secret'],
      (row) => row['item']['products'] = List.filled(65, 'transactions'),
      (row) => row['item']['products'] = ['transactions', 'transactions'],
      (row) => row['item']['requestId'] = 'access-production-private-token',
      (row) => row['item']['requestId'] = 'bad\nvalue',
      (row) => row['item']['requestId'] = 'x' * 129,
      (row) => row['item']['lastSuccessfulTransactionsUpdate'] =
          '2026-02-30T05:00:00Z',
      (row) => row['item']['lastSuccessfulTransactionsUpdate'] =
          '2026-12-07T24:00:00Z',
      (row) => row['item']['errorCode'] = 'PRIVATE_SECRET_ERROR',
      (row) => row['item']['requestErrorCode'] = 'INSTITUTION_DOWN',
      (row) => row['item']['status'] = 'healthy',
      (row) => row['item'] = [],
      (row) => row['accounts'].remove('loanCount'),
      (row) => row['accounts']['errorCode'] = 'INSTITUTION_DOWN',
      (row) => row['accounts']['accountNames'] = ['Private account'],
      (row) => row['classification'] = 'LOAN_NOT_RETURNED',
      (row) => row['nextAction'] = 'CREATE_NEW_BANK',
    ];
    for (var i = 0; i < mutations.length; i++) {
      final value = bankDiagnosticsFixture();
      mutations[i](value);
      expect(() => parse(value), throwsFormatException, reason: 'mutation $i');
    }
  });

  test('known pairing credentials are rejected even in an otherwise valid support identifier', () {
    final value = bankDiagnosticsFixture();
    value['accounts']['requestId'] = 'prefix-${pairing}-suffix';
    expect(
      () => BankConnectionDiagnostics.fromJson(
        value,
        expectedConnectionId: 'item-selected',
        forbiddenValues: [pairing],
      ),
      throwsFormatException,
    );
  });

  group('diagnostic HTTP client', () {
    late HttpServer server;
    late BankBackend backend;
    late Object response;
    late int status;
    late List<(String, Uri, String?, String)> requests;

    setUp(() async {
      response = bankDiagnosticsFixture();
      status = 200;
      requests = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests.add((
          request.method,
          request.uri,
          request.headers.value(HttpHeaders.authorizationHeader),
          await utf8.decoder.bind(request).join(),
        ));
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(response));
        await request.response.close();
      });
      backend = BankBackend('http://127.0.0.1:${server.port}', pairing);
    });
    tearDown(() async {
      backend.close();
      await server.close(force: true);
    });

    test('sends one authenticated GET for the selected existing connection with no body', () async {
      final result = await backend.diagnose('item-selected');
      expect(result.classification, 'LOAN_AVAILABLE');
      expect(requests, hasLength(1));
      expect(requests.single.$1, 'GET');
      expect(
        requests.single.$2.path,
        '/v1/connections/item-selected/diagnostics',
      );
      expect(requests.single.$3, 'Bearer $pairing');
      expect(requests.single.$4, isEmpty);
    });

    test('mismatch, malformed data and injected pairing keys become safe client errors', () async {
      for (var i = 0; i < 4; i++) {
        final data = bankDiagnosticsFixture();
        switch (i) {
          case 0:
            data['connectionId'] = 'wrong-item';
          case 1:
            data['item']['itemId'] = 'wrong-item';
          case 2:
            data['accounts'] = {};
          case 3:
            data['item']['requestId'] = pairing;
        }
        response = data;
        await expectLater(
          backend.diagnose('item-selected'),
          throwsA(
            isA<BankConnectionException>()
                .having(
                  (error) => error.code,
                  'code',
                  'BACKEND_INVALID_RESPONSE',
                )
                .having(
                  (error) => error.message.contains(pairing),
                  'no credential',
                  isFalse,
                ),
          ),
        );
      }
    });

    test('partial provider failures remain useful incomplete results, not zero accounts', () async {
      response = bankDiagnosticsFixture(
        classification: 'DIAGNOSTICS_INCOMPLETE',
      );
      final result = await backend.diagnose('item-selected');
      expect(result.item.status, 'error');
      expect(result.item.requestErrorCode, 'PROVIDER_UNAVAILABLE');
      expect(result.accounts.supportedLoanCount, 1);
      expect(result.classification, 'DIAGNOSTICS_INCOMPLETE');
    });

    test('HTTP failure and authentication failure cannot become successful diagnostics', () async {
      status = 503;
      response = {
        'error': {
          'code': 'PROVIDER_UNAVAILABLE',
          'message': 'Retry. $pairing https://synthetic.invalid/private',
        },
      };
      await expectLater(
        backend.diagnose('item-selected'),
        throwsA(
          isA<BankConnectionException>()
              .having((error) => error.code, 'code', 'PROVIDER_UNAVAILABLE')
              .having(
                (error) => error.message.contains(pairing),
                'redacted',
                isFalse,
              ),
        ),
      );
      status = 401;
      await expectLater(
        backend.diagnose('item-selected'),
        throwsA(
          isA<BankConnectionException>().having(
            (error) => error.code,
            'code',
            'UNAUTHORIZED',
          ),
        ),
      );
    });
  });
}
