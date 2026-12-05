// A local testing MCP. It only owns throwaway fixtures created by this process.
// It cannot open application databases or accept caller-supplied file paths.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:dart_mcp/server.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final server = CashflowTestServer(stdioChannel(input: stdin, output: stdout));
  await server.done;
}

String _isoDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

DateTime _strictDate(String input, {DateTime? latest}) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(input);
  if (match == null || input.length != 10) {
    throw const FormatException('Dates must use YYYY-MM-DD.');
  }
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final result = DateTime(year, month, day);
  if (year < 1900 ||
      result.year != year ||
      result.month != month ||
      result.day != day) {
    throw const FormatException('Enter a real calendar date from 1900 onward.');
  }
  final ceiling = calendarDate(latest ?? DateTime.now());
  if (result.isAfter(ceiling)) {
    throw FormatException('The date cannot be after ${_isoDate(ceiling)}.');
  }
  return result;
}

int _integer(Map<String, Object?> args, String key, {int? fallback}) {
  final value = args[key] ?? fallback;
  if (value is! int) {
    throw FormatException(
      '$key must be an integer, in cents for monetary amounts.',
    );
  }
  return value;
}

final _idSchema = Schema.string(minLength: 1, maxLength: 100);
final _dateSchema = Schema.string(
  minLength: 10,
  maxLength: 10,
  pattern: r'^\d{4}-\d{2}-\d{2}$',
  description: 'A real YYYY-MM-DD calendar date from 1900 through today; invalid rollovers are rejected.',
);
final _amountSchema = Schema.int(
  minimum: -maxMoneyMinor,
  maximum: maxMoneyMinor,
);
Schema _enum(Iterable<String> values) =>
    Schema.fromMap({'type': 'string', 'enum': values.toList()});
ObjectSchema _object(Map<String, Schema> properties, List<String> required) =>
    Schema.object(
      properties: properties,
      required: required,
      additionalProperties: false,
    );
Schema _nullable(Schema schema) =>
    Schema.combined(anyOf: [schema, Schema.nil()]);

final _accountSchema = _object(
  {
    'id': _idSchema,
    'name': Schema.string(),
    'institution': Schema.string(),
    'kind': _enum(AccountKind.values.map((v) => v.name)),
    'currency': _enum(['USD']),
    'openingBalanceMinor': Schema.int(),
    'balanceMinor': Schema.int(),
  },
  [
    'id',
    'name',
    'institution',
    'kind',
    'currency',
    'openingBalanceMinor',
    'balanceMinor',
  ],
);
final _entrySchema = _object(
  {
    'id': _idSchema,
    'accountId': _idSchema,
    'occurredOn': _dateSchema,
    'payee': Schema.string(),
    'category': Schema.string(),
    'note': Schema.string(),
    'kind': _enum(FlowKind.values.map((v) => v.name)),
    'amountMinor': _amountSchema,
    'isPending': Schema.bool(),
    'transferGroupId': _nullable(_idSchema),
  },
  [
    'id',
    'accountId',
    'occurredOn',
    'payee',
    'category',
    'note',
    'kind',
    'amountMinor',
    'isPending',
    'transferGroupId',
  ],
);
final _reportSchema = _object(
  {
    'incomeMinor': Schema.int(),
    'expenseMinor': Schema.int(),
    'netMinor': Schema.int(),
    'pendingCount': Schema.int(),
    'transferCount': Schema.int(),
    'daily': Schema.list(
      items: _object(
        {
          'date': _dateSchema,
          'incomeMinor': Schema.int(),
          'expenseMinor': Schema.int(),
          'netMinor': Schema.int(),
        },
        ['date', 'incomeMinor', 'expenseMinor', 'netMinor'],
      ),
    ),
    'categories': Schema.list(
      items: _object(
        {'category': Schema.string(), 'amountMinor': Schema.int()},
        ['category', 'amountMinor'],
      ),
    ),
  },
  [
    'incomeMinor',
    'expenseMinor',
    'netMinor',
    'pendingCount',
    'transferCount',
    'daily',
    'categories',
  ],
);
final _stateSchema = _object(
  {
    'fixtureId': _idSchema,
    'mode': _enum(['empty', 'demo']),
    'asOf': _dateSchema,
    'currency': _enum(['USD']),
    'balanceMinor': Schema.int(),
    'selection': _object(
      {
        'period': _enum(ReportPeriod.values.map((v) => v.name)),
        'accountId': _nullable(_idSchema),
        'search': Schema.string(),
        'offset': Schema.int(),
        'limit': Schema.int(),
      },
      ['period', 'accountId', 'search', 'offset', 'limit'],
    ),
    'accounts': Schema.list(items: _accountSchema),
    'report': _reportSchema,
    'entries': Schema.list(items: _entrySchema),
    'hasMore': Schema.bool(),
  },
  [
    'fixtureId',
    'mode',
    'asOf',
    'currency',
    'balanceMinor',
    'selection',
    'accounts',
    'report',
    'entries',
    'hasMore',
  ],
);
final _outputSchema = _object(
  {
    'ok': Schema.bool(),
    'fixtureId': _idSchema,
    'state': _stateSchema,
    'createdAccountId': _idSchema,
    'createdEntryId': _idSchema,
    'transferGroupId': _idSchema,
    'deletedEntryId': _idSchema,
    'updatedEntryId': _idSchema,
    'closed': Schema.bool(),
    'error': Schema.string(),
  },
  ['ok'],
);

Future<void> _removeOwnedDirectory(Directory directory, String tempRoot) async {
  if (!await directory.exists()) return;
  final actual = await directory.resolveSymbolicLinks();
  final kind = await FileSystemEntity.type(directory.path, followLinks: false);
  if (kind != FileSystemEntityType.directory ||
      !p.equals(actual, directory.path) ||
      !p.equals(p.dirname(actual), tempRoot) ||
      !p.basename(actual).startsWith('cashflow-mcp-')) {
    throw StateError('Fixture cleanup refused an unexpected directory.');
  }
  await directory.delete(recursive: true);
}

final class _Fixture {
  _Fixture({
    required this.id,
    required this.directory,
    required this.tempRoot,
    required this.repository,
    required this.mode,
    required this.asOf,
  });
  final String id;
  final Directory directory;
  final String tempRoot;
  final FinanceRepository repository;
  final String mode;
  final DateTime asOf;
  bool closed = false;

  Future<void> destroy() async {
    closed = true;
    await repository.close();
    // Recursive deletion is limited to the exact, direct child directory that
    // this process created. Reject replacement links or changed destinations.
    await _removeOwnedDirectory(directory, tempRoot);
  }
}

base class CashflowTestServer extends MCPServer with ToolsSupport {
  CashflowTestServer(super.channel)
    : super.fromStreamChannel(
        implementation: Implementation(
          name: 'cashflow-local-tests',
          version: '0.1.0',
        ),
        instructions:
            'Test Cashflow using disposable synthetic SQLite fixtures. Start with cashflow_new_fixture. '
            'All amounts are integer USD cents. The tools reuse the app repository and never open real application '
            'databases, connect banks, or accept file paths. Fixtures are deleted on close or normal disconnect.',
      ) {
    _register(
      'cashflow_new_fixture',
      'Create an isolated empty or synthetic demo SQLite test fixture. No real data is read.',
      {
        'mode': _enum(['empty', 'demo']),
        'asOf': _dateSchema,
      },
      ['mode'],
      _newFixture,
    );
    _register(
      'cashflow_get_state',
      'Read account balances, report totals, daily/category breakdowns and paginated entries from a test fixture. '
          'Pending entries and transfers are excluded from income/spending. Account balances are not date-filtered.',
      {
        'fixtureId': _idSchema,
        'period': _enum(ReportPeriod.values.map((v) => v.name)),
        'asOf': _dateSchema,
        'accountId': _idSchema,
        'search': Schema.string(maxLength: 200),
        'offset': Schema.int(minimum: 0, maximum: 1000000),
        'limit': Schema.int(minimum: 1, maximum: 500),
      },
      ['fixtureId'],
      _getState,
      readOnly: true,
    );
    _register(
      'cashflow_add_account',
      'Add a synthetic account to a fixture. Credit-card debt uses a negative opening balance.',
      {
        'fixtureId': _idSchema,
        'name': Schema.string(minLength: 1, maxLength: 100),
        'institution': Schema.string(maxLength: 100),
        'kind': _enum(AccountKind.values.map((v) => v.name)),
        'openingBalanceMinor': _amountSchema,
      },
      ['fixtureId', 'name', 'kind', 'openingBalanceMinor'],
      _addAccount,
    );
    final entryProperties = <String, Schema>{
      'fixtureId': _idSchema,
      'accountId': _idSchema,
      'occurredOn': _dateSchema,
      'payee': Schema.string(minLength: 1, maxLength: 200),
      'category': Schema.string(minLength: 1, maxLength: 80),
      'kind': _enum(['income', 'expense']),
      'amountMinor': _amountSchema,
      'note': Schema.string(maxLength: 2000),
      'isPending': Schema.bool(),
    };
    const entryRequired = [
      'fixtureId',
      'accountId',
      'occurredOn',
      'payee',
      'category',
      'kind',
      'amountMinor',
    ];
    _register(
      'cashflow_add_entry',
      'Add a synthetic income/expense transaction. Income is positive; expenses negative. '
          'Negative income reverses income; positive expenses are refunds. Amount must be nonzero. Use the transfer tool for account transfers.',
      entryProperties,
      entryRequired,
      _addEntry,
    );
    _register(
      'cashflow_update_entry',
      'Replace the fields of an existing synthetic non-transfer entry, including pending/posted status. '
          'Transfers must be deleted and recreated as a pair.',
      {...entryProperties, 'entryId': _idSchema},
      [...entryRequired, 'entryId'],
      _updateEntry,
      destructive: true,
      idempotent: true,
    );
    _register(
      'cashflow_transfer',
      'Move a positive amount between two fixture accounts atomically. Creates two linked entries; '
          'also use this for credit-card payments. Does not count as income or spending.',
      {
        'fixtureId': _idSchema,
        'fromAccountId': _idSchema,
        'toAccountId': _idSchema,
        'occurredOn': _dateSchema,
        'amountMinor': Schema.int(minimum: 1, maximum: maxMoneyMinor),
        'note': Schema.string(maxLength: 2000),
      },
      [
        'fixtureId',
        'fromAccountId',
        'toAccountId',
        'occurredOn',
        'amountMinor',
      ],
      _transfer,
    );
    _register(
      'cashflow_delete_entry',
      'Delete a synthetic entry. Deleting either side of a transfer removes both sides atomically.',
      {'fixtureId': _idSchema, 'entryId': _idSchema},
      ['fixtureId', 'entryId'],
      _deleteEntry,
      destructive: true,
      idempotent: true,
    );
    _register(
      'cashflow_close_fixture',
      'Close and permanently delete one temporary fixture owned by this server. It cannot target app databases.',
      {'fixtureId': _idSchema},
      ['fixtureId'],
      _closeFixture,
      destructive: true,
      idempotent: true,
    );
  }

  final _fixtures = <String, _Fixture>{};
  final _random = Random.secure();
  Future<void> _tail = Future.value();
  Future<void>? _shutdownFuture;
  bool _stopping = false;

  void _register(
    String name,
    String description,
    Map<String, Schema> properties,
    List<String> required,
    Future<Map<String, Object?>> Function(Map<String, Object?>) action, {
    bool readOnly = false,
    bool destructive = false,
    bool idempotent = false,
  }) {
    final input = _object(properties, required);
    registerTool(
      Tool(
        name: name,
        description: description,
        inputSchema: input,
        outputSchema: _outputSchema,
        annotations: ToolAnnotations(
          readOnlyHint: readOnly,
          destructiveHint: destructive,
          idempotentHint: readOnly || idempotent,
          openWorldHint: false,
        ),
      ),
      (request) {
        final next = _tail.then((_) async {
          try {
            if (_stopping) throw StateError('The testing server is closing.');
            final args = request.arguments ?? const <String, Object?>{};
            final errors = input.validate(args);
            if (errors.isNotEmpty) {
              throw FormatException(
                errors.map((e) => e.toErrorString()).join('; '),
              );
            }
            return _result({'ok': true, ...await action(args)});
          } catch (error) {
            final message = error.toString().replaceFirst(
              RegExp(
                r'^(Bad state: |Invalid argument\(s\): |FormatException: )',
              ),
              '',
            );
            return _result({'ok': false, 'error': message}, failed: true);
          }
        });
        _tail = next.then((_) {});
        return next;
      },
      validateArguments: false,
    );
  }

  CallToolResult _result(Map<String, Object?> value, {bool failed = false}) =>
      CallToolResult(
        structuredContent: value,
        content: [TextContent(text: jsonEncode(value))],
        isError: failed,
      );

  _Fixture _fixture(Map<String, Object?> args) {
    final fixture = _fixtures[args['fixtureId']];
    if (fixture == null || fixture.closed) {
      throw StateError('Unknown or closed fixtureId. Create a fixture first.');
    }
    return fixture;
  }

  Future<Map<String, Object?>> _newFixture(Map<String, Object?> args) async {
    if (_fixtures.length >= 16) {
      throw StateError(
        'Close an existing fixture before creating another (limit: 16).',
      );
    }
    final asOf = args['asOf'] == null
        ? calendarDate(DateTime.now())
        : _strictDate(args['asOf'] as String);
    final tempRoot = await Directory.systemTemp.resolveSymbolicLinks();
    final created = await Directory(tempRoot).createTemp('cashflow-mcp-');
    final directory = Directory(await created.resolveSymbolicLinks());
    late final FinanceRepository repository;
    try {
      repository = await FinanceRepository.open(
        p.join(directory.path, 'fixture.sqlite'),
        allowPlaintextForTesting: true,
      );
    } catch (_) {
      await _removeOwnedDirectory(directory, tempRoot);
      rethrow;
    }
    final id =
        'fixture-${List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final fixture = _Fixture(
      id: id,
      directory: directory,
      tempRoot: tempRoot,
      repository: repository,
      mode: args['mode'] as String,
      asOf: asOf,
    );
    try {
      if (fixture.mode == 'demo') await repository.seedDemo(asOf);
      _fixtures[id] = fixture;
      return {'fixtureId': id, 'state': await _state(fixture, const {})};
    } catch (_) {
      _fixtures.remove(id);
      await fixture.destroy();
      rethrow;
    }
  }

  Future<Map<String, Object?>> _state(
    _Fixture fixture,
    Map<String, Object?> args,
  ) async {
    final period = ReportPeriod.values.byName(
      args['period'] as String? ?? 'last30Days',
    );
    final asOf = args['asOf'] == null
        ? fixture.asOf
        : _strictDate(args['asOf'] as String);
    final range = DateRange.forPeriod(period, asOf);
    final accountId = args['accountId'] as String?;
    final search = args['search'] as String? ?? '';
    final offset = _integer(args, 'offset', fallback: 0);
    final limit = _integer(args, 'limit', fallback: 50);
    final accounts = await fixture.repository.getAccounts();
    if (accountId != null && !accounts.any((a) => a.id == accountId)) {
      throw StateError('Unknown accountId in this fixture.');
    }
    final report = await fixture.repository.report(range, accountId: accountId);
    final page = await fixture.repository.transactions(
      range,
      accountId: accountId,
      search: search,
      offset: offset,
      limit: limit,
    );
    return {
      'fixtureId': fixture.id,
      'mode': fixture.mode,
      'asOf': _isoDate(asOf),
      'currency': 'USD',
      'balanceMinor': accounts.fold<int>(0, (sum, a) => sum + a.balanceMinor),
      'selection': {
        'period': period.name,
        'accountId': accountId,
        'search': search,
        'offset': offset,
        'limit': limit,
      },
      'accounts': accounts
          .map(
            (a) => {
              'id': a.id,
              'name': a.name,
              'institution': a.institution,
              'kind': a.kind.name,
              'currency': a.currency,
              'openingBalanceMinor': a.openingBalanceMinor,
              'balanceMinor': a.balanceMinor,
            },
          )
          .toList(),
      'report': {
        'incomeMinor': report.incomeMinor,
        'expenseMinor': report.expenseMinor,
        'netMinor': report.netMinor,
        'pendingCount': report.pendingCount,
        'transferCount': report.transferCount,
        'daily': report.daily
            .map(
              (d) => {
                'date': _isoDate(d.date),
                'incomeMinor': d.incomeMinor,
                'expenseMinor': d.expenseMinor,
                'netMinor': d.netMinor,
              },
            )
            .toList(),
        'categories': report.categories
            .map((c) => {'category': c.category, 'amountMinor': c.amountMinor})
            .toList(),
      },
      'entries': page.entries
          .map(
            (e) => {
              'id': e.id,
              'accountId': e.accountId,
              'occurredOn': _isoDate(e.occurredOn),
              'payee': e.payee,
              'category': e.category,
              'note': e.note,
              'kind': e.kind.name,
              'amountMinor': e.amountMinor,
              'isPending': e.isPending,
              'transferGroupId': e.transferGroupId,
            },
          )
          .toList(),
      'hasMore': page.hasMore,
    };
  }

  Future<Map<String, Object?>> _getState(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    return {'fixtureId': fixture.id, 'state': await _state(fixture, args)};
  }

  Future<Map<String, Object?>> _addAccount(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    final previous = (await fixture.repository.getAccounts())
        .map((a) => a.id)
        .toSet();
    await fixture.repository.addAccount(
      name: args['name'] as String,
      institution: args['institution'] as String? ?? '',
      kind: AccountKind.values.byName(args['kind'] as String),
      openingBalanceMinor: _integer(args, 'openingBalanceMinor'),
    );
    final created = (await fixture.repository.getAccounts()).singleWhere(
      (a) => !previous.contains(a.id),
    );
    return {
      'fixtureId': fixture.id,
      'createdAccountId': created.id,
      'state': await _state(fixture, const {}),
    };
  }

  Future<List<LedgerEntry>> _entriesOn(
    _Fixture fixture,
    String accountId,
    DateTime date,
  ) async {
    final range = DateRange(
      start: date,
      endExclusive: DateTime(date.year, date.month, date.day + 1),
    );
    final entries = <LedgerEntry>[];
    while (true) {
      final page = await fixture.repository.transactions(
        range,
        accountId: accountId,
        offset: entries.length,
        limit: 500,
      );
      entries.addAll(page.entries);
      if (!page.hasMore) return entries;
    }
  }

  Future<Map<String, Object?>> _addEntry(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    final date = _strictDate(
      args['occurredOn'] as String,
      latest: fixture.asOf,
    );
    final accountId = args['accountId'] as String;
    final previous = (await _entriesOn(
      fixture,
      accountId,
      date,
    )).map((e) => e.id).toSet();
    await fixture.repository.addEntry(
      accountId: accountId,
      occurredOn: date,
      payee: args['payee'] as String,
      category: args['category'] as String,
      kind: FlowKind.values.byName(args['kind'] as String),
      amountMinor: _integer(args, 'amountMinor'),
      note: args['note'] as String? ?? '',
      isPending: args['isPending'] as bool? ?? false,
    );
    final entry = (await _entriesOn(
      fixture,
      accountId,
      date,
    )).singleWhere((e) => !previous.contains(e.id));
    return {
      'fixtureId': fixture.id,
      'createdEntryId': entry.id,
      'state': await _state(fixture, const {}),
    };
  }

  Future<Map<String, Object?>> _updateEntry(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    final id = args['entryId'] as String;
    await fixture.repository.updateEntry(
      id,
      accountId: args['accountId'] as String,
      occurredOn: _strictDate(
        args['occurredOn'] as String,
        latest: fixture.asOf,
      ),
      payee: args['payee'] as String,
      category: args['category'] as String,
      kind: FlowKind.values.byName(args['kind'] as String),
      amountMinor: _integer(args, 'amountMinor'),
      note: args['note'] as String? ?? '',
      isPending: args['isPending'] as bool? ?? false,
    );
    return {
      'fixtureId': fixture.id,
      'updatedEntryId': id,
      'state': await _state(fixture, const {}),
    };
  }

  Future<Map<String, Object?>> _transfer(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    final date = _strictDate(
      args['occurredOn'] as String,
      latest: fixture.asOf,
    );
    final from = args['fromAccountId'] as String;
    final previous = (await _entriesOn(
      fixture,
      from,
      date,
    )).map((e) => e.id).toSet();
    await fixture.repository.addTransfer(
      fromAccountId: from,
      toAccountId: args['toAccountId'] as String,
      occurredOn: date,
      amountMinor: _integer(args, 'amountMinor'),
      note: args['note'] as String? ?? '',
    );
    final entry = (await _entriesOn(
      fixture,
      from,
      date,
    )).singleWhere((e) => !previous.contains(e.id));
    return {
      'fixtureId': fixture.id,
      'transferGroupId': entry.transferGroupId,
      'state': await _state(fixture, const {}),
    };
  }

  Future<Map<String, Object?>> _deleteEntry(Map<String, Object?> args) async {
    final fixture = _fixture(args);
    final id = args['entryId'] as String;
    await fixture.repository.deleteEntry(id);
    return {
      'fixtureId': fixture.id,
      'deletedEntryId': id,
      'state': await _state(fixture, const {}),
    };
  }

  Future<Map<String, Object?>> _closeFixture(Map<String, Object?> args) async {
    final id = args['fixtureId'] as String;
    final fixture = _fixtures[id];
    if (fixture == null) throw StateError('Unknown or closed fixtureId.');
    await fixture.destroy();
    _fixtures.remove(id);
    return {'fixtureId': id, 'closed': true};
  }

  @override
  Future<void> shutdown() async {
    await (_shutdownFuture ??= _cleanup());
    await super.shutdown();
  }

  Future<void> _cleanup() async {
    _stopping = true;
    await _tail;
    for (final fixture in _fixtures.values.toList()) {
      try {
        await fixture.destroy();
        _fixtures.remove(fixture.id);
      } catch (error) {
        stderr.writeln(
          'Could not clean up temporary fixture ${fixture.id}: $error',
        );
      }
    }
  }
}
