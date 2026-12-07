import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/domain/bank_connection_diagnostics.dart';
import 'package:cashflow/ui/bank_diagnostics_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../banking/bank_diagnostics_fixture.dart';
import 'preview_fonts.dart';

BankConnectionDiagnostics report(String classification) =>
    BankConnectionDiagnostics.fromJson(
      bankDiagnosticsFixture(classification: classification),
      expectedConnectionId: 'item-selected',
    );

Future<void> openDiagnostics(
  WidgetTester tester, {
  Future<BankConnectionDiagnostics> Function()? load,
  Future<void> Function()? select,
  Future<void> Function()? repair,
  String? Function()? errorMessage,
  Size size = const Size(1280, 900),
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: (context, child) => RepaintBoundary(
        key: const ValueKey('diagnostics-preview'),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => BankDiagnosticsDialog(
                bankName: 'Example Credit Union',
                load: load ?? () async => report('LOAN_AVAILABLE'),
                onSelectAccounts: select ?? () async {},
                onRepair: repair ?? () async {},
                errorMessage: errorMessage,
              ),
            ),
            child: const Text('Check accounts'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Check accounts'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> capture(WidgetTester tester, int width) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('diagnostics-preview')),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('outputs/previews/bank-diagnostics-$width.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets(
      'missing loan finding and counts remain readable at ${size.width}',
      (tester) async {
        await openDiagnostics(
          tester,
          size: size,
          load: () async => report('LOAN_NOT_RETURNED'),
        );
        expect(
          find.text('Plaid did not return a loan account'),
          findsOneWidget,
        );
        expect(find.text('Accounts returned by Plaid: 1'), findsOneWidget);
        expect(find.text('Loan accounts returned: 0'), findsOneWidget);
        expect(
          find.textContaining('That does not prove the loan is unsupported'),
          findsOneWidget,
        );
        expect(
          find.textContaining('not the freshness of a bank or loan balance'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Last successful Plaid transaction update:'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('select-diagnostic-accounts')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('repair-diagnostic-connection')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('bank-diagnostic-support-report')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await capture(tester, size.width.toInt());
      },
    );
  }

  for (final classification in [
    'LOAN_AVAILABLE',
    'LOAN_FILTERED',
    'NO_ACCOUNTS',
    'CONNECTION_NEEDS_REPAIR',
    'CONNECTION_ERROR',
    'DIAGNOSTICS_INCOMPLETE',
  ]) {
    testWidgets('diagnostic action matches verified $classification finding', (
      tester,
    ) async {
      var selected = 0;
      var repaired = 0;
      await openDiagnostics(
        tester,
        load: () async => report(classification),
        select: () async => selected++,
        repair: () async => repaired++,
      );
      final selectAction = find.byKey(
        const ValueKey('select-diagnostic-accounts'),
      );
      final repairAction = find.byKey(
        const ValueKey('repair-diagnostic-connection'),
      );
      if (classification == 'LOAN_AVAILABLE') {
        expect(find.textContaining('may already be imported'), findsOneWidget);
        expect(repairAction, findsNothing);
        await tester.tap(selectAction);
        await tester.pumpAndSettle();
        expect(selected, 1);
        expect(repaired, 0);
        expect(find.byType(BankDiagnosticsDialog), findsNothing);
      } else if (classification == 'NO_ACCOUNTS' ||
          classification == 'CONNECTION_NEEDS_REPAIR') {
        expect(selectAction, findsNothing);
        await tester.tap(repairAction);
        await tester.pumpAndSettle();
        expect(repaired, 1);
        expect(selected, 0);
        expect(find.byType(BankDiagnosticsDialog), findsNothing);
      } else {
        expect(selectAction, findsNothing);
        expect(repairAction, findsNothing);
        if (classification == 'LOAN_FILTERED') {
          expect(
            find.textContaining('Plaid did not provide a usable balance'),
            findsOneWidget,
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('unavailable counts do not become zero or usable accounts', (
    tester,
  ) async {
    final json = bankDiagnosticsFixture(
      classification: 'DIAGNOSTICS_INCOMPLETE',
    );
    final accounts = json['accounts'] as Map<String, dynamic>;
    accounts['status'] = 'error';
    accounts['errorCode'] = 'INSTITUTION_DOWN';
    for (final key in [
      'totalCount',
      'loanCount',
      'supportedCount',
      'supportedLoanCount',
    ]) {
      accounts[key] = null;
    }
    accounts['groups'] = <Map<String, dynamic>>[];
    await openDiagnostics(
      tester,
      load: () async => BankConnectionDiagnostics.fromJson(
        json,
        expectedConnectionId: 'item-selected',
      ),
    );
    expect(
      find.text('Accounts returned by Plaid: Unavailable'),
      findsOneWidget,
    );
    expect(find.text('Loan accounts returned: Unavailable'), findsOneWidget);
    expect(find.text('Accounts returned by Plaid: 0'), findsNothing);
    expect(
      find.text('Last successful Plaid transaction update: not provided.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('select-diagnostic-accounts')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'support metadata stays collapsed and copies only after user action',
    (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final result = report('LOAN_AVAILABLE');
      await openDiagnostics(tester, load: () async => result);
      expect(copied, isEmpty);
      expect(
        find.byKey(const ValueKey('bank-diagnostic-support-report')),
        findsNothing,
      );
      final toggle = find.byKey(
        const ValueKey('toggle-bank-diagnostic-details'),
      );
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('bank-diagnostic-support-report')),
        findsOneWidget,
      );
      expect(copied, isEmpty);
      await tester.tap(
        find.byKey(const ValueKey('copy-bank-diagnostic-report')),
      );
      await tester.pumpAndSettle();
      expect(copied, [result.supportReport]);
      expect(
        copied.single,
        contains('Accounts request ID: accounts-request-123'),
      );
      expect(
        copied.single,
        contains('Consented data scopes: account_balance_info, transactions'),
      );
      expect(copied.single, isNot(contains('access_token')));
      expect(copied.single, isNot(contains('Example Credit Union')));
      expect(find.text('Support report copied.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed check hides raw errors and can retry safely', (
    tester,
  ) async {
    var calls = 0;
    await openDiagnostics(
      tester,
      load: () async {
        if (++calls == 1) throw StateError('synthetic-private-token');
        return report('LOAN_AVAILABLE');
      },
    );
    expect(find.textContaining('synthetic-private-token'), findsNothing);
    expect(
      find.textContaining('Your saved accounts and transactions are unchanged'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('copy-bank-diagnostic-report')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('select-diagnostic-accounts')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('retry-bank-diagnostics')));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Loan accounts are available'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry clears stale results and closing during load is safe', (
    tester,
  ) async {
    final pending = Completer<BankConnectionDiagnostics>();
    var calls = 0;
    await openDiagnostics(
      tester,
      load: () async {
        if (++calls == 1) return report('LOAN_AVAILABLE');
        return pending.future;
      },
    );
    await tester.tap(find.byKey(const ValueKey('retry-bank-diagnostics')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls, 2);
    expect(
      find.byKey(const ValueKey('select-diagnostic-accounts')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('copy-bank-diagnostic-report')),
      findsNothing,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const ValueKey('retry-bank-diagnostics')),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('close-bank-diagnostics')));
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete(report('LOAN_NOT_RETURNED'));
    await tester.pumpAndSettle();
    expect(find.byType(BankDiagnosticsDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
