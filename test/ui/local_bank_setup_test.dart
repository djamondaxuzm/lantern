import 'package:cashflow/ui/local_bank_setup_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> show(WidgetTester tester, LocalBankSetupDialog dialog) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showDialog<LocalBankSetupResult>(
                context: context,
                builder: (_) => dialog,
              ),
              child: const Text('Begin setup'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Begin setup'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'local setup explains API fields and never asks for a service address or pairing key',
    (tester) async {
      final received = <String>[];
      await show(
        tester,
        LocalBankSetupDialog(
          hasSavedSetup: () async => false,
          configure: (id, secret) async => received.addAll([id, secret]),
          retry: () async => fail('No saved setup'),
          errorMessage: () => null,
        ),
      );
      expect(find.text('Private service URL'), findsNothing);
      expect(find.text('Private service pairing key'), findsNothing);
      expect(find.textContaining('BANK_SETUP.md'), findsNothing);
      expect(find.text('Open my Plaid API keys'), findsOneWidget);
      final secretField = find.byKey(const ValueKey('local-plaid-secret'));
      final input = tester.widget<TextField>(
        find.descendant(of: secretField, matching: find.byType(TextField)),
      );
      expect(input.obscureText, isTrue);
      expect(input.enableSuggestions, isFalse);
      await tester.enterText(
        find.byKey(const ValueKey('local-plaid-client-id')),
        'synthetic-client-id',
      );
      await tester.enterText(secretField, 'synthetic-secret-never-real');
      await tester.tap(find.text('Continue to bank sign-in'));
      await tester.pumpAndSettle();
      expect(received, ['synthetic-client-id', 'synthetic-secret-never-real']);
      expect(find.byType(LocalBankSetupDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saved local setup continues without re-entering API credentials',
    (tester) async {
      var starts = 0;
      await show(
        tester,
        LocalBankSetupDialog(
          hasSavedSetup: () async => true,
          configure: (_, _) async => fail('Must reuse protected setup'),
          retry: () async => starts++,
          errorMessage: () => null,
        ),
      );
      expect(find.byKey(const ValueKey('local-plaid-secret')), findsNothing);
      await tester.tap(find.text('Continue to bank sign-in'));
      await tester.pumpAndSettle();
      expect(starts, 1);
      expect(find.byType(LocalBankSetupDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'mobile setup explains the limit without requesting unusable API secrets',
    (tester) async {
      await show(
        tester,
        LocalBankSetupDialog(
          supportsLocalRuntime: false,
          hasSavedSetup: () async => fail('Must not load desktop setup'),
          configure: (_, _) async =>
              fail('Must not configure a desktop process'),
          retry: () async => fail('Must not launch a desktop process'),
          errorMessage: () => null,
        ),
      );
      expect(find.textContaining('Windows package'), findsOneWidget);
      expect(find.byKey(const ValueKey('local-plaid-secret')), findsNothing);
      expect(find.text('Continue to bank sign-in'), findsNothing);
      await tester.tap(find.text('Advanced: use an existing connector'));
      await tester.pumpAndSettle();
      expect(find.byType(LocalBankSetupDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
