import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import 'bank_connection_panel.dart';
import 'ui_components.dart';

/// Current balances across every account, independent of cash-flow filters.
class NetWorthCard extends StatelessWidget {
  const NetWorthCard({
    super.key,
    required this.summary,
    required this.accounts,
    required this.now,
    this.syncing = false,
    this.syncFailed = false,
  });

  final NetWorthSummary summary;
  final List<Account> accounts;
  final DateTime now;
  final bool syncing, syncFailed;

  @override
  Widget build(BuildContext context) {
    final linked = accounts.where((account) => account.isLinked).toList();
    final dates =
        linked.map((account) => account.reportedBalanceAt).nonNulls.toList()
          ..sort();
    final missingDate = dates.length != linked.length;
    final stale =
        dates.isNotEmpty &&
        now.difference(dates.first) >= const Duration(hours: 48);
    final net = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Current net worth',
          style: TextStyle(
            color: ink,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'All accounts · Current saved balances',
          style: TextStyle(color: muted, fontSize: 12),
        ),
        const SizedBox(height: 14),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            formatMoney(summary.netMinor),
            key: const ValueKey('net-worth-total'),
            style: TextStyle(
              color: summary.netMinor < 0 ? orange : teal,
              fontSize: 34,
              height: 1.1,
              fontWeight: FontWeight.w700,
              letterSpacing: -1,
            ),
          ),
        ),
        const SizedBox(height: 7),
        Text(
          summary.netMinor < 0 ? 'Debts exceed assets' : 'Assets minus debts',
          style: const TextStyle(color: muted, fontSize: 12),
        ),
      ],
    );
    final parts = Row(
      children: [
        Expanded(
          child: _Amount(
            label: 'Assets',
            amount: summary.assetsMinor,
            color: teal,
            valueKey: 'net-worth-assets',
          ),
        ),
        const SizedBox(width: 20),
        Expanded(
          child: _Amount(
            label: 'Debts',
            amount: summary.debtsMinor,
            color: orange,
            valueKey: 'net-worth-debts',
          ),
        ),
      ],
    );
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 620) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [net, const SizedBox(height: 20), parts],
                );
              }
              return Row(
                children: [
                  Expanded(child: net),
                  const SizedBox(width: 32),
                  Expanded(child: parts),
                ],
              );
            },
          ),
          const SizedBox(height: 18),
          const Text(
            'Includes every account. Date and account filters only affect cash flow.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
          if (accounts.any(
            (account) =>
                !account.isLinked &&
                (account.kind == AccountKind.asset ||
                    account.kind == AccountKind.liability),
          )) ...[
            const SizedBox(height: 7),
            const Text(
              'Optional manual assets and debts use your saved values. Bank sync does not update those valuations.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
          ],
          if (linked.isNotEmpty) ...[
            const SizedBox(height: 7),
            Text(
              dates.isEmpty
                  ? 'Bank balance retrieval dates unavailable.'
                  : 'Oldest bank balance retrieved ${formatSyncTime(dates.first)}. Banks may have updated earlier.',
              style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
          ],
          if (syncing || syncFailed || stale || missingDate) ...[
            const SizedBox(height: 12),
            BankAlert(
              message: syncing
                  ? 'Updating bank balances. Showing the last saved values until the import succeeds.'
                  : syncFailed
                  ? 'A bank update failed. Previous balances are still included; refresh or repair the connection in Accounts.'
                  : missingDate
                  ? 'Some bank balances have no retrieval date. These totals may be out of date.'
                  : 'Some bank balances were retrieved at least 48 hours ago. These totals may be out of date.',
              error: syncFailed,
            ),
          ],
        ],
      ),
    );
  }
}

class _Amount extends StatelessWidget {
  const _Amount({
    required this.label,
    required this.amount,
    required this.color,
    required this.valueKey,
  });
  final String label, valueKey;
  final int amount;
  final Color color;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 7),
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          formatMoney(amount),
          key: ValueKey(valueKey),
          style: const TextStyle(
            color: ink,
            fontSize: 23,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );
}
