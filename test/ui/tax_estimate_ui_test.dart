import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/tax_models.dart';
import 'package:cashflow/ui/tax_estimate_page.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

const _seed = TaxProfile(year: 2026, federalPaidMinor: 1000000);

Future<AppController> fixture(
  WidgetTester tester, {
  TaxProfile profile = _seed,
  int currentYear = 2026,
}) async {
  return (await tester.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('lantern-tax-ui-');
    final c = await AppController.open(
      directory: dir.path,
      demo: false,
      now: DateTime(currentYear, 12, 9),
      vault: TestVault(),
    );
    addTearDown(() async {
      await c.close();
      c.dispose();
      await dir.delete(recursive: true);
    });
    await c.addAccount(
      name: 'Checking fixture',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    await c.addEntry(
      accountId: c.accounts.single.id,
      occurredOn: DateTime(2026, 10, 1),
      payee: 'Income fixture',
      category: 'Business income',
      kind: FlowKind.income,
      amountMinor: 6000000,
    );
    await c.saveTaxProfile(profile);
    return c;
  }))!;
}

Future<GlobalKey> open(
  WidgetTester tester,
  AppController c, {
  double width = 1280,
  bool route = false,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        theme: lanternTheme(),
        debugShowCheckedModeBanner: false,
        home: route
            ? Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => TaxEstimatePage(controller: c),
                      ),
                    ),
                    child: const Text('Open taxes'),
                  ),
                ),
              )
            : TaxEstimatePage(controller: c),
      ),
    ),
  );
  if (route) {
    await tester.tap(find.text('Open taxes'));
  }
  await settle(tester, c);
  return key;
}

Future<void> settle(WidgetTester tester, AppController c) async {
  final timer = Stopwatch()..start();
  var quietFrames = 0;
  // A pushed route can start its repository reads on a later frame. Keep
  // real isolate I/O moving while pumping route/loading frames; a single
  // initial loading check followed by fake-time settling can deadlock.
  while (quietFrames < 3) {
    if (timer.elapsed > const Duration(seconds: 20)) {
      throw StateError('Tax screen did not finish loading within 20 seconds.');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final busy =
        c.loading ||
        c.saving ||
        find.byType(CircularProgressIndicator).evaluate().isNotEmpty ||
        find.text('Refreshing recorded income...').evaluate().isNotEmpty;
    quietFrames = busy ? 0 : quietFrames + 1;
  }
  await tester.pumpAndSettle(
    const Duration(milliseconds: 100),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 3),
  );
}

Future<void> tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String key, String value) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
  await tester.pumpAndSettle();
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('outputs/previews/' + name + '.png');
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

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'annual taxes fit ' +
          width.toInt().toString() +
          'px and keep state bill separate from federal overpayment',
      (tester) async {
        final c = await fixture(tester);
        final boundary = await open(tester, c, width: width);
        expect(find.text('Your 2026 tax estimate'), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('tax-owed'))).data,
          r'$1,731.08',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('tax-overpayment')))
              .data,
          r'$4,980.00',
        );
        expect(find.text('Estimated still owed: \$1,731.08'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture(
          tester,
          boundary,
          'tax-estimate-v061-' + width.toInt().toString(),
        );
        await tester.ensureVisible(find.text('Your 2026 tax estimate'));
        await tester.pumpAndSettle();
        await capture(
          tester,
          boundary,
          'tax-estimate-results-v061-' + width.toInt().toString(),
        );
        await tap(tester, 'tax-self-employment');
        expect(find.byKey(const ValueKey('tax-profit')), findsNothing);
        expect(
          tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
          r'$8,477.73',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('tax-self-employment')),
        );
        await tester.pumpAndSettle();
        await capture(tester, boundary, 'tax-auto-' + width.toInt().toString());
        await tester.ensureVisible(find.text('Your 2026 tax estimate'));
        await tester.pumpAndSettle();
        await capture(
          tester,
          boundary,
          'tax-auto-results-' + width.toInt().toString(),
        );
        expect(tester.takeException(), isNull);
        await tap(tester, 'tax-self-employment');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'tax inputs save, reopen, reset only this year and preserve ledger',
    (tester) async {
      final c = await fixture(tester);
      await tester.runAsync(
        () => c.saveTaxProfile(
          const TaxProfile(year: 2025, federalPaidMinor: 12300),
        ),
      );
      final before = c.accounts.single.balanceMinor;
      await open(tester, c);
      await enter(tester, 'tax-additional', '5000.50');
      await tap(tester, 'tax-save');
      await settle(tester, c);
      final saved = await tester.runAsync(() => c.getTaxProfile(2026));
      expect(saved!.additionalIncomeMinor, 500050);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, c);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('tax-additional')))
            .controller!
            .text,
        '5000.50',
      );
      await tap(tester, 'tax-reset');
      await tester.tap(find.text('Reset this year').last);
      await settle(tester, c);
      expect(await tester.runAsync(() => c.getTaxProfile(2026)), isNull);
      expect(
        (await tester.runAsync(() => c.getTaxProfile(2025)))!.federalPaidMinor,
        12300,
      );
      expect(c.accounts.single.balanceMinor, before);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cancel year change keeps displayed year and unsaved edits aligned',
    (tester) async {
      final c = await fixture(tester);
      await open(tester, c);
      await enter(tester, 'tax-additional', '123.45');
      final years = find.byType(DropdownButtonFormField<int>);
      await tester.ensureVisible(years);
      await tester.tap(years);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2025').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(tester.state<FormFieldState<int>>(years).value, 2026);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('tax-additional')))
            .controller!
            .text,
        '123.45',
      );
      expect(find.text('Your 2026 tax estimate'), findsOneWidget);
      await tester.ensureVisible(years);
      await tester.pumpAndSettle();
      await tester.tap(years);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2025').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard edits'));
      await settle(tester, c);
      expect(tester.state<FormFieldState<int>>(years).value, 2025);
      expect(find.text('Your 2025 tax estimate'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'invalid hidden inputs do not block standard deductions or disabled self-employment',
    (tester) async {
      final c = await fixture(tester);
      await open(tester, c);
      await tap(tester, 'tax-standard-federal');
      await enter(tester, 'tax-federal-deductions', 'bad value');
      expect(find.byKey(const ValueKey('tax-total')), findsNothing);
      await tap(tester, 'tax-standard-federal');
      expect(find.byKey(const ValueKey('tax-total')), findsOneWidget);
      await tap(tester, 'tax-self-employment');
      await tap(tester, 'tax-se-mode-true');
      await tester.tap(find.text('Enter business portion / mixed income').last);
      await tester.pumpAndSettle();
      await enter(tester, 'tax-profit', 'bad value');
      expect(find.byKey(const ValueKey('tax-total')), findsNothing);
      await tap(tester, 'tax-se-mode-false');
      await tester.tap(find.text('Use my income automatically').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tax-total')), findsOneWidget);
      await enter(tester, 'tax-business-expenses', 'bad value');
      expect(find.byKey(const ValueKey('tax-total')), findsNothing);
      await tap(tester, 'tax-self-employment');
      expect(find.byKey(const ValueKey('tax-total')), findsOneWidget);
      await enter(tester, 'tax-additional', 'bad value');
      await tap(tester, 'tax-income-mode-true');
      await tester.tap(find.text('Enter annual income manually').last);
      await tester.pumpAndSettle();
      await enter(tester, 'tax-annual', '60000');
      expect(find.byKey(const ValueKey('tax-total')), findsOneWidget);
      await tap(tester, 'tax-save');
      await settle(tester, c);
      expect(
        (await tester.runAsync(() => c.getTaxProfile(2026)))!.useRecordedIncome,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'unsupported state remains incomplete until manual tax is entered',
    (tester) async {
      final c = await fixture(
        tester,
        profile: const TaxProfile(year: 2026, stateCode: 'NY'),
      );
      await open(tester, c);
      expect(
        find.text('Federal estimate - state amount needed'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('tax-owed')), findsNothing);
      await enter(tester, 'tax-manual-state', '3000');
      expect(find.text('Your 2026 tax estimate'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tax-state-balance')))
            .data,
        r'Estimated still owed: $3,000.00',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'bank refresh updates included income while preserving draft inputs',
    (tester) async {
      final c = await fixture(tester);
      await open(tester, c);
      await enter(tester, 'tax-additional', '456.78');
      await tester.runAsync(
        () => c.addEntry(
          accountId: c.accounts.single.id,
          occurredOn: DateTime(2026, 12, 8),
          payee: 'More income',
          category: 'Business income',
          kind: FlowKind.income,
          amountMinor: 100000,
        ),
      );
      await settle(tester, c);
      expect(find.text(r'$61,000.00 recorded in 2026'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('tax-additional')))
            .controller!
            .text,
        '456.78',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'automatic self-employment uses income, expenses and live refresh without reentry',
    (tester) async {
      final c = await fixture(tester);
      await open(tester, c);
      await tap(tester, 'tax-self-employment');
      expect(find.byKey(const ValueKey('tax-profit')), findsNothing);
      expect(find.byKey(const ValueKey('tax-ss-wages')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-profit'))).data,
        r'$60,000.00',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$8,477.73',
      );
      await enter(tester, 'tax-business-expenses', '5000');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-profit'))).data,
        r'$55,000.00',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$7,771.25',
      );
      await tester.runAsync(
        () => c.addEntry(
          accountId: c.accounts.single.id,
          occurredOn: DateTime(2026, 12, 8),
          payee: 'Additional business income',
          category: 'Business income',
          kind: FlowKind.income,
          amountMinor: 500000,
        ),
      );
      await settle(tester, c);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-profit'))).data,
        r'$60,000.00',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$8,477.73',
      );
      await tap(tester, 'tax-save');
      await settle(tester, c);
      final saved = (await tester.runAsync(() => c.getTaxProfile(2026)))!;
      expect(saved.includeSelfEmployment, isTrue);
      expect(saved.useIncomeForSelfEmployment, isTrue);
      expect(saved.selfEmploymentExpensesMinor, 500000);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, c);
      expect(find.byKey(const ValueKey('tax-profit')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$8,477.73',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'manual business portion remains intact when saving automatic mode',
    (tester) async {
      final c = await fixture(
        tester,
        profile: const TaxProfile(
          year: 2026,
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          selfEmploymentProfitMinor: 1000000,
        ),
      );
      await open(tester, c);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-profit'))).data,
        r'$10,000.00',
      );
      await enter(tester, 'tax-profit', '20000');
      await tap(tester, 'tax-se-mode-false');
      await tester.tap(find.text('Use my income automatically').last);
      await tester.pumpAndSettle();
      await tap(tester, 'tax-save');
      await settle(tester, c);
      final saved = (await tester.runAsync(() => c.getTaxProfile(2026)))!;
      expect(saved.useIncomeForSelfEmployment, isTrue);
      expect(saved.selfEmploymentProfitMinor, 2000000);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, c);
      await tap(tester, 'tax-se-mode-true');
      await tester.tap(find.text('Enter business portion / mixed income').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-profit'))).data,
        r'$20,000.00',
      );
      await tap(tester, 'tax-save');
      await settle(tester, c);
      expect(
        (await tester.runAsync(() => c.getTaxProfile(2026)))!
            .useIncomeForSelfEmployment,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'manual zero-profit profile explains zero tax and offers automatic income',
    (tester) async {
      final c = await fixture(
        tester,
        profile: const TaxProfile(
          year: 2026,
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
        ),
      );
      await open(tester, c);
      expect(find.byKey(const ValueKey('tax-se-manual-zero')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$0.00',
      );
      await tap(tester, 'tax-se-use-income');
      expect(find.byKey(const ValueKey('tax-se-manual-zero')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tax-se-tax'))).data,
        r'$8,477.73',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'back navigation protects unsaved edits and discard closes the page',
    (tester) async {
      final c = await fixture(tester);
      await open(tester, c, route: true);
      await enter(tester, 'tax-additional', '500');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved tax inputs?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.byType(TaxEstimatePage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard edits'));
      await tester.pumpAndSettle();
      expect(find.byType(TaxEstimatePage), findsNothing);
      expect(find.text('Open taxes'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'future current year clearly identifies selected older rule year',
    (tester) async {
      final c = await fixture(tester, currentYear: 2027);
      await open(tester, c);
      expect(
        find.textContaining('not a current-year estimate'),
        findsOneWidget,
      );
      expect(
        tester
            .state<FormFieldState<int>>(
              find.byType(DropdownButtonFormField<int>),
            )
            .value,
        2026,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
