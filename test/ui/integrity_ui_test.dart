import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/integrity_page.dart';
import 'package:cashflow/ui/transaction_integrity_dialogs.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  final today = DateTime(2026, 12, 5);
  final boundary = GlobalKey();
  final closedControllers = <AppController>{};
  Future<AppController> prepare(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    return (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'lantern-integrity-ui-',
      );
      final c = await AppController.open(
        directory: dir.path,
        demo: false,
        now: today,
        vault: TestVault(),
      );
      addTearDown(() async {
        if (!closedControllers.contains(c)) await c.close();
        c.dispose();
        await dir.delete(recursive: true);
      });
      await c.addAccount(
        name: 'Everyday checking',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 100000,
      );
      await c.addEntry(
        accountId: c.accounts.single.id,
        occurredOn: today,
        payee: 'Household purchase',
        category: 'Other',
        kind: FlowKind.expense,
        amountMinor: -12000,
      );
      return c;
    }))!;
  }

  Future<void> withFixture(
    WidgetTester tester,
    Future<void> Function(AppController) action,
  ) async {
    final c = await prepare(tester);
    try {
      await action(c);
    } finally {
      // Complete isolate work while the widget test's fake-async zone is still
      // pumpable. Real-zone tearDown must not await a cached fake-zone future.
      await tester.pumpWidget(const SizedBox.shrink());
      var done = false;
      Object? failure;
      c.close().then(
        (_) => done = true,
        onError: (Object error) {
          failure = error;
          done = true;
        },
      );
      final timer = Stopwatch()..start();
      while (!done) {
        if (timer.elapsed > const Duration(seconds: 15)) {
          throw StateError('Controller cleanup did not finish.');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      closedControllers.add(c);
      if (failure != null) throw failure!;
    }
  }

  Future<void> host(
    WidgetTester tester,
    Future<void> Function(BuildContext) action,
  ) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: lanternTheme(),
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => action(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester, AppController c) async {
    final timer = Stopwatch()..start();
    await tester.pump();
    while (c.loading ||
        c.saving ||
        find.text('Working…').evaluate().isNotEmpty ||
        find.byType(LinearProgressIndicator).evaluate().isNotEmpty ||
        find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
      if (timer.elapsed > const Duration(seconds: 20))
        throw StateError('Integrity workflow did not finish.');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> capture(WidgetTester tester, String name) async =>
      tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('outputs/previews').create(recursive: true);
        await File('outputs/previews/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });

  testWidgets(
    'statement check requires exact match and saves only after review',
    (tester) => withFixture(tester, (c) async {
      await host(tester, (context) => showReconciliationDialog(context, c));
      await settle(tester, c);
      await tester.enterText(
        find.byKey(const ValueKey('statement-opening')),
        '1000.00',
      );
      await tester.enterText(
        find.byKey(const ValueKey('statement-closing')),
        '900.00',
      );
      await tester.tap(find.text('Check balances'));
      await settle(tester, c);
      expect(find.text('Difference: \$20.00'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save verification'),
            )
            .onPressed,
        isNull,
      );
      expect(await tester.runAsync(c.listReconciliations), isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('statement-closing')),
        '880.00',
      );
      await tester.tap(find.text('Check balances'));
      await settle(tester, c);
      expect(find.text('Difference: \$0.00'), findsOneWidget);
      await capture(tester, 'statement-check-390');
      await tester.tap(find.text('Save verification'));
      await settle(tester, c);
      expect(
        (await tester.runAsync(c.listReconciliations))!.single.isCurrent,
        isTrue,
      );
      expect(c.accounts.single.balanceMinor, 88000);
    }),
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'split form preserves parent total and change history can undo it',
    (tester) => withFixture(tester, (c) async {
      final entry = c.entries.single;
      await host(
        tester,
        (context) => showTransactionSplitsDialog(context, c, entry),
      );
      await settle(tester, c);
      await tester.enterText(
        find.byKey(const ValueKey('split-category-0')),
        'Groceries',
      );
      await tester.enterText(
        find.byKey(const ValueKey('split-amount-0')),
        '70.00',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('split-category-1')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('split-category-1')),
        'Household',
      );
      await tester.enterText(
        find.byKey(const ValueKey('split-amount-1')),
        '50.00',
      );
      await tester.pumpAndSettle();
      await capture(tester, 'split-categories-390');
      await tester.tap(find.text('Save split'));
      await settle(tester, c);
      expect(c.accounts.single.balanceMinor, 88000);
      expect(c.report.expenseMinor, 12000);
      expect(
        (await tester.runAsync(() => c.getTransactionSplits(entry.id)))!.splits,
        hasLength(2),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: lanternTheme(),
          home: IntegrityPage(controller: c, initialTab: 2),
        ),
      );
      await settle(tester, c);
      expect(find.textContaining('Set transaction categories'), findsOneWidget);
      final undo = find.widgetWithText(TextButton, 'Undo change');
      await tester.tap(undo.first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Undo change'));
      await settle(tester, c);
      expect(
        (await tester.runAsync(() => c.getTransactionSplits(entry.id)))!.splits,
        isEmpty,
      );
      expect(c.report.expenseMinor, 12000);
    }),
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'transfer candidates require explicit two-sided confirmation',
    (tester) => withFixture(tester, (c) async {
      await tester.runAsync(() async {
        await c.addAccount(
          name: 'Savings',
          institution: '',
          kind: AccountKind.savings,
          openingBalanceMinor: 0,
        );
        final savings = c.accounts.singleWhere((a) => a.name == 'Savings').id;
        await c.addEntry(
          accountId: savings,
          occurredOn: today,
          payee: 'Incoming household transfer',
          category: 'Other',
          kind: FlowKind.income,
          amountMinor: 12000,
        );
      });
      final outgoing = c.entries.singleWhere((e) => e.amountMinor < 0);
      await host(
        tester,
        (context) => showTransferMatchDialog(context, c, outgoing),
      );
      await settle(tester, c);
      expect(c.report.expenseMinor, 12000);
      await tester.tap(find.text('Savings · Incoming household transfer'));
      await settle(tester, c);
      expect(c.report.expenseMinor, 12000);
      await capture(tester, 'transfer-review-390');
      await tester.tap(find.text('Confirm match'));
      await settle(tester, c);
      expect(c.report.expenseMinor, 0);
      expect(c.report.incomeMinor, 0);
      expect(c.netWorth.netMinor, 100000);
    }),
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
