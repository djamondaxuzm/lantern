import 'dart:io';

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/category_field.dart';
import 'package:cashflow/ui/entry_dialogs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  testWidgets('category suggestions accept existing and custom labels', (
    tester,
  ) async {
    final text = TextEditingController(text: 'Other');
    addTearDown(text.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: CategoryField(
              fieldKey: const ValueKey('category'),
              controller: text,
              suggestions: const ['Groceries', 'Garden supplies', 'Other'],
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('category')), 'gar');
    await tester.pumpAndSettle();
    expect(find.text('Garden supplies'), findsOneWidget);
    expect(find.text('Groceries'), findsNothing);
    await tester.tap(find.text('Garden supplies'));
    await tester.pumpAndSettle();
    expect(text.text, 'Garden supplies');
    await tester.enterText(
      find.byKey(const ValueKey('category')),
      'Handmade gifts',
    );
    await tester.pumpAndSettle();
    expect(text.text, 'Handmade gifts');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'category suggestion leaves dialog Save clickable for a partial custom label',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final text = TextEditingController();
      addTearDown(text.dispose);
      var saves = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                child: const Text('Edit category'),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Category edit'),
                    content: SizedBox(
                      width: 280,
                      height: 240,
                      child: Column(
                        children: [
                          const Spacer(),
                          CategoryField(
                            fieldKey: const ValueKey('footer-category'),
                            controller: text,
                            suggestions: const ['Garden supplies'],
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      FilledButton(
                        key: const ValueKey('footer-save'),
                        onPressed: () {
                          saves++;
                          Navigator.pop(context);
                        },
                        child: const Text('Save'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit category'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('footer-category')),
        'Gar',
      );
      await tester.pumpAndSettle();
      expect(find.text('Garden supplies'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('footer-save')));
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(text.text, 'Gar');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'correction and prefilled rule keep history unchanged at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = (await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp(
            'lantern-category-ui-',
          );
          final c = await AppController.open(
            directory: dir.path,
            demo: false,
            now: DateTime(2026, 12, 6),
            vault: TestVault(),
          );
          await c.addAccount(
            name: 'Synthetic checking',
            institution: '',
            kind: AccountKind.checking,
            openingBalanceMinor: 10000,
          );
          await c.addEntry(
            accountId: c.accounts.single.id,
            occurredOn: c.now,
            payee: 'Garden Store',
            category: 'Other',
            kind: FlowKind.expense,
            amountMinor: -1250,
            note: '',
          );
          await c.saveCategoryRule(
            const CategoryRule(
              name: 'Custom precedent',
              merchantText: 'Another merchant',
              category: 'Garden supplies',
            ),
          );
          addTearDown(() async {
            await c.close();
            c.dispose();
            await dir.delete(recursive: true);
          });
          return c;
        }))!;
        final original = controller.entries.single;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: FilledButton(
                  onPressed: () => showEntryDialog(
                    context,
                    controller,
                    entry: controller.entries.single,
                  ),
                  child: const Text('Edit entry'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Edit entry'));
        await tester.pumpAndSettle();
        final field = find.byKey(const ValueKey('entry-category'));
        await tester.ensureVisible(field);
        await tester.enterText(field, 'Garden');
        await tester.pumpAndSettle();
        await tester.tap(find.text('Garden supplies').last);
        await tester.pumpAndSettle();
        final create = find.byKey(const ValueKey('create-merchant-rule'));
        await tester.ensureVisible(create);
        await tester.tap(create);
        await tester.pumpAndSettle();
        expect(find.text('Add category rule'), findsOneWidget);
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('rule-merchant')),
              )
              .controller!
              .text,
          'Garden Store',
        );
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('rule-category')),
              )
              .controller!
              .text,
          'Garden supplies',
        );
        expect(find.text('Exactly matches this text'), findsOneWidget);
        expect(controller.categoryRules.length, 1);
        expect(controller.entries.single.category, original.category);
        await tester.tap(find.text('Cancel').last);
        await tester.pumpAndSettle();
        expect(controller.categoryRules.length, 1);
        await tester.ensureVisible(create);
        await tester.tap(create);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('save-category-rule')));
        for (
          var i = 0;
          i < 100 && (controller.saving || controller.categoryRules.length < 2);
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final created = controller.categoryRules.singleWhere(
          (rule) => rule.merchantText == 'Garden Store',
        );
        expect(created.matchMode, CategoryMatchMode.exact);
        expect(created.accountId, original.accountId);
        expect(created.category, 'Garden supplies');
        expect(controller.entries.single.category, original.category);
        expect(controller.entries.single.amountMinor, original.amountMinor);
        expect(controller.entries.single.categoryLocked, true);
        // Saving the transaction is an explicit manual correction; rule creation
        // above does not save the unsaved edit or rewrite historical records.
        final save = find.text('Save changes');
        await tester.ensureVisible(save);
        await tester.tap(save);
        for (
          var i = 0;
          i < 100 &&
              (controller.saving ||
                  controller.entries.single.category != 'Garden supplies');
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(controller.entries.single.category, 'Garden supplies');
        expect(controller.entries.single.categoryLocked, true);
        expect(controller.entries.single.amountMinor, -1250);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
