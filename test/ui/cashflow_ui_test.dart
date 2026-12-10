import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/security/secure_vault.dart';
import 'package:cashflow/ui/entry_dialogs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'preview_fonts.dart';

final _captureKey = GlobalKey();

class _TestVault implements SecureVault {
  final Map<String, String> _values = {};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadPreviewFonts);

  Future<AppController> open(
    WidgetTester tester, {
    required bool demo,
    required Size size,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('cashflow_ui_');
      final controller = await AppController.open(
        directory: directory.path,
        demo: demo,
        now: DateTime(2026, 12, 4),
        vault: _TestVault(),
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await directory.delete(recursive: true);
      });
      return controller;
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: _captureKey,
        child: CashflowApp(controller: controller!),
      ),
    );
    await tester.runAsync(
      () => precacheImage(
        const AssetImage('assets/branding/lantern-icon.png'),
        tester.element(find.byType(CashflowApp)),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return controller;
  }

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets('sample overview and all pages fit ${size.width.toInt()}px', (
      tester,
    ) async {
      await open(tester, demo: true, size: size);
      expect(find.text('Overview'), findsWidgets);
      await _capture(tester, 'overview-${size.width.toInt()}.png');
      for (final page in ['Transactions', 'Accounts', 'Planning', 'Settings']) {
        await tester.tap(find.text(page).last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$page at $size');
        expect(find.text(page), findsWidgets);
        if (page == 'Settings') {
          await _capture(tester, 'settings-${size.width.toInt()}.png');
          await tester.scrollUntilVisible(
            find.text('Local data tools'),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await Scrollable.ensureVisible(
            tester.element(find.text('Local data tools')),
            alignment: 0,
          );
          await tester.pumpAndSettle();
          await _capture(tester, 'data-tools-${size.width.toInt()}.png');
        }
        if (page == 'Planning') {
          await _capture(tester, 'planning-${size.width.toInt()}.png');
          await tester.tap(find.byKey(const ValueKey('try-cash-scenario')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('scenario-close')), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const ValueKey('scenario-close')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('add-plan')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await _capture(tester, 'add-plan-${size.width.toInt()}.png');
          await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
          await tester.pumpAndSettle();
        }
        if (page == 'Transactions') {
          await _capture(tester, 'transactions-${size.width.toInt()}.png');
          await tester.tap(find.byKey(const ValueKey('add-primary')));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(
            tester.takeException(),
            isNull,
            reason: 'Entry dialog at $size',
          );
          await _capture(tester, 'add-transaction-${size.width.toInt()}.png');
          await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
          await tester.pumpAndSettle();
        }
      }
    });
  }

  testWidgets(
    'private-service setup hides pairing key and rejects credentials in URL',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(390, 844));
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Set up bank sync'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set up bank sync'));
      await tester.pumpAndSettle();
      await _capture(tester, 'local-bank-setup-390.png');
      await tester.scrollUntilVisible(
        find.text('Advanced: use an existing connector'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Advanced: use an existing connector'));
      await tester.pumpAndSettle();
      final keyField = find.byKey(const ValueKey('backend-pairing-key'));
      final keyInput = tester.widget<TextField>(
        find.descendant(of: keyField, matching: find.byType(TextField)),
      );
      expect(keyInput.obscureText, isTrue);
      expect(keyInput.enableSuggestions, isFalse);
      expect(keyInput.autocorrect, isFalse);
      await tester.enterText(
        find.byKey(const ValueKey('backend-url')),
        'https://your-private-service.example',
      );
      await tester.enterText(keyField, 'ui-fixture-key-not-a-real-secret');
      await tester.pumpAndSettle();
      await _capture(tester, 'private-service-390.png');
      await tester.enterText(
        find.byKey(const ValueKey('backend-url')),
        'https://user:password@example.test',
      );
      await tester.tap(find.text('Save private service'));
      await tester.pumpAndSettle();
      expect(c.backendConfigured, isFalse);
      expect(
        find.textContaining('without credentials or query parameters'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual balance update changes all-account net worth without changing filtered cash flow',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(390, 844));
      await tester.runAsync(() async {
        await c.addAccount(
          name: 'Everyday',
          institution: '',
          kind: AccountKind.checking,
          openingBalanceMinor: 100000,
        );
        await c.addAccount(
          name: 'Manual investment',
          institution: '',
          kind: AccountKind.asset,
          openingBalanceMinor: 250000,
        );
        await c.addAccount(
          name: 'Loan',
          institution: '',
          kind: AccountKind.liability,
          openingBalanceMinor: -500000,
        );
        await c.addEntry(
          accountId: c.accounts.firstWhere((a) => a.name == 'Everyday').id,
          occurredOn: DateTime(2026, 12, 3),
          payee: 'Grocer',
          category: 'Groceries',
          kind: FlowKind.expense,
          amountMinor: -1000,
        );
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-total'))).data,
        '-\$1,510.00',
      );
      await tester.runAsync(() async {
        await c.setAccount(
          c.accounts.firstWhere((a) => a.name == 'Everyday').id,
        );
        await c.setPeriod(ReportPeriod.thisYear);
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-total'))).data,
        '-\$1,510.00',
      );
      expect(c.report.expenseMinor, 1000);
      final investment = c.accounts.firstWhere(
        (a) => a.name == 'Manual investment',
      );
      await tester.tap(find.text('Accounts').last);
      await tester.pumpAndSettle();
      await _capture(tester, 'net-worth-390.png');
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('update-balance-${investment.id}')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('update-balance-${investment.id}')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('manual-balance-input')),
        '6000.00',
      );
      await tester.tap(_saveButton('Save balance'));
      await _settleDatabase(tester, c);
      expect(c.netWorth.netMinor, 199000);
      expect(
        c.accounts.firstWhere((a) => a.id == investment.id).balanceMinor,
        600000,
      );
      expect(c.report.expenseMinor, 1000);
      expect(c.report.incomeMinor, 0);
      expect(c.entries.length, 1);
      await tester.tap(find.text('Overview').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-total'))).data,
        '\$1,990.00',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recurring planning saves and skips occurrences without posting transactions',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(390, 844));
      await tester.runAsync(
        () => c.addAccount(
          name: 'Everyday',
          institution: '',
          kind: AccountKind.checking,
          openingBalanceMinor: 150000,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Planning').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add-plan')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('plan-name')),
        'Internet bill',
      );
      await tester.enterText(
        find.byKey(const ValueKey('plan-amount')),
        '100.00',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('plan-account')));
      await tester.tap(find.byKey(const ValueKey('plan-account')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everyday').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-plan')));
      await _settleDatabase(tester, c);
      expect(c.scheduledItems.length, 1);
      expect(c.entries, isEmpty);
      expect(c.report.expenseMinor, 0);
      expect(c.netWorth.netMinor, 150000);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('forecast-ending'))).data,
        '\$1,400.00',
      );
      await _capture(tester, 'planning-with-bill-390.png');
      await tester.scrollUntilVisible(
        find.byTooltip('Planned occurrence actions'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Planned occurrence actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip occurrence'));
      await tester.pumpAndSettle();
      await tester.tap(_saveButton('Skip occurrence'));
      await _settleDatabase(tester, c);
      expect(c.scheduledItems.single.skippedOn, [DateTime(2026, 12, 4)]);
      expect(c.entries, isEmpty);
      await tester.scrollUntilVisible(
        find.byTooltip('Plan actions'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Plan actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skipped dates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore'));
      await _settleDatabase(tester, c);
      expect(c.scheduledItems.single.skippedOn, isEmpty);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Plan actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete plan'));
      await tester.pumpAndSettle();
      await tester.tap(_saveButton('Delete plan'));
      await _settleDatabase(tester, c);
      expect(c.scheduledItems, isEmpty);
      expect(c.entries, isEmpty);
      expect(c.balanceMinor, 150000);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'category rule preview selects across pages and preserves protected financial data',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(390, 844));
      await tester.runAsync(() async {
        await c.addAccount(
          name: 'Everyday',
          institution: '',
          kind: AccountKind.checking,
          openingBalanceMinor: 100000,
        );
        for (var index = 0; index < 27; index++) {
          await c.addEntry(
            accountId: c.accounts.single.id,
            occurredOn: DateTime(2026, 12, 4),
            payee: 'Coffee stop $index',
            category: 'General',
            kind: FlowKind.expense,
            amountMinor: -100,
          );
        }
        for (final entry in c.entries.take(26).toList()) {
          await c.allowCategoryRules(entry.id);
        }
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('open-category-rules')),
      );
      await tester.tap(find.byKey(const ValueKey('open-category-rules')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add-category-rule')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('rule-name')),
        'Coffee merchants',
      );
      await tester.enterText(
        find.byKey(const ValueKey('rule-merchant')),
        'coffee',
      );
      await tester.enterText(
        find.byKey(const ValueKey('rule-category')),
        'Dining',
      );
      await _capture(tester, 'category-rule-editor-390.png');
      await tester.tap(find.byKey(const ValueKey('save-category-rule')));
      await _settleDatabase(tester, c);
      expect(c.categoryRules.length, 1);
      expect(c.entries.every((entry) => entry.category == 'General'), isTrue);
      await _capture(tester, 'category-rules-390.png');
      await tester.tap(find.byKey(const ValueKey('preview-category-rules')));
      await _waitFor(tester, find.text('Review category changes'));
      expect(
        find.textContaining('26 proposed changes · 1 protected'),
        findsOneWidget,
      );
      expect(find.byType(CheckboxListTile), findsNWidgets(25));
      await _capture(tester, 'category-rule-preview-390.png');
      await tester.tap(find.byType(CheckboxListTile).first);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byTooltip('Next preview page'),
        500,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Next preview page'));
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(find.text('Apply 2 selected'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('apply-category-rules')));
      await _settleDatabase(tester, c);
      expect(c.entries.where((entry) => entry.category == 'Dining').length, 2);
      expect(
        c.entries.where((entry) => entry.categoryLocked).single.category,
        'General',
      );
      expect(c.report.expenseMinor, 2700);
      expect(c.balanceMinor, 97300);
      expect(
        c.entries.every(
          (entry) =>
              entry.amountMinor == -100 && entry.kind == FlowKind.expense,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'allow matching rules requires a clean editor and never changes the transaction',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(390, 844));
      await tester.runAsync(() async {
        await c.addAccount(
          name: 'Everyday',
          institution: '',
          kind: AccountKind.checking,
          openingBalanceMinor: 100000,
        );
        await c.addEntry(
          accountId: c.accounts.single.id,
          occurredOn: DateTime(2026, 12, 4),
          payee: 'Coffee shop',
          category: 'General',
          kind: FlowKind.expense,
          amountMinor: -500,
        );
      });
      await tester.pumpAndSettle();
      showEntryDialog(
        tester.element(find.byType(Scaffold)),
        c,
        entry: c.entries.single,
      );
      await tester.pumpAndSettle();
      await tester.enterText(_field('Category'), 'Unsaved change');
      await tester.ensureVisible(
        find.byKey(const ValueKey('allow-category-rules')),
      );
      await tester.tap(find.byKey(const ValueKey('allow-category-rules')));
      await tester.pumpAndSettle();
      expect(
        find.text('Save or cancel your edits before allowing matching rules.'),
        findsOneWidget,
      );
      expect(c.entries.single.categoryLocked, isTrue);
      await tester.enterText(_field('Category'), 'General');
      await tester.ensureVisible(
        find.byKey(const ValueKey('allow-category-rules')),
      );
      await tester.tap(find.byKey(const ValueKey('allow-category-rules')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, 'Allow matching rules'),
      );
      await _settleDatabase(tester, c);
      expect(c.entries.single.categoryLocked, isFalse);
      expect(c.entries.single.category, 'General');
      expect(c.entries.single.amountMinor, -500);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('imported record review cannot edit bank facts', (tester) async {
    final c = await open(tester, demo: false, size: const Size(390, 844));
    await tester.runAsync(
      () => c.addAccount(
        name: 'Everyday checking',
        institution: 'Example bank',
        kind: AccountKind.checking,
        openingBalanceMinor: 0,
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(Scaffold));
    showEntryDialog(
      context,
      c,
      entry: LedgerEntry(
        id: 'ui-only-record',
        accountId: c.accounts.single.id,
        occurredOn: DateTime(2026, 12, 3),
        payee: 'Example bank refund',
        category: 'Uncategorized',
        amountMinor: 12500,
        kind: FlowKind.expense,
        isImported: true,
        needsReview: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review bank transaction'), findsOneWidget);
    expect(_field('Amount'), findsNothing);
    expect(_field('Paid to'), findsNothing);
    expect(find.text('Pending transaction'), findsNothing);
    expect(find.textContaining('it reduces spending'), findsOneWidget);
    await _capture(tester, 'review-bank-transaction-390.png');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'manual workflow persists accounts, pending edit, deletion, and paired transfer',
    (tester) async {
      final c = await open(tester, demo: false, size: const Size(1280, 900));
      await tester.tap(find.text('Accounts').first);
      await tester.pumpAndSettle();
      for (final account in [
        ('Everyday', '1000.00'),
        ('Credit card', '-100.00'),
      ]) {
        await tester.tap(
          find.widgetWithText(FilledButton, 'Add account').first,
        );
        await tester.pumpAndSettle();
        await tester.enterText(_field('Account name'), account.$1);
        await tester.enterText(_field('Opening balance'), account.$2);
        if (account.$1 == 'Credit card') {
          await tester.tap(find.byType(DropdownButtonFormField<AccountKind>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Credit card').last);
          await tester.pumpAndSettle();
        }
        await tester.tap(_saveButton('Add account'));
        await _settleDatabase(tester, c);
      }
      expect(c.accounts.length, 2);
      expect(c.balanceMinor, 90000);

      await tester.tap(find.text('Transactions').first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, 'Add transaction').first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everyday').last);
      await tester.pumpAndSettle();
      await tester.enterText(_field('Paid to'), 'Test grocer');
      await tester.enterText(_field('Amount'), '42.10');
      await tester.enterText(_field('Category'), 'Groceries');
      await tester.ensureVisible(find.text('Pending transaction'));
      await tester.tap(find.text('Pending transaction'));
      await tester.tap(_saveButton('Add transaction'));
      await _settleDatabase(tester, c);
      expect(c.entries.single.isPending, isTrue);
      expect(c.report.expenseMinor, 0);
      expect(c.balanceMinor, 90000);

      await tester.tap(find.byTooltip('Transaction actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit transaction'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('Amount'), '40.00');
      await tester.ensureVisible(find.text('Pending transaction'));
      await tester.tap(find.text('Pending transaction'));
      await tester.tap(_saveButton('Save changes'));
      await _settleDatabase(tester, c);
      expect(c.entries.single.amountMinor, -4000);
      expect(c.entries.single.isPending, isFalse);
      expect(c.report.expenseMinor, 4000);
      expect(c.balanceMinor, 86000);

      await _deleteFirst(tester, c, 'Delete transaction');
      expect(c.entries, isEmpty);
      expect(c.balanceMinor, 90000);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer money'));
      await tester.pumpAndSettle();
      final selects = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(DropdownButtonFormField<String>),
      );
      await tester.tap(selects.first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everyday').last);
      await tester.pumpAndSettle();
      await tester.tap(selects.last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Credit card').last);
      await tester.pumpAndSettle();
      await tester.enterText(_field('Amount'), '50.00');
      await tester.tap(_saveButton('Add transfer'));
      await _settleDatabase(tester, c);
      expect(c.entries.length, 2);
      expect(c.report.incomeMinor, 0);
      expect(c.report.expenseMinor, 0);
      expect(c.balanceMinor, 90000);
      expect(
        c.accounts
            .firstWhere((account) => account.name == 'Everyday')
            .balanceMinor,
        95000,
      );
      await _deleteFirst(tester, c, 'Delete transfer');
      expect(c.entries, isEmpty);
      expect(
        c.accounts
            .firstWhere((account) => account.name == 'Everyday')
            .balanceMinor,
        100000,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final elapsed = Stopwatch()..start();
  while (finder.evaluate().isEmpty) {
    if (elapsed.elapsed > const Duration(seconds: 10))
      throw StateError('UI did not reach the expected state.');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Finder _saveButton(String text) => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.widgetWithText(FilledButton, text),
);

Future<void> _settleDatabase(
  WidgetTester tester,
  AppController controller,
) async {
  final elapsed = Stopwatch()..start();
  while (controller.loading || controller.saving || controller.loadingMore) {
    if (elapsed.elapsed > const Duration(seconds: 10)) {
      throw StateError('Database UI action did not finish.');
    }
    // Native SQLite responds on real isolate events, while widget-triggered
    // future continuations belong to the test's fake-async zone. Drain both.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
  expect(controller.error, isNull);
  expect(tester.takeException(), isNull);
}

Future<void> _deleteFirst(
  WidgetTester tester,
  AppController controller,
  String label,
) async {
  await tester.tap(find.byTooltip('Transaction actions').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(_saveButton('Delete'));
  await _settleDatabase(tester, controller);
}

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) throw StateError('Could not capture the preview.');
    final directory = Directory('outputs/previews');
    await directory.create(recursive: true);
    await File('${directory.path}/$name')
        .writeAsBytes(bytes.buffer.asUint8List());
    image.dispose();
  });
}
