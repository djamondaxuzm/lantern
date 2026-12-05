// Exercises the real STDIO protocol and repository without clicking the UI.
// Run: dart run --verbosity=error tool/mcp_smoke.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:path/path.dart' as p;

void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Map<String, Object?> _map(Object? value) =>
    (value as Map).cast<String, Object?>();
List<Map<String, Object?>> _rows(Object? value) =>
    (value as List).map(_map).toList();

Future<void> main() async {
  final clock = Stopwatch()..start();
  final tempRoot = await Directory.systemTemp.resolveSymbolicLinks();
  final sandbox = await Directory(tempRoot).createTemp('cashflow-mcp-smoke-');
  final serverScript = File.fromUri(Platform.script.resolve('mcp_server.dart'));
  final client = MCPClient(
    Implementation(name: 'cashflow-mcp-smoke', version: '0.1.0'),
  );
  Process? process;
  var shutdown = false;
  var protocolLines = 0;
  var toolCalls = 0;
  var rejectedCalls = 0;
  Future<String>? errorOutput;
  try {
    process = await Process.start(
      Platform.resolvedExecutable,
      ['run', '--verbosity=error', serverScript.path],
      workingDirectory: p.dirname(p.dirname(serverScript.path)),
      environment: {
        'TEMP': sandbox.path,
        'TMP': sandbox.path,
        'DART_SUPPRESS_ANALYTICS': 'true',
      },
    );
    errorOutput = process.stderr.transform(utf8.decoder).join();
    final checkedOutput = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map((line) {
          final decoded = jsonDecode(line);
          _check(
            decoded is Map && decoded['jsonrpc'] == '2.0',
            'Server stdout contained a non-JSON-RPC line: $line',
          );
          protocolLines++;
          return utf8.encode('$line\n');
        });
    final server = client.connectServer(
      stdioChannel(input: checkedOutput, output: process.stdin),
    );
    final initialized = await server
        .initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: client.capabilities,
            clientInfo: client.implementation,
          ),
        )
        .timeout(const Duration(seconds: 60));
    _check(initialized.capabilities.tools != null, 'Tools capability missing.');
    server.notifyInitialized();
    final listing = await server.listTools(ListToolsRequest());
    final tools = {for (final tool in listing.tools) tool.name: tool};
    _check(tools.length == 8, 'Expected eight Cashflow tools.');
    for (final tool in tools.values) {
      _check(
        tool.inputSchema.additionalProperties == false,
        '${tool.name} accepts unspecified inputs.',
      );
      _check(
        tool.toolAnnotations?.openWorldHint == false,
        '${tool.name} is not marked local-only.',
      );
    }

    Future<Map<String, Object?>> call(
      String name,
      Map<String, Object?> args, {
      bool fail = false,
    }) async {
      toolCalls++;
      final result = await server
          .callTool(CallToolRequest(name: name, arguments: args))
          .timeout(const Duration(seconds: 30));
      final data = result.structuredContent;
      _check(data != null, '$name omitted structuredContent.');
      _check(
        tools[name]!.outputSchema!.validate(data).isEmpty,
        '$name violated its output schema.',
      );
      final encoded = (result.content.first as TextContent).text;
      _check(
        jsonEncode(jsonDecode(encoded)) == jsonEncode(data),
        '$name text/structured outputs differ.',
      );
      if (fail) {
        _check(
          result.isError == true && data!['ok'] == false,
          '$name should reject $args.',
        );
        rejectedCalls++;
      } else {
        _check(
          result.isError != true && data!['ok'] == true,
          '$name failed: $data',
        );
      }
      return data!;
    }

    final created = await call('cashflow_new_fixture', {'mode': 'empty'});
    final fixture = created['fixtureId'] as String;
    final date = _map(created['state'])['asOf'] as String;
    _check(
      _rows(_map(created['state'])['accounts']).isEmpty,
      'Empty fixture was seeded.',
    );
    final checking =
        (await call('cashflow_add_account', {
              'fixtureId': fixture,
              'name': 'Synthetic checking',
              'kind': 'checking',
              'openingBalanceMinor': 100000,
            }))['createdAccountId']
            as String;
    final card =
        (await call('cashflow_add_account', {
              'fixtureId': fixture,
              'name': 'Synthetic card',
              'kind': 'creditCard',
              'openingBalanceMinor': -20000,
            }))['createdAccountId']
            as String;
    Map<String, Object?> entry(
      int amount, {
      String kind = 'expense',
      String payee = 'Synthetic store',
      bool pending = false,
    }) => {
      'fixtureId': fixture,
      'accountId': checking,
      'occurredOn': date,
      'payee': payee,
      'category': kind == 'income' ? 'Salary' : 'Groceries',
      'kind': kind,
      'amountMinor': amount,
      'isPending': pending,
    };
    await call(
      'cashflow_add_entry',
      entry(100000, kind: 'income', payee: 'Synthetic employer'),
    );
    await call(
      'cashflow_add_entry',
      entry(-30000, payee: "Groceries 50%_off 'quoted'"),
    );
    await call('cashflow_add_entry', entry(5000, payee: 'Synthetic refund'));
    final pending =
        (await call(
              'cashflow_add_entry',
              entry(-7000, pending: true),
            ))['createdEntryId']
            as String;
    final moved = await call('cashflow_transfer', {
      'fixtureId': fixture,
      'fromAccountId': checking,
      'toAccountId': card,
      'occurredOn': date,
      'amountMinor': 20000,
    });
    var state = _map(moved['state']);
    var report = _map(state['report']);
    _check(
      report['incomeMinor'] == 100000 &&
          report['expenseMinor'] == 25000 &&
          report['netMinor'] == 75000,
      'Income/expense/refund totals do not reconcile.',
    );
    _check(
      report['pendingCount'] == 1 && report['transferCount'] == 1,
      'Pending or transfer counting is incorrect.',
    );
    _check(
      state['balanceMinor'] == 155000,
      'Account balances included pending spending or double-counted transfers.',
    );

    final posted = await call('cashflow_update_entry', {
      ...entry(-7100),
      'entryId': pending,
    });
    report = _map(_map(posted['state'])['report']);
    _check(
      report['expenseMinor'] == 32100 &&
          report['pendingCount'] == 0 &&
          report['netMinor'] == 67900,
      'Editing/posting a pending transaction did not update totals.',
    );
    final cardState = _map(
      (await call('cashflow_get_state', {
        'fixtureId': fixture,
        'accountId': card,
      }))['state'],
    );
    _check(
      _map(cardState['report'])['netMinor'] == 0 &&
          _map(cardState['report'])['transferCount'] == 1,
      'An account-filtered transfer became income.',
    );
    final transferId = _rows(cardState['entries']).single['id'] as String;
    await call('cashflow_update_entry', {
      ...entry(1000, kind: 'income'),
      'entryId': transferId,
    }, fail: true);

    final ids = <String>{};
    for (var offset = 0; offset < 6; offset += 2) {
      final page = _map(
        (await call('cashflow_get_state', {
          'fixtureId': fixture,
          'offset': offset,
          'limit': 2,
        }))['state'],
      );
      ids.addAll(_rows(page['entries']).map((e) => e['id'] as String));
      _check(
        page['hasMore'] == (offset < 4),
        'Pagination hasMore is incorrect.',
      );
    }
    _check(ids.length == 6, 'Pagination skipped or repeated transactions.');
    final literalSearch = _map(
      (await call('cashflow_get_state', {
        'fixtureId': fixture,
        'search': '%_',
      }))['state'],
    );
    _check(
      _rows(literalSearch['entries']).length == 1,
      'Search wildcard characters were not escaped.',
    );

    await call('cashflow_get_state', {
      'fixtureId': 'does-not-exist',
    }, fail: true);
    await call('cashflow_new_fixture', {
      'mode': 'empty',
      'path': 'C:\\do-not-open.sqlite',
    }, fail: true);
    await call('cashflow_get_state', {
      'fixtureId': fixture,
      'path': 'C:\\do-not-open.sqlite',
    }, fail: true);
    await call('cashflow_add_entry', {
      ...entry(-100),
      'occurredOn': '2024-02-31',
    }, fail: true);
    await call('cashflow_add_entry', {
      ...entry(-100),
      'occurredOn': '$date\n',
    }, fail: true);
    await call('cashflow_add_entry', entry(0), fail: true);
    await call('cashflow_add_entry', {
      ...entry(-100),
      'amountMinor': 1.25,
    }, fail: true);
    await call('cashflow_add_entry', entry(1000000000000), fail: true);
    await call('cashflow_transfer', {
      'fixtureId': fixture,
      'fromAccountId': checking,
      'toAccountId': 'missing',
      'occurredOn': date,
      'amountMinor': 100,
    }, fail: true);
    final tomorrow = DateTime.now().add(const Duration(days: 2));
    final futureDate =
        '${tomorrow.year}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}';
    await call('cashflow_new_fixture', {
      'mode': 'empty',
      'asOf': futureDate,
    }, fail: true);

    state = _map(
      (await call('cashflow_delete_entry', {
        'fixtureId': fixture,
        'entryId': transferId,
      }))['state'],
    );
    _check(
      _map(state['report'])['transferCount'] == 0 &&
          _rows(state['entries']).length == 4,
      'Deleting a transfer did not delete both entries.',
    );
    _check(
      state['balanceMinor'] == 147900,
      'Failed mutations or transfer deletion changed combined wealth.',
    );
    final balances = {
      for (final a in _rows(state['accounts'])) a['id']: a['balanceMinor'],
    };
    _check(
      balances[checking] == 167900 && balances[card] == -20000,
      'Transfer deletion left an account unbalanced.',
    );
    await call('cashflow_close_fixture', {'fixtureId': fixture});
    await call('cashflow_get_state', {'fixtureId': fixture}, fail: true);
    _check(
      await sandbox
          .list()
          .where((e) => p.basename(e.path).startsWith('cashflow-mcp-'))
          .isEmpty,
      'Explicit close did not remove its temporary fixture.',
    );

    final demo = await call('cashflow_new_fixture', {'mode': 'demo'});
    _check(
      _rows(_map(demo['state'])['accounts']).length == 3,
      'Demo fixture did not use the app seed.',
    );
    await call('cashflow_new_fixture', {'mode': 'empty'});
    await client.shutdown();
    shutdown = true;
    final code = await process.exitCode.timeout(const Duration(seconds: 15));
    _check(code == 0, 'MCP server exited with code $code.');
    _check(
      await sandbox
          .list()
          .where((e) => p.basename(e.path).startsWith('cashflow-mcp-'))
          .isEmpty,
      'EOF shutdown left temporary fixtures behind.',
    );
    stdout.writeln(
      jsonEncode({
        'ok': true,
        'toolCount': tools.length,
        'toolCalls': toolCalls,
        'rejectedCalls': rejectedCalls,
        'protocolLines': protocolLines,
        'stdoutIsJsonRpcOnly': true,
        'fixturesDeletedOnCloseAndEof': true,
        'elapsedMilliseconds': clock.elapsedMilliseconds,
      }),
    );
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
    exitCode = 1;
  } finally {
    if (!shutdown) await client.shutdown();
    if (process != null) {
      try {
        await process.exitCode.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        process.kill();
        await process.exitCode;
      }
    }
    final diagnostics = await errorOutput;
    if (exitCode != 0 && diagnostics != null && diagnostics.isNotEmpty) {
      stderr.writeln(diagnostics);
    }
    final resolved = await sandbox.resolveSymbolicLinks();
    _check(
      p.equals(p.dirname(resolved), tempRoot) &&
          p.basename(resolved).startsWith('cashflow-mcp-smoke-'),
      'Refusing cleanup outside the smoke-test temporary directory.',
    );
    await sandbox.delete(recursive: true);
  }
}
