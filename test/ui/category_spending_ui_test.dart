import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/category_spending_chart.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  Future<GlobalKey> show(
    WidgetTester tester,
    double width,
    List<CategoryTotal> categories,
    int net,
  ) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: CategorySpendingChart(
                  categories: categories,
                  netExpenseMinor: net,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return key;
  }

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'donut and complete category breakdown fit ${width.toInt()}px without losing refunds',
      (tester) async {
        final categories = [
          const CategoryTotal(category: 'Rent', amountMinor: 150000),
          const CategoryTotal(category: 'Groceries', amountMinor: 42000),
          const CategoryTotal(category: 'Restaurants', amountMinor: 18000),
          const CategoryTotal(category: 'Transport', amountMinor: 12000),
          const CategoryTotal(category: 'Utilities', amountMinor: 10000),
          const CategoryTotal(category: 'Home supplies', amountMinor: 8000),
          const CategoryTotal(category: 'Personal care', amountMinor: 6000),
          const CategoryTotal(category: 'Books', amountMinor: 3000),
          const CategoryTotal(
            category: 'Returned appliance',
            amountMinor: -20000,
          ),
        ];
        final net = categories.fold<int>(0, (sum, c) => sum + c.amountMinor);
        final key = await show(tester, width, categories, net);
        expect(find.text('Remaining 3 categories'), findsOneWidget);
        expect(find.text('Categories with net refunds'), findsOneWidget);
        expect(find.text('Returned appliance'), findsOneWidget);
        expect(
          find.textContaining('Percentages use the positive category total'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'outputs/previews/category-spending-${width.toInt()}.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        final all = find.byKey(const ValueKey('show-all-spending-categories'));
        await tester.ensureVisible(all);
        await tester.tap(all);
        await tester.pumpAndSettle();
        expect(find.text('All spending categories'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Books'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('Books'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'empty, refund-only, and mismatched reports do not render a misleading donut',
    (tester) async {
      await show(tester, 390, [], 0);
      expect(find.text('No net spending in this view'), findsOneWidget);
      await show(tester, 390, [
        const CategoryTotal(category: 'Returns', amountMinor: -12000),
      ], -12000);
      expect(
        find.textContaining('there are no positive category amounts'),
        findsOneWidget,
      );
      expect(find.text('Returns'), findsOneWidget);
      expect(find.text('Positive total'), findsNothing);
      await show(tester, 390, [
        const CategoryTotal(category: 'Mismatch', amountMinor: 100),
      ], 101);
      expect(find.textContaining('do not match this report'), findsOneWidget);
      expect(find.text('Positive total'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
