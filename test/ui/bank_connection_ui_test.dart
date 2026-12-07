import 'package:cashflow/domain/bank_connection_preview.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/bank_connection_dialogs.dart';
import 'package:cashflow/ui/bank_connection_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  testWidgets('saved account selection closes picker after first sync failure', (
    tester,
  ) async {
    final preview = BankConnectionPreview(
      connectionId: 'saved-bank',
      accounts: [
        BankAccountSnapshot(
          id: 'checking',
          name: 'Checking',
          institution: 'Example bank',
          currency: 'USD',
          kind: AccountKind.checking,
          balanceMinor: 25000,
          balanceAt: DateTime(2026, 12, 4),
          transactions: const [],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => BankAccountPicker(
                    preview: preview,
                    onConfirm: (_, _) async =>
                        throw StateError('synthetic first-sync failure'),
                    errorMessage: () =>
                        'Account selection saved. Bank refresh can be retried.',
                    wasConnectionSaved: () => true,
                  ),
                ),
                child: const Text('Choose accounts'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose accounts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-bank-accounts')));
    await tester.pumpAndSettle();
    expect(find.byType(BankAccountPicker), findsNothing);
    expect(
      find.text('Account selection saved. Bank refresh can be retried.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'connection status distinguishes pending setup from an imported bank',
    (tester) async {
      var completes = 0;
      var repairs = 0;
      var disconnects = 0;
      Widget panel({
        bool linked = false,
        DateTime? lastSuccess,
        bool demo = false,
        String? environment,
      }) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BankConnectionPanel(
              isDemo: demo,
              encrypted: true,
              configured: true,
              linked: linked,
              pendingConnection: !linked,
              syncing: false,
              now: DateTime(2026, 12, 4),
              lastSuccess: lastSuccess,
              environment: environment,
              onConfigure: () {},
              onBegin: () {},
              onComplete: () => completes++,
              onReconnect: () => repairs++,
              onSync: () {},
              onDisconnect: () => disconnects++,
              onCancelPending: () {},
              onUsePersonal: () {},
            ),
          ),
        ),
      );
      await tester.pumpWidget(panel());
      expect(
        find.text('Authorization in progress · Finish setup'),
        findsOneWidget,
      );
      expect(find.textContaining('Bank imports active'), findsNothing);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Complete connection'),
      );
      expect(completes, 1);
      await tester.tap(find.widgetWithText(TextButton, 'Disconnect all banks'));
      expect(disconnects, 1);
      await tester.pumpWidget(panel(linked: true));
      expect(
        find.text('Connection saved · Waiting for a complete import'),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(OutlinedButton, 'Repair access / add accounts'),
      );
      expect(repairs, 1);
      expect(find.textContaining('Bank imports active'), findsNothing);
      await tester.pumpWidget(
        panel(linked: true, lastSuccess: DateTime(2026, 12, 1)),
      );
      expect(
        find.text('Bank imports active · Data may be out of date'),
        findsOneWidget,
      );
      await tester.pumpWidget(panel(demo: true));
      expect(
        find.widgetWithText(FilledButton, 'Complete connection'),
        findsNothing,
      );
      expect(
        find.text('Sample workspace · No real banks connected'),
        findsOneWidget,
      );
      await tester.pumpWidget(panel(demo: true, environment: 'sandbox'));
      expect(find.text('Open Sandbox workspace'), findsOneWidget);
      expect(find.text('Use my own data'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile account picker excludes unsupported currency and requires account type',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final checking = BankAccountSnapshot(
        id: 'checking',
        providerConnectionId: 'institution-1',
        name: 'Household checking',
        institution: 'Example institution',
        currency: 'USD',
        kind: AccountKind.checking,
        balanceMinor: 123456,
        balanceAt: DateTime(2026, 12, 4),
        transactions: const [],
      );
      final euro = BankAccountSnapshot(
        id: 'euro',
        providerConnectionId: 'institution-1',
        name: 'Euro savings',
        institution: 'Example institution',
        currency: 'EUR',
        kind: AccountKind.savings,
        balanceMinor: 10000,
        balanceAt: DateTime(2026, 12, 4),
        transactions: const [],
      );
      final unknown = BankAccountSnapshot(
        id: 'unknown',
        providerConnectionId: 'institution-1',
        name: 'Card account',
        institution: 'Example institution',
        currency: 'USD',
        balanceMinor: -45000,
        balanceAt: DateTime(2026, 12, 4),
        transactions: const [],
      );
      Set<String>? chosen;
      Map<String, AccountKind>? kinds;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => BankAccountPicker(
                      preview: BankConnectionPreview(
                        connectionId: 'test-connection',
                        accounts: [checking, euro, unknown],
                      ),
                      onConfirm: (selected, selectedKinds) async {
                        chosen = selected;
                        kinds = selectedKinds;
                      },
                      errorMessage: () => null,
                    ),
                  ),
                  child: const Text('Choose accounts'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Choose accounts'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final euroToggle = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Euro savings'),
      );
      expect(euroToggle.onChanged, isNull);
      expect(euroToggle.value, isFalse);
      await tester.tap(find.byKey(const ValueKey('confirm-bank-accounts')));
      await tester.pumpAndSettle();
      expect(chosen, isNull);
      final kindField = find.byKey(ValueKey('bank-kind-${unknown.accountKey}'));
      await tester.ensureVisible(kindField);
      await tester.tap(kindField);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Credit card').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-bank-accounts')));
      await tester.pumpAndSettle();
      expect(chosen, {checking.accountKey, unknown.accountKey});
      expect(kinds?[unknown.accountKey], AccountKind.creditCard);
      expect(kinds?.containsKey(euro.accountKey), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
