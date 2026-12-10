import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'package:cashflow/domain/bank_connection_review.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/bank_connections_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

BankConnectionReview connection({
  String id = 'old',
  bool excluded = false,
  bool enabled = true,
  bool authorizationPresent = true,
  bool synced = true,
  String? error,
  List<String> duplicates = const ['new'],
  bool currentAccounts = false,
}) => BankConnectionReview(
  id: id,
  institution: 'Monterey Credit Union',
  enabled: enabled,
  authorizationPresent: authorizationPresent,
  excluded: excluded,
  duplicateConnectionIds: duplicates,
  error: error,
  lastSuccessAt: synced ? DateTime(2026, 12, 6) : null,
  savedAccounts: [
    BankSavedAccount(
      id: 'savings',
      name: 'Savings',
      balanceMinor: 2500,
      transactionCount: id == 'old' ? 18 : 2,
    ),
    if (id == 'new')
      const BankSavedAccount(
        id: 'loan',
        name: 'Auto loan',
        balanceMinor: -1000000,
        transactionCount: 0,
      ),
  ],
  accounts: currentAccounts
      ? [
          BankAccountSnapshot(
            id: 'savings',
            providerConnectionId: id,
            name: 'Savings',
            institution: 'Monterey Credit Union',
            currency: 'USD',
            kind: AccountKind.savings,
            balanceMinor: 2500,
            balanceAt: DateTime(2026, 12, 6),
            transactions: const [],
          ),
          BankAccountSnapshot(
            id: 'loan',
            providerConnectionId: id,
            name: 'Auto loan',
            institution: 'Monterey Credit Union',
            currency: 'USD',
            kind: AccountKind.liability,
            balanceMinor: -1000000,
            balanceAt: DateTime(2026, 12, 6),
            transactions: const [],
            supportsTransactions: false,
          ),
        ]
      : const [],
);

Future<void> openDialog(
  WidgetTester tester, {
  required Future<List<BankConnectionReview>> Function() load,
  Future<void> Function(String, String)? exclude,
  Future<void> Function(String)? restore,
  Future<void> Function(String)? repair,
  Future<void> Function(String)? disconnect,
  Future<void> Function(String)? diagnose,
  String? Function()? errorMessage,
  Future<void> Function(String, String)? replace,
  Size size = const Size(1280, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: (context, child) => RepaintBoundary(
        key: const ValueKey('bank-management-preview'),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => BankConnectionsDialog(
                load: load,
                excludeDuplicate: exclude ?? (_, _) async {},
                restore: restore ?? (_) async {},
                repair: repair ?? (_) async {},
                replace: replace,
                disconnect: disconnect,
                diagnose: diagnose,
                errorMessage: errorMessage,
              ),
            ),
            child: const Text('Manage'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Manage'));
  await tester.pumpAndSettle();
}

Future<void> tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> chooseKeeper(WidgetTester tester) async {
  await tapKey(tester, 'duplicate-keeper');
  await tester.tap(find.text('Monterey Credit Union · Connection 2').last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets(
      'management shows debt and saved history at width ${size.width}',
      (tester) async {
        await openDialog(
          tester,
          size: size,
          load: () async => [
            connection(id: 'new', currentAccounts: true),
            connection(error: 'Bank access needs attention.'),
          ],
        );
        expect(find.text(r'-$10,000.00'), findsOneWidget);
        expect(find.text(r'$25.00'), findsWidgets);
        expect(
          find.text('2 saved accounts · 2 saved transactions'),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.text('Saved balance · 18 saved transactions'),
          180,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('bank-management-list')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          find.text('Saved balance · 18 saved transactions'),
          findsOneWidget,
        );
        await tester.ensureVisible(find.text('Bank access needs attention.'));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets(
      'disconnect names only the selected bank and keeps saved data at ${size.width}',
      (tester) async {
        var connected = true;
        final calls = <String>[];
        await openDialog(
          tester,
          size: size,
          load: () async => [
            connection(enabled: connected, authorizationPresent: connected),
            connection(id: 'new', duplicates: const ['old']),
          ],
          disconnect: (id) async {
            calls.add(id);
            connected = false;
          },
        );
        await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('bank-management-preview')),
          );
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'outputs/previews/bank-disconnect-${size.width.toInt()}.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        await tapKey(tester, 'disconnect-bank-old');
        final confirmation = find.ancestor(
          of: find.byKey(const ValueKey('confirm-disconnect-bank')),
          matching: find.byType(AlertDialog),
        );
        expect(
          find.descendant(
            of: confirmation,
            matching: find.text('Monterey Credit Union · Connection 1'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Saved balances still count'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Other linked banks stay connected'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        await tapKey(tester, 'disconnect-bank-old');
        await tapKey(tester, 'confirm-disconnect-bank');
        expect(calls, ['old']);
        expect(find.text('Disconnected · Saved data kept'), findsOneWidget);
        expect(
          find.text('Saved balance · 18 saved transactions'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('disconnect-bank-old')), findsNothing);
        expect(find.byKey(const ValueKey('repair-bank-old')), findsNothing);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('disconnect-bank-new')),
          180,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('bank-management-list')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('disconnect-bank-new')),
              )
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'disconnect preserves an excluded bank and restoration does not reconnect',
    (tester) async {
      var connected = true;
      await openDialog(
        tester,
        load: () async => [
          connection(
            excluded: true,
            enabled: false,
            authorizationPresent: connected,
          ),
        ],
        disconnect: (_) async => connected = false,
      );
      await tapKey(tester, 'disconnect-bank-old');
      expect(
        find.textContaining('remain excluded from your totals'),
        findsOneWidget,
      );
      expect(find.textContaining('Saved balances still count'), findsNothing);
      await tapKey(tester, 'confirm-disconnect-bank');
      expect(
        find.text('Disconnected · Saved data excluded from totals'),
        findsOneWidget,
      );
      await tapKey(tester, 'restore-bank-old');
      expect(
        find.textContaining('This does not reconnect the bank'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disconnect locks actions while saving and cannot submit twice', (
    tester,
  ) async {
    final pending = Completer<void>();
    final calls = <String>[];
    var connected = true;
    await openDialog(
      tester,
      load: () async => [
        connection(enabled: connected, authorizationPresent: connected),
      ],
      disconnect: (id) async {
        calls.add(id);
        await pending.future;
        connected = false;
      },
    );
    await tapKey(tester, 'disconnect-bank-old');
    await tester.tap(find.byKey(const ValueKey('confirm-disconnect-bank')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, ['old']);
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const ValueKey('disconnect-bank-old')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Close'))
          .onPressed,
      isNull,
    );
    pending.complete();
    await tester.pumpAndSettle();
    expect(calls, ['old']);
    expect(find.text('Disconnected · Saved data kept'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disconnect failures are safe and offer refresh then retry', (
    tester,
  ) async {
    var calls = 0;
    await openDialog(
      tester,
      load: () async => [connection(enabled: calls == 0)],
      disconnect: (_) async {
        calls++;
        throw StateError('synthetic-private-token');
      },
      errorMessage: () => 'Bank access removal was not confirmed. Updates are paused. Retry Disconnect bank.',
    );
    await tapKey(tester, 'disconnect-bank-old');
    await tapKey(tester, 'confirm-disconnect-bank');
    expect(find.textContaining('Updates are paused. Retry'), findsOneWidget);
    expect(find.textContaining('synthetic-private-token'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const ValueKey('disconnect-bank-old')),
          )
          .onPressed,
      isNull,
    );
    await tapKey(tester, 'refresh-bank-connections');
    expect(
      find.text('Updates paused · Bank access still linked'),
      findsOneWidget,
    );
    await tapKey(tester, 'disconnect-bank-old');
    await tapKey(tester, 'confirm-disconnect-bank');
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'stale enabled links can be disconnected without offering provider repair',
    (tester) async {
      final calls = <String>[];
      await openDialog(
        tester,
        load: () async => [connection(authorizationPresent: false)],
        disconnect: (id) async => calls.add(id),
        diagnose: (_) async {},
      );
      expect(find.byKey(const ValueKey('repair-bank-old')), findsNothing);
      expect(find.byKey(const ValueKey('diagnose-bank-old')), findsNothing);
      await tapKey(tester, 'disconnect-bank-old');
      await tapKey(tester, 'confirm-disconnect-bank');
      expect(calls, ['old']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'missing-account check closes management and identifies only the selected link',
    (tester) async {
      String? diagnosed;
      await openDialog(
        tester,
        load: () async => [connection()],
        diagnose: (id) async => diagnosed = id,
      );
      await tapKey(tester, 'diagnose-bank-old');
      expect(diagnosed, 'old');
      expect(find.byType(BankConnectionsDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('excluding requires explicit keeper selection and confirmation', (
    tester,
  ) async {
    var excluded = false;
    final calls = <List<String>>[];
    await openDialog(
      tester,
      size: const Size(390, 844),
      load: () async => [
        connection(excluded: excluded),
        connection(id: 'new', duplicates: const ['old']),
      ],
      exclude: (duplicate, keeper) async {
        calls.add([duplicate, keeper]);
        excluded = true;
      },
    );
    await tapKey(tester, 'exclude-bank-old');
    final confirm = find.byKey(const ValueKey('confirm-exclude-bank'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(calls, isEmpty);
    expect(
      find.textContaining('Saved history and bank authorization are kept'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tapKey(tester, 'exclude-bank-old');
    await chooseKeeper(tester);
    expect(find.text('Keep in totals'), findsOneWidget);
    expect(
      find.textContaining('Accounts and history are not moved'),
      findsOneWidget,
    );
    await tapKey(tester, 'confirm-exclude-bank');
    expect(calls, [
      ['old', 'new'],
    ]);
    expect(find.text('Excluded from totals · Updates paused'), findsOneWidget);
    expect(find.byKey(const ValueKey('restore-bank-old')), findsOneWidget);
    expect(find.byKey(const ValueKey('repair-bank-old')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('restoration is confirmed and can be cancelled', (tester) async {
    var excluded = true;
    var calls = 0;
    await openDialog(
      tester,
      load: () async => [connection(excluded: excluded)],
      restore: (id) async {
        expect(id, 'old');
        calls++;
        excluded = false;
      },
    );
    await tapKey(tester, 'restore-bank-old');
    expect(
      find.textContaining('may count the same money twice'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tapKey(tester, 'restore-bank-old');
    await tapKey(tester, 'confirm-restore-bank');
    expect(calls, 1);
    expect(find.byKey(const ValueKey('restore-bank-old')), findsNothing);
    expect(find.text('Included · Updates enabled'), findsOneWidget);
  });

  testWidgets('failed loads can retry and do not expose exception contents', (
    tester,
  ) async {
    var failLoad = true;
    await openDialog(
      tester,
      load: () async {
        if (failLoad) throw StateError('synthetic-private-token');
        return [];
      },
    );
    expect(
      find.textContaining('Could not load bank connection details'),
      findsOneWidget,
    );
    expect(find.textContaining('synthetic-private-token'), findsNothing);
    failLoad = false;
    await tapKey(tester, 'refresh-bank-connections');
    expect(find.text('No saved bank connections.'), findsOneWidget);
    expect(find.byKey(const ValueKey('bank-management-error')), findsNothing);
  });

  testWidgets(
    'failed mutation preserves list and blocks actions until refresh',
    (tester) async {
      await openDialog(
        tester,
        load: () async => [
          connection(),
          connection(id: 'new', duplicates: const ['old']),
        ],
        exclude: (_, _) async => throw StateError('synthetic-private-token'),
      );
      await tapKey(tester, 'exclude-bank-old');
      await chooseKeeper(tester);
      await tapKey(tester, 'confirm-exclude-bank');
      expect(
        find.textContaining('Could not change this connection'),
        findsOneWidget,
      );
      expect(find.textContaining('synthetic-private-token'), findsNothing);
      expect(
        tester
            .widget<TextButton>(find.byKey(const ValueKey('exclude-bank-old')))
            .onPressed,
        isNull,
      );
      await tapKey(tester, 'refresh-bank-connections');
      expect(
        tester
            .widget<TextButton>(find.byKey(const ValueKey('exclude-bank-old')))
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets(
    'successful mutation plus failed reload is not reported as failure',
    (tester) async {
      var saved = false;
      var loadFails = false;
      await openDialog(
        tester,
        load: () async {
          if (loadFails) throw StateError('synthetic refresh failure');
          return [
            connection(excluded: saved),
            connection(id: 'new', duplicates: const ['old']),
          ];
        },
        exclude: (_, _) async {
          saved = true;
          loadFails = true;
        },
      );
      await tapKey(tester, 'exclude-bank-old');
      await chooseKeeper(tester);
      await tapKey(tester, 'confirm-exclude-bank');
      expect(saved, isTrue);
      expect(find.textContaining('Your change was saved'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(const ValueKey('exclude-bank-old')))
            .onPressed,
        isNull,
      );
      loadFails = false;
      await tapKey(tester, 'refresh-bank-connections');
      expect(
        find.text('Excluded from totals · Updates paused'),
        findsOneWidget,
      );
    },
  );

  testWidgets('repair closes management and forwards the existing connection', (
    tester,
  ) async {
    String? repairedId;
    await openDialog(
      tester,
      load: () async => [connection()],
      repair: (id) async => repairedId = id,
    );
    await tapKey(tester, 'repair-bank-old');
    expect(repairedId, 'old');
    expect(find.byType(BankConnectionsDialog), findsNothing);
  });

  testWidgets('unsynced or excluded peers cannot be chosen as a keeper', (
    tester,
  ) async {
    await openDialog(
      tester,
      load: () async => [
        connection(duplicates: const ['new', 'excluded', 'paused']),
        connection(id: 'new', synced: false, duplicates: const []),
        connection(id: 'excluded', excluded: true, duplicates: const []),
        connection(id: 'paused', enabled: false, duplicates: const []),
      ],
    );
    expect(find.byKey(const ValueKey('exclude-bank-old')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing while an initial load is pending is safe', (
    tester,
  ) async {
    final pending = Completer<List<BankConnectionReview>>();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => BankConnectionsDialog(
                  load: () => pending.future,
                  excludeDuplicate: (_, _) async {},
                  restore: (_) async {},
                  repair: (_) async {},
                ),
              ),
              child: const Text('Manage'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Manage'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Close'));
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete([connection()]);
    await tester.pumpAndSettle();
    expect(find.byType(BankConnectionsDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final disconnected in [false, true]) {
    testWidgets(
      'replacement review requires a choice with disconnected=$disconnected',
      (tester) async {
        final calls = <List<String>>[];
        await openDialog(
          tester,
          size: const Size(390, 844),
          load: () async => [
            connection(
              error: 'The old authorization is no longer valid.',
              enabled: !disconnected,
              authorizationPresent: !disconnected,
            ),
            BankConnectionReview(
              id: 'new',
              authorizationPresent: true,
              institution: 'Monterey Credit Union',
              accounts: connection(id: 'new', currentAccounts: true).accounts,
              duplicateConnectionIds: const ['old'],
            ),
          ],
          replace: (oldId, newId) async => calls.add([oldId, newId]),
        );
        await tapKey(tester, 'replace-bank-old');
        final confirm = find.byKey(
          const ValueKey('confirm-bank-replacement-review'),
        );
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        expect(
          find.textContaining('History is not merged or moved'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        await tapKey(tester, 'replace-bank-old');
        await tapKey(tester, 'bank-replacement-choice');
        await tester.tap(
          find.text('Monterey Credit Union · Connection 2').last,
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'confirm-bank-replacement-review');
        expect(calls, [
          ['old', 'new'],
        ]);
        expect(find.byType(BankConnectionsDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
