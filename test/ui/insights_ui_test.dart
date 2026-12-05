import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/insights_page.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  final closedControllers = <AppController>{};
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'insights comparison, evidence and reviewed planning fit ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final c = (await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp(
            'lantern-insight-ui-',
          );
          final c = await AppController.open(
            directory: dir.path,
            demo: false,
            now: DateTime(2026, 12, 5),
            vault: TestVault(),
          );
          addTearDown(() async {
            if (!closedControllers.contains(c)) await c.close();
            c.dispose();
            await dir.delete(recursive: true);
          });
          await c.addAccount(
            name: 'Daily checking',
            institution: '',
            kind: AccountKind.checking,
            openingBalanceMinor: 100000,
          );
          for (final month in [9, 10, 11]) {
            await c.addEntry(
              accountId: c.accounts.single.id,
              occurredOn: DateTime(2026, month, 5),
              payee: 'Music membership',
              category: 'Subscriptions',
              kind: FlowKind.expense,
              amountMinor: month == 11 ? -1499 : -1299,
            );
          }
          await c.addEntry(
            accountId: c.accounts.single.id,
            occurredOn: DateTime(2026, 12, 1),
            payee: 'Local market',
            category: 'Groceries',
            kind: FlowKind.expense,
            amountMinor: -1234,
          );
          return c;
        }))!;
        try {
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: lanternTheme(),
                debugShowCheckedModeBanner: false,
                home: InsightsPage(controller: c),
              ),
            ),
          );
          await settleInsights(tester, c);
          expect(find.text('Recorded net worth'), findsOneWidget);
          expect(
            find.text('Compared with the previous period'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await capture(tester, boundary, 'insights-${width.toInt()}.png');
          final button = find.text('Review evidence');
          await tester.ensureVisible(button.first);
          await tester.pumpAndSettle();
          await capture(
            tester,
            boundary,
            'insights-recurring-${width.toInt()}.png',
          );
          expect(c.scheduledItems, isEmpty);
          final originalBalance = c.accounts.single.balanceMinor;
          await tester.tap(button.first);
          await tester.pumpAndSettle();
          expect(find.text('Suggested next date: 12/05/2026'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await capture(
            tester,
            boundary,
            'insights-evidence-${width.toInt()}.png',
          );
          await tester.tap(find.text('Review a new plan'));
          await tester.pumpAndSettle();
          expect(find.text('Add recurring plan'), findsOneWidget);
          expect(
            c.scheduledItems,
            isEmpty,
            reason: 'Opening review must not create a plan',
          );
          await tester.tap(find.byKey(const ValueKey('save-plan')));
          await settleInsights(tester, c);
          expect(c.scheduledItems, hasLength(1));
          expect(c.scheduledItems.single.amountMinor, 1499);
          expect(
            c.accounts.single.balanceMinor,
            originalBalance,
            reason: 'Planning must never create ledger entries',
          );
          await tester.ensureVisible(find.text('Review evidence').first);
          await tester.tap(find.text('Review evidence').first);
          await tester.pumpAndSettle();
          expect(
            find.text('Review a new plan'),
            findsNothing,
            reason: 'The reviewed plan is not suggested as a duplicate',
          );
          await tester.tap(find.text('Close').last);
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Groceries'));
          await tester.tap(find.text('Groceries'));
          await settleInsights(tester, c);
          expect(find.text('Local market'), findsWidgets);
          expect(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('-\$12.34'),
            ),
            findsOneWidget,
          );
          await capture(
            tester,
            boundary,
            'insights-detail-${width.toInt()}.png',
          );
          await tester.tap(find.text('Close').last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await finishWorkerFuture(tester, c.close());
          closedControllers.add(c);
        }
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}

Future<void> finishWorkerFuture(
  WidgetTester tester,
  Future<void> operation,
) async {
  var done = false;
  Object? failure;
  operation.then(
    (_) => done = true,
    onError: (Object error) {
      failure = error;
      done = true;
    },
  );
  final timer = Stopwatch()..start();
  while (!done) {
    if (timer.elapsed > const Duration(seconds: 15))
      throw StateError('Controller cleanup did not finish.');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  if (failure != null) throw failure!;
}

Future<void> settleInsights(
  WidgetTester tester,
  AppController controller,
) async {
  final timer = Stopwatch()..start();
  await tester.pump();
  while (controller.loading ||
      controller.saving ||
      controller.insightsLoading ||
      find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
    if (timer.elapsed > const Duration(seconds: 15))
      throw StateError('Insights did not finish.');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final output = Directory('outputs/previews');
    await output.create(recursive: true);
    await File('${output.path}/$name')
        .writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
