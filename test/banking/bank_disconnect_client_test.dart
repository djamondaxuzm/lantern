import 'dart:convert';
import 'dart:io';

import 'package:cashflow/banking/bank_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const pairing = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  late HttpServer server;
  late BankBackend backend;
  late Object response;
  late int status;
  late List<(String, Uri, String?)> requests;

  setUp(() async {
    response = {
      'disconnected': true,
      'connectionId': 'item-selected',
      'removedSessionIds': ['session-selected'],
    };
    status = 200;
    requests = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add((
        request.method,
        request.uri,
        request.headers.value(HttpHeaders.authorizationHeader),
      ));
      await request.drain<void>();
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

  test('disconnect sends one selected DELETE and returns immutable associated session IDs', () async {
    final result = await backend.disconnect('item-selected');
    expect(result.connectionId, 'item-selected');
    expect(result.removedSessionIds, ['session-selected']);
    expect(() => result.removedSessionIds.add('extra'), throwsUnsupportedError);
    expect(requests.length, 1);
    expect(requests.single.$1, 'DELETE');
    expect(requests.single.$2.path, '/v1/connections/item-selected');
    expect(requests.single.$3, 'Bearer $pairing');
  });

  test('legacy successful acknowledgement remains compatible without session metadata', () async {
    response = {'disconnected': true};
    final result = await backend.disconnect('item-selected');
    expect(result.connectionId, 'item-selected');
    expect(result.removedSessionIds, isEmpty);
  });

  test('a missing, false, mismatched or malformed acknowledgement never reports success', () async {
    for (final bad in <Object>[
      {},
      {'disconnected': false},
      {'disconnected': 'true'},
      {'disconnected': true, 'connectionId': 'another-bank'},
      {'disconnected': true, 'removedSessionIds': 'session'},
      {
        'disconnected': true,
        'removedSessionIds': ['\u0000'],
      },
      {
        'disconnected': true,
        'removedSessionIds': [123],
      },
    ]) {
      response = bad;
      await expectLater(
        backend.disconnect('item-selected'),
        throwsA(isA<BankConnectionException>()),
      );
    }
  });

  test('selected identifiers remain one escaped path component', () async {
    response = {'disconnected': true, 'connectionId': 'item/selected ?'};
    final result = await backend.disconnect('item/selected ?');
    expect(result.connectionId, 'item/selected ?');
    expect(requests.single.$2.pathSegments, [
      'v1',
      'connections',
      'item/selected ?',
    ]);
    expect(requests.single.$2.hasQuery, isFalse);
  });

  test(
    'provider storage errors remain actionable and never become a success',
    () async {
      status = 503;
      response = {
        'error': {
          'code': 'DISCONNECT_SAVE_FAILED',
          'message':
              'Retry this bank. $pairing https://synthetic.invalid/private',
        },
      };
      await expectLater(
        backend.disconnect('item-selected'),
        throwsA(
          isA<BankConnectionException>()
              .having((error) => error.code, 'code', 'DISCONNECT_SAVE_FAILED')
              .having(
                (error) => error.message.contains(pairing),
                'pairing redacted',
                isFalse,
              )
              .having(
                (error) => error.message.contains('synthetic.invalid'),
                'URL redacted',
                isFalse,
              ),
        ),
      );
    },
  );

  test(
    'remote review explicitly identifies a retained provider authorization',
    () async {
      response = {
        'connections': [
          {
            'id': 'item-selected',
            'institution': 'Synthetic bank',
            'accounts': [],
            'error': 'This bank needs attention.',
          },
        ],
      };
      final rows = await backend.reviewConnections();
      expect(rows.single.authorizationPresent, isTrue);
      expect(rows.single.error, 'This bank needs attention.');
    },
  );
}
