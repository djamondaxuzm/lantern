import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/net_worth_summary.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_fonts.dart';

Account account(
  String id,
  int balance, {
  DateTime? retrieved,
  bool linked = false,
}) => Account(
  id: id,
  name: id,
  institution: 'Example bank',
  kind: balance < 0 ? AccountKind.creditCard : AccountKind.checking,
  openingBalanceMinor: balance,
  balanceMinor: balance,
  reportedBalanceMinor: linked ? balance : null,
  reportedBalanceAt: retrieved,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);

  for (final scenario in [
    (
      label: 'positive',
      balances: [125000, 25000],
      assets: '\$1,500.00',
      debts: '\$0.00',
      net: '\$1,500.00',
    ),
    (
      label: 'negative',
      balances: [-125000, -25000],
      assets: '\$0.00',
      debts: '\$1,500.00',
      net: '-\$1,500.00',
    ),
    (
      label: 'mixed',
      balances: [125000, -25000],
      assets: '\$1,250.00',
      debts: '\$250.00',
      net: '\$1,000.00',
    ),
  ]) {
    testWidgets('net worth displays ${scenario.label} balances at 390px', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final accounts = [
        for (var i = 0; i < scenario.balances.length; i++)
          account('account-$i', scenario.balances[i]),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: NetWorthCard(
                summary: NetWorthSummary.fromAccounts(accounts),
                accounts: accounts,
                now: DateTime(2026, 12, 4),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-total'))).data,
        scenario.net,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('net-worth-assets')))
            .data,
        scenario.assets,
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-debts'))).data,
        scenario.debts,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'oldest balance is stale at 48 hours and failed refresh keeps saved total',
    (tester) async {
      final now = DateTime(2026, 12, 4, 12);
      final accounts = [
        account('newer', 10000, linked: true, retrieved: now),
        account(
          'older',
          -2500,
          linked: true,
          retrieved: now.subtract(const Duration(hours: 48)),
        ),
      ];
      Widget card({bool failed = false}) => MaterialApp(
        home: Scaffold(
          body: NetWorthCard(
            summary: NetWorthSummary.fromAccounts(accounts),
            accounts: accounts,
            now: now,
            syncFailed: failed,
          ),
        ),
      );
      await tester.pumpWidget(card());
      expect(find.textContaining('at least 48 hours ago'), findsOneWidget);
      expect(
        find.textContaining('Oldest bank balance retrieved'),
        findsOneWidget,
      );
      await tester.pumpWidget(card(failed: true));
      expect(
        find.textContaining('Previous balances are still included'),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('net-worth-total'))).data,
        '\$75.00',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
