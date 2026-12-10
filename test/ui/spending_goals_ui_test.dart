import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/domain/budget_models.dart';
import 'package:cashflow/ui/spending_goals_panel.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

SpendingGoalsSummary summary(List<SpendingGoalProgress> goals) =>
    SpendingGoalsSummary(
      monthStart: DateTime(2026, 12),
      monthEndExclusive: DateTime(2027, 1),
      throughDate: DateTime(2026, 12, 6),
      goals: goals,
      availableCategories: const ['Dining', 'Groceries', 'Utilities'],
      pendingCount: 2,
      reviewCount: 1,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  for (final width in [390.0, 1280.0]) {
    testWidgets('goals and signed refund progress fit ${width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: lanternTheme(),
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      SpendingGoalsPanel(
                        summary: summary(const [
                          SpendingGoalProgress(
                            category: 'Groceries',
                            limitMinor: 20000,
                            spentMinor: 23500,
                          ),
                          SpendingGoalProgress(
                            category: 'Dining',
                            limitMinor: 10000,
                            spentMinor: -1500,
                          ),
                        ]),
                        onSave: (_, _) async {},
                        onDelete: (_) async {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('\$35.00 over limit'), findsOneWidget);
      expect(find.text('\$115.00 remaining'), findsOneWidget);
      expect(find.text('Refunds exceed expenses this month.'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byKey(const ValueKey('spending-goal-progress-Groceries')),
            )
            .value,
        1,
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byKey(const ValueKey('spending-goal-progress-Dining')),
            )
            .value,
        0,
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = File(
          'outputs/previews/spending-goals-${width.toInt()}.png',
        );
        await output.parent.create(recursive: true);
        await output.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    });
  }

  testWidgets(
    'adding, editing and confirmed removal use exact cents and existing categories',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final saved = <(String, int)>[];
      final removed = <String>[];
      final goals = <SpendingGoalProgress>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: lanternTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, update) => ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SpendingGoalsPanel(
                    summary: summary(List.of(goals)),
                    onSave: (category, amount) async {
                      saved.add((category, amount));
                      update(() {
                        goals.removeWhere((goal) => goal.category == category);
                        goals.add(
                          SpendingGoalProgress(
                            category: category,
                            limitMinor: amount,
                            spentMinor: 12345,
                          ),
                        );
                      });
                    },
                    onDelete: (category) async {
                      removed.add(category);
                      update(
                        () => goals.removeWhere(
                          (goal) => goal.category == category,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spending-goal-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spending-goal-category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Groceries').last);
      await tester.pumpAndSettle();
      final amount = find.byKey(const ValueKey('spending-goal-amount'));
      await tester.enterText(amount, '500.001');
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      await tester.enterText(amount, '0');
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      await tester.enterText(amount, '500.01');
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(saved, [('Groceries', 50001)]);
      await tester.tap(find.byTooltip('Edit Groceries limit'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextFormField>(amount).controller!.text, '500.01');
      await tester.enterText(amount, '600');
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(saved.last, ('Groceries', 60000));
      await tester.tap(find.byTooltip('Remove Groceries limit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(removed, isEmpty);
      await tester.tap(find.byTooltip('Remove Groceries limit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove limit'));
      await tester.pumpAndSettle();
      expect(removed, ['Groceries']);
      expect(goals, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed persistence leaves the entered amount available for retry',
    (tester) async {
      var shouldFail = true;
      var successfulSaves = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: lanternTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SpendingGoalsPanel(
                summary: summary(const [
                  SpendingGoalProgress(
                    category: 'Groceries',
                    limitMinor: 10000,
                    spentMinor: 0,
                  ),
                ]),
                onSave: (category, amount) async {
                  if (shouldFail) throw StateError('Synthetic failure');
                  expect(category, 'Groceries');
                  expect(amount, 12345);
                  successfulSaves++;
                },
                onDelete: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit Groceries limit'));
      await tester.pumpAndSettle();
      final amount = find.byKey(const ValueKey('spending-goal-amount'));
      await tester.enterText(amount, '123.45');
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save this limit.'), findsOneWidget);
      expect(tester.widget<TextFormField>(amount).controller!.text, '123.45');
      shouldFail = false;
      await tester.tap(find.text('Save limit'));
      await tester.pumpAndSettle();
      expect(successfulSaves, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
