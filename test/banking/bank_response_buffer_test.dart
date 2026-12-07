import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/banking/bank_backend.dart';
import 'package:flutter_test/flutter_test.dart';

const _pairing = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _limit = 32 * 1024 * 1024;
final _status = utf8.encode(
  '{"version":1,"provider":"plaid","environment":"sandbox","instanceId":"fixture"}',
);

void main() {
  test(
    'chunked bank JSON retains UTF-8 characters across byte boundaries',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final client = BankBackend(
        'http://127.0.0.1:' + server.port.toString(),
        _pairing,
      );
      addTearDown(client.close);
      final bytes = utf8.encode(
        jsonEncode({
          'connections': [
            {'id': 'fixture', 'institution': 'Caf\u00e9 \u5c71 Bank'},
          ],
        }),
      );
      server.listen((request) async {
        try {
          for (final byte in bytes) {
            request.response.add([byte]);
            await request.response.flush();
          }
          await request.response.close();
        } on SocketException {
          // Client cancellation is allowed during fixture teardown.
        }
      });
      expect(await client.connectionLabels(), {
        'fixture': 'Caf\u00e9 \u5c71 Bank',
      });
    },
  );

  test(
    '32 MiB body cap is exact and rejection frees the connection for retry',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final client = BankBackend(
        'http://127.0.0.1:' + server.port.toString(),
        _pairing,
      );
      addTearDown(client.close);
      var call = 0;
      server.listen((request) async {
        final size = switch (call++) {
          0 => _limit,
          1 => _limit + 1,
          _ => _status.length,
        };
        final spaces = Uint8List(64 * 1024)..fillRange(0, 64 * 1024, 32);
        try {
          request.response.add(_status);
          var remaining = size - _status.length;
          while (remaining > 0) {
            final count = remaining > spaces.length ? spaces.length : remaining;
            request.response.add(Uint8List.sublistView(spaces, 0, count));
            remaining -= count;
            await request.response.flush();
          }
          await request.response.close();
        } on SocketException {
          // The oversized response is deliberately canceled by the client.
        } on HttpException {
          // Same cancellation path on other supported runtimes.
        }
      });
      expect(await client.check(), 'sandbox');
      await expectLater(
        client.check(),
        throwsA(
          isA<BankConnectionException>().having(
            (error) => error.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      expect(await client.check(), 'sandbox');
    },
  );

  test(
    'malformed UTF-8 is rejected rather than silently changing bank text',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final client = BankBackend(
        'http://127.0.0.1:' + server.port.toString(),
        _pairing,
      );
      addTearDown(client.close);
      server.listen((request) async {
        request.response.add([123, 34, 120, 34, 58, 34, 0xff, 34, 125]);
        await request.response.close();
      });
      await expectLater(
        client.check(),
        throwsA(
          isA<BankConnectionException>().having(
            (error) => error.code,
            'code',
            'BACKEND_INVALID_RESPONSE',
          ),
        ),
      );
    },
  );
}
