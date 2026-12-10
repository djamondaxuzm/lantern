import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:cashflow/ui/cash_scenario_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

final _asOf = DateTime(2026, 12, 7);
List<Account> _accounts() => [
  const Account(
    id: 'checking',
    name: 'Everyday checking',
    institution: 'Fixture bank',
    kind: AccountKind.checking,
    openingBalanceMinor: 100000,
    balanceMinor: 100000,
  ),
  const Account(
    id: 'savings',
    name: 'Savings',
    institution: 'Fixture bank',
    kind: AccountKind.savings,
    openingBalanceMinor: 500000,
    balanceMinor: 500000,
  ),
  const Account(
    id: 'card',
    name: 'Card borrowing capacity',
    institution: 'Fixture bank',
    kind: AccountKind.creditCard,
    openingBalanceMinor: -100000,
    balanceMinor: -100000,
    availableBalanceMinor: 9999999,
  ),
];
List<ScheduledItem> _plans() => [
  ScheduledItem(
    id: 'rent',
    name: 'Rent',
    accountId: 'checking',
    kind: FlowKind.expense,
    amountMinor: 75000,
    frequency: ScheduleFrequency.monthly,
    firstDueOn: DateTime(2026, 12, 10),
  ),
  ScheduledItem(
    id: 'pay',
    name: 'Paycheck',
    accountId: 'checking',
    kind: FlowKind.income,
    amountMinor: 200000,
    frequency: ScheduleFrequency.monthly,
    firstDueOn: DateTime(2026, 12, 15),
  ),
];
Future<void> openScenario(
  WidgetTester tester, {
  double width = 1280,
  List<Account>? accounts,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: lanternTheme(),
      debugShowCheckedModeBanner: false,
      builder: (_, child) => RepaintBoundary(
        key: const ValueKey('scenario-preview-boundary'),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showCashScenarioDialog(
              context,
              accounts: accounts ?? _accounts(),
              plans: _plans(),
              asOf: _asOf,
            ),
            child: const Text('Open scenario'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open scenario'));
  await tester.pumpAndSettle();
}

Future<void> addChange(
  WidgetTester tester, {
  String label = 'Car repair',
  String amount = '400.00',
  bool inflow = false,
}) async {
  await tester.ensureVisible(find.byKey(const ValueKey('scenario-add')));
  await tester.tap(find.byKey(const ValueKey('scenario-add')));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('scenario-change-label')),
    label,
  );
  await tester.enterText(
    find.byKey(const ValueKey('scenario-change-amount')),
    amount,
  );
  if (inflow) {
    await tester.tap(find.byKey(const ValueKey('scenario-change-direction')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Money in').last);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byKey(const ValueKey('scenario-change-save')));
  await tester.pumpAndSettle();
}

Future<void> capture(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('scenario-preview-boundary')),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final output = File('outputs/previews/$name.png');
      await output.parent.create(recursive: true);
      await output.writeAsBytes(bytes!.buffer.asUint8List());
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
      'temporary scenario fits ${width.toInt()}px and shows reconciled comparisons',
      (tester) async {
        await openScenario(tester, width: width);
        await tester.enterText(
          find.byKey(const ValueKey('scenario-buffer')),
          '500',
        );
        await tester.pumpAndSettle();
        await addChange(tester);
        expect(find.text('Change to ending cash: -\$400.00'), findsOneWidget);
        expect(find.text('Lowest day-end cash: -\$150.00'), findsOneWidget);
        expect(find.text('Largest shortfall: \$650.00'), findsOneWidget);
        expect(find.textContaining('creates a transaction'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture(tester, 'cash-scenario-${width.toInt()}');
        await tester.ensureVisible(
          find.byKey(const ValueKey('scenario-chart')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture(tester, 'cash-scenario-chart-${width.toInt()}');
      },
    );
  }
  testWidgets('editing, refunds, removal and reset stay temporary', (
    tester,
  ) async {
    final accounts = _accounts();
    await openScenario(tester, accounts: accounts);
    await addChange(tester);
    await tester.ensureVisible(find.byTooltip('Edit Car repair'));
    await tester.tap(find.byTooltip('Edit Car repair'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('scenario-change-amount')),
      '250.55',
    );
    await tester.tap(find.byKey(const ValueKey('scenario-change-save')));
    await tester.pumpAndSettle();
    expect(find.text('Change to ending cash: -\$250.55'), findsOneWidget);
    await addChange(
      tester,
      label: 'Returned purchase',
      amount: '50.55',
      inflow: true,
    );
    expect(find.text('Change to ending cash: -\$200.00'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Remove Car repair'));
    await tester.tap(find.byTooltip('Remove Car repair'));
    await tester.pumpAndSettle();
    expect(find.text('Change to ending cash: +\$50.55'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('scenario-reset')));
    await tester.tap(find.byKey(const ValueKey('scenario-reset')));
    await tester.pumpAndSettle();
    expect(find.text('Returned purchase'), findsNothing);
    expect(find.text('Change to ending cash: \$0.00'), findsOneWidget);
    expect(accounts.map((account) => account.balanceMinor), [
      100000,
      500000,
      -100000,
    ]);
    await addChange(tester, label: 'Temporary only');
    await tester.tap(find.byKey(const ValueKey('scenario-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open scenario'));
    await tester.pumpAndSettle();
    expect(find.text('Temporary only'), findsNothing);
    expect(find.text('Change to ending cash: \$0.00'), findsOneWidget);
  });
  testWidgets(
    'account selection excludes credit and debt and applies only that account plans',
    (tester) async {
      await openScenario(tester);
      await tester.tap(find.byKey(const ValueKey('scenario-account')));
      await tester.pumpAndSettle();
      expect(find.text('Card borrowing capacity'), findsNothing);
      await tester.tap(find.text('Savings').last);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Recorded starting cash: \$5,000.00'),
        findsOneWidget,
      );
      expect(find.text('Lowest day-end cash: \$5,000.00'), findsNWidgets(2));
      await addChange(tester, label: 'Vacation', amount: '1000');
      expect(find.text('Change to ending cash: -\$1,000.00'), findsOneWidget);
      expect(find.text('Lowest day-end cash: \$4,000.00'), findsOneWidget);
    },
  );
  testWidgets(
    'invalid buffer hides stale comparisons, and invalid changes do not enter the preview',
    (tester) async {
      await openScenario(tester);
      await tester.enterText(
        find.byKey(const ValueKey('scenario-buffer')),
        '-1',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scenario-error')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('scenario-ending-difference')),
        findsNothing,
      );
      await tester.enterText(find.byKey(const ValueKey('scenario-buffer')), '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scenario-error')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('scenario-add')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('scenario-change-label')),
        'Invalid zero',
      );
      await tester.enterText(
        find.byKey(const ValueKey('scenario-change-amount')),
        '0',
      );
      await tester.tap(find.byKey(const ValueKey('scenario-change-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter an amount above zero.'), findsOneWidget);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(find.text('Invalid zero'), findsNothing);
    },
  );
  testWidgets(
    '180-day horizon and accessible chart day controls work without a new data fetch',
    (tester) async {
      await openScenario(tester);
      await tester.tap(find.text('180 days'));
      await tester.pumpAndSettle();
      expect(find.textContaining('preview ends 06/04/2027'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Next forecast day'));
      await tester.tap(find.byTooltip('Next forecast day'));
      await tester.pumpAndSettle();
      expect(find.text('12/08/2026'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous forecast day'));
      await tester.pumpAndSettle();
      expect(find.text('12/07/2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'chart pointer positions match the labeled daily range at phone width',
    (tester) async {
      await openScenario(tester, width: 390);
      await tester.ensureVisible(find.byKey(const ValueKey('scenario-chart')));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byKey(const ValueKey('scenario-chart')));
      String selectedDate() => tester
          .widget<Text>(find.byKey(const ValueKey('scenario-selected-date')))
          .data!;
      await tester.tapAt(Offset(rect.left + 64, rect.center.dy));
      await tester.pump();
      expect(selectedDate(), '12/07/2026');
      await tester.tapAt(Offset(rect.right - 8, rect.center.dy));
      await tester.pump();
      expect(selectedDate(), '01/05/2027');
      await tester.tapAt(
        Offset(rect.left + 64 + (rect.width - 72) * 14 / 29, rect.center.dy),
      );
      await tester.pump();
      expect(selectedDate(), '12/21/2026');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty liquid-account list has a useful safe state', (
    tester,
  ) async {
    await openScenario(tester, width: 390, accounts: []);
    expect(find.text('Choose a cash account first'), findsOneWidget);
    expect(find.byKey(const ValueKey('scenario-add')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('scenario-close')));
    await tester.pumpAndSettle();
    expect(find.text('Open scenario'), findsOneWidget);
  });
}
