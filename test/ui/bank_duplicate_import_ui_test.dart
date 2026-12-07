import 'package:cashflow/domain/bank_connection_preview.dart';
import 'package:cashflow/domain/bank_connection_review.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/bank_connection_dialogs.dart';
import 'package:cashflow/ui/bank_duplicate_import_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

const _saved = BankStoredConnection(
  id: 'fixture-old',
  institution: 'Example Credit Union',
  enabled: false,
  excluded: false,
  accounts: [
    BankSavedAccount(
      id: 'fixture-savings',
      name: 'Savings',
      balanceMinor: 2500,
      transactionCount: 2,
    ),
    BankSavedAccount(
      id: 'fixture-loan',
      name: 'Auto loan',
      balanceMinor: -1000000,
      transactionCount: 0,
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'possible duplicate review fits and requires explicit separate choice at ' +
          width.toString(),
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        bool? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await showDialog<bool>(
                      context: context,
                      builder: (_) => const BankDuplicateImportDialog(
                        selectedNames: ['Savings'],
                        matches: [_saved],
                      ),
                    );
                  },
                  child: const Text('Review accounts'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Review accounts'));
        await tester.pumpAndSettle();
        expect(find.textContaining('count its balance twice'), findsOneWidget);
        expect(find.text('Saved offline history'), findsOneWidget);
        expect(find.text('Auto loan'), findsOneWidget);
        expect(result, isNull);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('bank-duplicate-back')));
        await tester.pumpAndSettle();
        expect(result, isFalse);
        await tester.tap(find.text('Review accounts'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('bank-duplicate-separate')));
        await tester.pumpAndSettle();
        expect(result, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'canceling duplicate review keeps account selection open without a false save error',
    (tester) async {
      final preview = BankConnectionPreview(
        connectionId: 'fixture-new',
        accounts: [
          BankAccountSnapshot(
            id: 'new-savings',
            name: 'Savings',
            institution: 'Example Credit Union',
            currency: 'USD',
            kind: AccountKind.savings,
            balanceMinor: 2500,
            balanceAt: DateTime(2026, 12, 7),
            transactions: const [],
          ),
        ],
      );
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => BankAccountPicker(
                    preview: preview,
                    onConfirm: (_, _) async {
                      calls++;
                      throw BankImportReviewCancelled();
                    },
                    errorMessage: () => null,
                    wasConnectionSaved: () => false,
                  ),
                ),
                child: const Text('Select accounts'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Select accounts'));
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('confirm-bank-accounts'));
      final action = button;
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byType(BankAccountPicker), findsOneWidget);
      expect(find.textContaining('could not be imported'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
