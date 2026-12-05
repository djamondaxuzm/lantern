import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/insight_models.dart';
import '../domain/models.dart';
import '../domain/schedule_models.dart';
import 'planning_page.dart';
import 'ui_components.dart';

class InsightsPage extends StatefulWidget {
  const InsightsPage({super.key, required this.controller});
  final AppController controller;
  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

class _InsightsPageState extends State<InsightsPage> {
  AppController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    c.retainInsights();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) c.loadInsights();
    });
  }

  @override
  void dispose() {
    c.releaseInsights();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) => Scaffold(
      backgroundColor: canvas,
      appBar: AppBar(
        title: const Text('Insights'),
        actions: [
          IconButton(
            tooltip: 'Refresh insights',
            onPressed: c.insightsLoading || c.loading || c.saving
                ? null
                : c.loadInsights,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Patterns, changes, and the balances you have actually recorded.',
                  style: TextStyle(color: muted, height: 1.5),
                ),
                const SizedBox(height: 18),
                _filters(),
                const SizedBox(height: 18),
                if (c.balanceHistoryError != null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: Text(
                      'The latest balance-history point could not be saved. Previously recorded history is still available; refresh to retry.',
                      style: TextStyle(color: orange, height: 1.5),
                    ),
                  ),
                if (c.insightsLoading || c.loading)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (c.insightsError != null)
                  Surface(
                    child: EmptyState(
                      title: 'Insights could not load',
                      message: 'Your saved transactions are unchanged. Retry when the database is ready.',
                      action: OutlinedButton(
                        onPressed: c.loadInsights,
                        child: const Text('Retry'),
                      ),
                    ),
                  )
                else if (c.insights case final bundle?) ...[
                  _comparison(bundle.comparison),
                  const SizedBox(height: 20),
                  _SnapshotCard(snapshots: bundle.snapshots, now: c.now),
                  const SizedBox(height: 20),
                  _DebtCard(accounts: c.accounts),
                  const SizedBox(height: 20),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final category = _GroupsCard(
                        title: 'By category',
                        groups: bundle.categories,
                        truncated: bundle.categoriesTruncated,
                        onSelect: (group) =>
                            _details(bundle, InsightDimension.category, group),
                      );
                      final merchant = _GroupsCard(
                        title: 'By merchant',
                        groups: bundle.merchants,
                        truncated: bundle.merchantsTruncated,
                        onSelect: (group) =>
                            _details(bundle, InsightDimension.merchant, group),
                      );
                      return constraints.maxWidth >= 760
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: category),
                                const SizedBox(width: 20),
                                Expanded(child: merchant),
                              ],
                            )
                          : Column(
                              children: [
                                category,
                                const SizedBox(height: 20),
                                merchant,
                              ],
                            );
                    },
                  ),
                  const SizedBox(height: 20),
                  _recurring(bundle),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _filters() => Wrap(
    spacing: 12,
    runSpacing: 12,
    children: [
      SizedBox(
        width: 170,
        child: DropdownButtonFormField<ReportPeriod>(
          key: ValueKey(c.period),
          initialValue: c.period,
          decoration: const InputDecoration(labelText: 'Cash-flow period'),
          items: ReportPeriod.values
              .map(
                (p) => DropdownMenuItem(value: p, child: Text(periodLabel(p))),
              )
              .toList(),
          onChanged: c.insightsLoading || c.loading || c.saving
              ? null
              : (value) async {
                  if (value != null) await c.setPeriod(value);
                },
        ),
      ),
      SizedBox(
        width: math.min(260, MediaQuery.sizeOf(context).width - 40),
        child: DropdownButtonFormField<String>(
          key: ValueKey(c.accountId),
          initialValue: c.accountId ?? '',
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Cash-flow account'),
          items: [
            const DropdownMenuItem(value: '', child: Text('All accounts')),
            ...c.accounts.map(
              (a) => DropdownMenuItem(
                value: a.id,
                child: Text(a.name, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          onChanged: c.insightsLoading || c.loading || c.saving
              ? null
              : (value) async {
                  await c.setAccount(value == '' ? null : value);
                },
        ),
      ),
    ],
  );

  Widget _comparison(CashflowComparison comparison) {
    final current = comparison.current, previous = comparison.previous;
    final cards = [
      _CompareAmount(
        label: 'Money in',
        value: current.incomeMinor,
        prior: previous?.incomeMinor,
        color: teal,
      ),
      _CompareAmount(
        label: 'Net spending',
        value: current.expenseMinor,
        prior: previous?.expenseMinor,
        color: orange,
      ),
      _CompareAmount(
        label: 'Net cash flow',
        value: current.netMinor,
        prior: previous?.netMinor,
        color: ink,
      ),
    ];
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            'Compared with the previous period',
            subtitle: previous == null
                ? 'All time has no finite previous period. Choose a dated period to compare.'
                : '${_rangeText(comparison.range)} versus ${_rangeText(comparison.previousRange!)}. Equal calendar-day counts; this is not a full previous month/year comparison.',
          ),
          const SizedBox(height: 20),
          LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth >= 650
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < cards.length; i++) ...[
                        if (i > 0) const SizedBox(width: 20),
                        Expanded(child: cards[i]),
                      ],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < cards.length; i++) ...[
                        if (i > 0) const Divider(height: 30),
                        cards[i],
                      ],
                    ],
                  ),
          ),
          const SizedBox(height: 18),
          Text(
            'Posted, classified income and expenses only. Refunds reduce spending; income reversals reduce income. Transfers are excluded. Imported history may not cover both periods completely; zero recorded activity does not prove no activity occurred.${current.pendingCount > 0 ? ' ${current.pendingCount} pending entries excluded.' : ''}${current.reviewCount > 0 ? ' ${current.reviewCount} entries need classification and are excluded.' : ''}',
            style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );
  }

  Future<void> _details(
    InsightsBundle bundle,
    InsightDimension dimension,
    InsightGroup group,
  ) => showDialog<void>(
    context: context,
    builder: (_) => _InsightDetailsDialog(
      controller: c,
      bundle: bundle,
      dimension: dimension,
      group: group,
    ),
  );

  Widget _recurring(InsightsBundle bundle) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle(
          'Possible recurring bills & income',
          subtitle: 'Suggestions from repeated posted activity in the last 1,100 days for the selected account. These are patterns, not confirmed obligations. No transactions or plans are created automatically.',
        ),
        if (bundle.recurringTruncated)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Only the 10,000 most recent eligible records were checked. Older patterns may be missing.',
              style: TextStyle(color: orange),
            ),
          ),
        if (bundle.recurring.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No sufficiently regular patterns yet. At least three posted occurrences with a consistent cadence are needed.',
              style: TextStyle(color: muted, height: 1.5),
            ),
          ),
        ...bundle.recurring.map((candidate) {
          final hasPlan =
              candidate.alreadyPlanned ||
              c.scheduledItems.any(
                (p) =>
                    insightMerchantKey(p.name) ==
                        insightMerchantKey(candidate.merchant) &&
                    p.kind == candidate.kind,
              );
          final account = c.accounts
              .where((a) => a.id == candidate.accountId)
              .firstOrNull;
          return Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  candidate.merchant,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '${scheduleFrequencyLabel(candidate.frequency)} · ${candidate.kind == FlowKind.income ? 'income' : 'expense'} · ${account?.name ?? 'Recorded account'}',
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
                const SizedBox(height: 6),
                Text(
                  '${formatMoney(candidate.latestAmountMinor)} latest${candidate.changeMinor == 0 ? '' : ' · ${_signedMoney(candidate.changeMinor)} versus prior occurrence'}',
                  style: TextStyle(
                    color:
                        candidate.changeMinor > 0 &&
                            candidate.kind == FlowKind.expense
                        ? orange
                        : ink,
                  ),
                ),
                if (hasPlan)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      'A plan with this name already exists. Review it in Planning before adding another.',
                      style: TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => _reviewCandidate(candidate, hasPlan),
                    icon: const Icon(Icons.manage_search, size: 18),
                    label: const Text('Review evidence'),
                  ),
                ),
                const Divider(height: 1),
              ],
            ),
          );
        }),
        if (bundle.recurring.length == 30)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Showing up to 30 recent patterns.',
              style: TextStyle(color: muted, fontSize: 12),
            ),
          ),
      ],
    ),
  );

  Future<void> _reviewCandidate(
    RecurringCandidate candidate,
    bool hasPlan,
  ) async {
    final workspace = c.databasePath;
    final account = c.accounts
        .where((a) => a.id == candidate.accountId)
        .firstOrNull;
    final create = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(candidate.merchant),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${scheduleFrequencyLabel(candidate.frequency)} is suggested by these ${candidate.evidence.length} actual occurrences. Confirm the amount and next date; timing or prices may change.',
                  style: const TextStyle(height: 1.5),
                ),
                const SizedBox(height: 14),
                ...candidate.evidence.map(
                  (entry) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      children: [
                        Expanded(child: Text(formatDate(entry.occurredOn))),
                        Text(formatMoney(entry.amountMinor.abs())),
                      ],
                    ),
                  ),
                ),
                const Divider(),
                Text(
                  'Suggested next date: ${formatDate(candidate.nextExpectedOn)}',
                ),
                if (candidate.planAnchorOn.isBefore(calendarDate(c.now)))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'The plan will retain ${formatDate(candidate.planAnchorOn)} as its calendar anchor so month-end or leap-day dates do not drift. Past occurrences never enter the forecast or create transactions.',
                      style: const TextStyle(
                        color: muted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  hasPlan
                      ? 'A plan with this name already exists. No duplicate will be added here.'
                      : account != null && !isLiquidAccount(account)
                      ? 'This charge is on a non-cash account. Choose a checking, savings, or cash account only if this represents a future cash payment. Do not forecast both a card purchase and the card payment that covers it.'
                      : 'Creating a plan only affects the forecast. It never adds a real transaction.',
                  style: const TextStyle(color: muted, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Close'),
          ),
          if (!hasPlan)
            FilledButton(
              onPressed: c.saving ? null : () => Navigator.pop(context, true),
              child: const Text('Review a new plan'),
            ),
        ],
      ),
    );
    if (create != true || !mounted) return;
    if (workspace != c.databasePath) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The workspace changed. Review the pattern again in the current workspace.',
          ),
        ),
      );
      return;
    }
    await showScheduledItemDialog(
      context,
      c,
      item: ScheduledItem(
        name: candidate.merchant,
        accountId: candidate.accountId,
        kind: candidate.kind,
        amountMinor: candidate.latestAmountMinor,
        frequency: candidate.frequency,
        firstDueOn: candidate.planAnchorOn,
        note:
            'Suggested from ${candidate.evidence.length} recorded occurrences. Next expected ${formatDate(candidate.nextExpectedOn)}; confirm timing and amount.',
      ),
    );
  }
}

class _CompareAmount extends StatelessWidget {
  const _CompareAmount({
    required this.label,
    required this.value,
    required this.prior,
    required this.color,
  });
  final String label;
  final int value;
  final int? prior;
  final Color color;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: muted, fontSize: 13)),
      const SizedBox(height: 6),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          formatMoney(value),
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 27,
            color: color,
          ),
        ),
      ),
      if (prior case final before?) ...[
        const SizedBox(height: 6),
        Text(
          'Previously ${formatMoney(before)}',
          style: const TextStyle(fontSize: 12, color: muted),
        ),
        Text(
          '${_signedMoney(value - before)} change',
          style: const TextStyle(fontSize: 12, color: ink),
        ),
      ],
    ],
  );
}

class _SnapshotCard extends StatelessWidget {
  const _SnapshotCard({required this.snapshots, required this.now});
  final List<NetWorthSnapshot> snapshots;
  final DateTime now;
  @override
  Widget build(BuildContext context) {
    final latest = snapshots.lastOrNull;
    final gaps = [
      for (var i = 1; i < snapshots.length; i++)
        insightDay(snapshots[i].day) - insightDay(snapshots[i - 1].day) - 1,
    ].fold<int>(0, (a, b) => a + b);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(
            'Recorded net worth',
            subtitle: 'All accounts, independent of the cash-flow filters. Each point is the latest balance snapshot captured that day. There is no reconstructed history.',
          ),
          const SizedBox(height: 16),
          if (latest == null)
            const Text(
              'History begins once Lantern records an account balance.',
              style: TextStyle(color: muted),
            )
          else ...[
            Text(
              formatMoney(latest.netMinor),
              style: const TextStyle(
                color: ink,
                fontSize: 30,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              'Assets ${formatMoney(latest.assetsMinor)} − debts ${formatMoney(latest.debtsMinor)}',
              style: const TextStyle(color: muted),
            ),
            const SizedBox(height: 8),
            Text(
              'Captured ${formatDate(latest.day)} · ${latest.accountCount} ${latest.accountCount == 1 ? 'account' : 'accounts'}',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            if (latest.staleBankCount > 0 ||
                now.difference(latest.capturedAt) >= const Duration(hours: 48))
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                  'This snapshot includes stale balances or has not been captured recently. Bank retrieval time is not a guarantee of a live institution balance.',
                  style: TextStyle(color: orange, fontSize: 12, height: 1.5),
                ),
              ),
            const SizedBox(height: 18),
            if (snapshots.length < 2)
              const Text(
                'Your next captured day will add another point. No earlier values are invented.',
                style: TextStyle(color: muted, height: 1.5),
              )
            else ...[
              Semantics(
                label:
                    'Net worth from ${formatDate(snapshots.first.day)} to ${formatDate(latest.day)}. ${snapshots.length} recorded days. $gaps days without a snapshot.',
                child: SizedBox(
                  height: 150,
                  child: CustomPaint(painter: _SnapshotPainter(snapshots)),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      formatDate(snapshots.first.day),
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                  ),
                  Text(
                    formatDate(latest.day),
                    style: const TextStyle(color: muted, fontSize: 11),
                  ),
                ],
              ),
              if (gaps > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '$gaps days have no snapshot. Lines stop across these gaps.',
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                ),
            ],
            Material(
              type: MaterialType.transparency,
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text(
                  'Recorded values',
                  style: TextStyle(fontSize: 14),
                ),
                subtitle: const Text(
                  'Latest 30 captured days',
                  style: TextStyle(fontSize: 12),
                ),
                children: snapshots.reversed
                    .take(30)
                    .map(
                      (point) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text(formatDate(point.day))),
                                Text(
                                  formatMoney(point.netMinor),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              'Assets ${formatMoney(point.assetsMinor)} · debts ${formatMoney(point.debtsMinor)} · ${point.accountCount} accounts${point.staleBankCount > 0 ? ' · stale bank data' : ''}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: muted,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
            const Text(
              'Account additions/removals, corrections, manual valuations, and older cached bank balances can change this series. It is not an investment-return calculation. Up to 3,660 recorded days are shown.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
          ],
        ],
      ),
    );
  }
}

class _SnapshotPainter extends CustomPainter {
  _SnapshotPainter(this.points);
  final List<NetWorthSnapshot> points;
  @override
  void paint(Canvas canvas, Size size) {
    final low = points.map((p) => p.netMinor).reduce(math.min),
        high = points.map((p) => p.netMinor).reduce(math.max);
    final span = math.max(1, high - low),
        first = insightDay(points.first.day),
        days = math.max(1, insightDay(points.last.day) - first);
    Offset position(NetWorthSnapshot p) => Offset(
      5 + (insightDay(p.day) - first) / days * (size.width - 10),
      size.height - 8 - (p.netMinor - low) / span * (size.height - 16),
    );
    final linePaint = Paint()
      ..color = teal
      ..strokeWidth = 2.5;
    if (low <= 0 && high >= 0) {
      final y = size.height - 8 - (0 - low) / span * (size.height - 16);
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()..color = line,
      );
    }
    for (var i = 0; i < points.length; i++) {
      if (i > 0 &&
          insightDay(points[i].day) - insightDay(points[i - 1].day) == 1)
        canvas.drawLine(
          position(points[i - 1]),
          position(points[i]),
          linePaint,
        );
      canvas.drawCircle(
        position(points[i]),
        3,
        Paint()..color = points[i].staleBankCount > 0 ? orange : teal,
      );
    }
  }

  @override
  bool shouldRepaint(_SnapshotPainter oldDelegate) =>
      oldDelegate.points != points;
}

class _DebtCard extends StatelessWidget {
  const _DebtCard({required this.accounts});
  final List<Account> accounts;
  @override
  Widget build(BuildContext context) {
    final debts = accounts
        .where(
          (a) =>
              a.balanceMinor < 0 ||
              a.kind == AccountKind.creditCard ||
              a.kind == AccountKind.liability,
        )
        .toList();
    final owed = accounts.fold<int>(
      0,
      (sum, a) => sum + (a.balanceMinor < 0 ? -a.balanceMinor : 0),
    );
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(
            'Current cards & debt',
            subtitle: 'Current saved balances across all accounts. Credit-card payments are transfers, not additional spending. No APR, payment deadline, or minimum payment is inferred.',
          ),
          const SizedBox(height: 14),
          Text(
            '${formatMoney(owed)} owed',
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: orange,
            ),
          ),
          if (debts.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text(
                'No negative balances or debt accounts recorded.',
                style: TextStyle(color: muted),
              ),
            ),
          ...debts.map(
            (account) => Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          account.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        account.balanceMinor < 0
                            ? '${formatMoney(-account.balanceMinor)} owed'
                            : '${formatMoney(account.balanceMinor)} credit',
                        style: TextStyle(
                          color: account.balanceMinor < 0 ? orange : teal,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '${accountKindLabel(account.kind)} · ${account.isLinked ? 'bank reported' : 'manual balance'}',
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                  if (account.reportedBalanceAt case final date?)
                    Text(
                      'Bank balance retrieved ${formatDate(date.toLocal())}',
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupsCard extends StatefulWidget {
  const _GroupsCard({
    required this.title,
    required this.groups,
    required this.truncated,
    required this.onSelect,
  });
  final String title;
  final List<InsightGroup> groups;
  final bool truncated;
  final ValueChanged<InsightGroup> onSelect;
  @override
  State<_GroupsCard> createState() => _GroupsCardState();
}

class _GroupsCardState extends State<_GroupsCard> {
  int _count = 8;
  @override
  void didUpdateWidget(_GroupsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groups != widget.groups) _count = 8;
  }

  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          widget.title,
          subtitle: 'Selected period/account. Tap a row to inspect the included transactions.',
        ),
        if (widget.groups.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 18),
            child: Text(
              'No posted, classified activity in this view.',
              style: TextStyle(color: muted),
            ),
          ),
        ...widget.groups
            .take(_count)
            .map(
              (group) => InkWell(
                onTap: () => widget.onSelect(group),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              group.label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: muted,
                            size: 18,
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'In ${formatMoney(group.incomeMinor)} · spent ${formatMoney(group.expenseMinor)}',
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                      Text(
                        '${group.count} transactions',
                        style: const TextStyle(color: muted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        if (_count < widget.groups.length)
          TextButton(
            onPressed: () => setState(() => _count += 12),
            child: const Text('Show more'),
          ),
        if (widget.truncated)
          const Text(
            'Top 100 groups by activity are shown; totals above include all groups.',
            style: TextStyle(color: muted, fontSize: 12),
          ),
      ],
    ),
  );
}

class _InsightDetailsDialog extends StatefulWidget {
  const _InsightDetailsDialog({
    required this.controller,
    required this.bundle,
    required this.dimension,
    required this.group,
  });
  final AppController controller;
  final InsightsBundle bundle;
  final InsightDimension dimension;
  final InsightGroup group;
  @override
  State<_InsightDetailsDialog> createState() => _InsightDetailsDialogState();
}

class _InsightDetailsDialogState extends State<_InsightDetailsDialog> {
  late final String _workspace = widget.controller.databasePath;
  List<InsightDetail> _rows = [];
  int _offset = 0;
  bool _busy = true, _more = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_workspace != widget.controller.databasePath)
        throw StateError('Workspace changed.');
      final page = await widget.controller.insightTransactions(
        dimension: widget.dimension,
        value: widget.group.value,
        range: widget.bundle.comparison.range,
        accountId: widget.bundle.accountId,
        offset: _offset,
      );
      if (_workspace != widget.controller.databasePath)
        throw StateError('Workspace changed.');
      if (mounted)
        setState(() {
          _rows = page.rows;
          _more = page.hasMore;
        });
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'These transactions could not load. Please retry.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.group.label),
    content: SizedBox(
      width: 500,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${_rangeText(widget.bundle.comparison.range)} · posted, classified activity',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            if (widget.dimension == InsightDimension.category)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Split purchases show only the amount allocated to this category, with the original total below.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
              ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(30),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null) ...[
              Text(_error!),
              TextButton(onPressed: _load, child: const Text('Retry')),
            ] else if (_rows.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No matching transactions remain.'),
              )
            else
              ..._rows.map(
                (row) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        row.entry.payee,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${formatDate(row.entry.occurredOn)} · ${row.entry.kind.name}',
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                      Text(
                        formatMoney(row.includedAmountMinor),
                        style: const TextStyle(color: ink),
                      ),
                      if (row.includedAmountMinor != row.entry.amountMinor)
                        Text(
                          'Original transaction ${formatMoney(row.entry.amountMinor)}',
                          style: const TextStyle(color: muted, fontSize: 12),
                        ),
                    ],
                  ),
                ),
              ),
            if (!_busy && _error == null)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: 'Previous page',
                    onPressed: _offset == 0
                        ? null
                        : () {
                            _offset -= 25;
                            _load();
                          },
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('Page ${_offset ~/ 25 + 1}'),
                  IconButton(
                    tooltip: 'Next page',
                    onPressed: _more
                        ? () {
                            _offset += 25;
                            _load();
                          }
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );
}

String _signedMoney(int value) =>
    value > 0 ? '+${formatMoney(value)}' : formatMoney(value);
String _rangeText(DateRange range) =>
    '${range.start == null ? 'Beginning' : formatDate(range.start!)}–${range.endExclusive == null ? 'present' : formatDate(insightDate(insightDay(range.endExclusive!) - 1))}';
