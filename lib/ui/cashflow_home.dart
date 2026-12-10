import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import 'bank_connection_dialogs.dart';
import 'bank_diagnostics_dialog.dart';
import 'bank_connection_panel.dart';
import 'cashflow_chart.dart';
import 'spending_goals_panel.dart';
import 'category_spending_chart.dart';
import 'entry_dialogs.dart';
import 'net_worth_summary.dart';
import 'planning_page.dart';
import 'import_export_dialogs.dart';
import 'backup_dialogs.dart';
import 'rules_page.dart';
import 'insights_page.dart';
import 'tax_estimate_page.dart';
import 'integrity_page.dart';
import 'transaction_integrity_dialogs.dart';
import 'ofx_import_dialog.dart';
import 'ui_components.dart';
import 'storm_lantern.dart';

class CashflowHome extends StatefulWidget {
  const CashflowHome({super.key, required this.controller});
  final AppController controller;
  @override
  State<CashflowHome> createState() => _CashflowHomeState();
}

class _CashflowHomeState extends State<CashflowHome> {
  int _page = 0;
  final _search = TextEditingController();
  Timer? _searchTimer;
  final _scroll = ScrollController();
  static const _titles = [
    'Overview',
    'Transactions',
    'Accounts',
    'Planning',
    'Settings',
  ];
  static const _icons = [
    Icons.space_dashboard_outlined,
    Icons.swap_vert_rounded,
    Icons.account_balance_wallet_outlined,
    Icons.event_repeat_outlined,
    Icons.tune_rounded,
  ];
  AppController get c => widget.controller;
  String get _ownWorkspaceAction => c.bankEnvironment == 'sandbox'
      ? 'Open Sandbox workspace'
      : 'Use my own data';

  @override
  void initState() {
    super.initState();
    _search.text = c.search;
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _navigate(int value) {
    if (value == _page) return;
    setState(() => _page = value);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (value != 1) {
      _searchTimer?.cancel();
      _search.clear();
      if (c.search.isNotEmpty) c.setSearch('');
    }
  }

  Future<void> _addEntry() async {
    if (c.accounts.every((account) => account.isLinked)) {
      await showAccountDialog(context, c);
      if (!mounted || c.accounts.every((account) => account.isLinked)) return;
    }
    if (mounted) await showEntryDialog(context, c);
  }

  Future<void> _delete(LedgerEntry entry) async {
    final transfer = entry.transferGroupId != null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          transfer ? 'Delete this transfer?' : 'Delete this transaction?',
        ),
        content: Text(
          transfer
              ? 'Both sides of this ${formatMoney(entry.amountMinor.abs())} transfer will be removed and both account balances updated.'
              : '${entry.payee} · ${formatMoney(entry.amountMinor)}\n\nThis will remove the transaction and update its account balance. Supported changes can be undone in Check & history while their records remain unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        await c.deleteEntry(entry.id);
      } catch (error) {
        _snack(error.toString());
      }
    }
  }

  Future<void> _switchMode(bool demo) async {
    _searchTimer?.cancel();
    _search.clear();
    try {
      await c.switchDataMode(demo);
    } catch (error) {
      _snack(error.toString());
    }
  }

  void _snack(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final desktop = constraints.maxWidth >= 900;
        return Scaffold(
          backgroundColor: canvas,
          body: SafeArea(
            child: Row(
              children: [
                if (desktop) _sidebar(),
                Expanded(
                  child: Column(
                    children: [
                      if (!desktop) _mobileBrand(),
                      if (c.loading || c.searching)
                        const LinearProgressIndicator(
                          minHeight: 2,
                          color: teal,
                        ),
                      Expanded(
                        child: Scrollbar(
                          controller: _scroll,
                          thumbVisibility: desktop,
                          child: CustomScrollView(
                            controller: _scroll,
                            slivers: [
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  desktop ? 36 : 20,
                                  desktop ? 34 : 20,
                                  desktop ? 36 : 20,
                                  28,
                                ),
                                sliver: SliverList(
                                  delegate: SliverChildListDelegate([
                                    _pageHeader(),
                                    if (c.isRecoveredWorkspace) ...[
                                      const SizedBox(height: 18),
                                      _recoveredBanner(),
                                    ],
                                    if (c.isDemo &&
                                        !c.isRecoveredWorkspace) ...[
                                      const SizedBox(height: 22),
                                      _demoBanner(),
                                    ],
                                    if (!c.isDemo &&
                                        !c.isRecoveredWorkspace &&
                                        c.bankEnvironment == 'sandbox') ...[
                                      const SizedBox(height: 18),
                                      const BankAlert(
                                        message: 'PLAID SANDBOX · Simulated bank data in a separate test workspace. Your personal records stay separate.',
                                      ),
                                    ],
                                    if (c.error != null) ...[
                                      const SizedBox(height: 16),
                                      _errorBanner(),
                                    ],
                                    const SizedBox(height: 28),
                                    ...switch (_page) {
                                      0 => _overview(),
                                      1 => _transactionsHeader(),
                                      2 => _accounts(),
                                      3 => [PlanningPage(controller: c)],
                                      _ => _settings(),
                                    },
                                  ]),
                                ),
                              ),
                              if (_page == 1 &&
                                  !c.loading &&
                                  !c.searching &&
                                  c.entries.isNotEmpty)
                                SliverPadding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: desktop ? 36 : 20,
                                  ),
                                  sliver: SliverList.builder(
                                    itemCount: c.entries.length,
                                    itemBuilder: (context, index) => Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 20,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        border: Border(
                                          bottom: BorderSide(color: line),
                                          left: BorderSide(color: line),
                                          right: BorderSide(color: line),
                                        ),
                                      ),
                                      child: EntryTile(
                                        entry: c.entries[index],
                                        accountName: c.accountName(
                                          c.entries[index].accountId,
                                        ),
                                        onSplit:
                                            c.saving ||
                                                c.syncing ||
                                                c.entries[index].kind ==
                                                    FlowKind.transfer ||
                                                c.entries[index].isPending
                                            ? null
                                            : () => showTransactionSplitsDialog(
                                                context,
                                                c,
                                                c.entries[index],
                                              ),
                                        onMatch: c.saving || c.syncing
                                            ? null
                                            : c
                                                      .entries[index]
                                                      .matchedTransferId !=
                                                  null
                                            ? () => showIntegrityPage(
                                                context,
                                                c,
                                                initialTab: 1,
                                              )
                                            : c.entries[index].isPending ||
                                                  (c
                                                              .entries[index]
                                                              .transferGroupId !=
                                                          null &&
                                                      !c
                                                          .entries[index]
                                                          .isImported &&
                                                      !c
                                                          .entries[index]
                                                          .isCsvImported &&
                                                      !c
                                                          .entries[index]
                                                          .isOfxImported)
                                            ? null
                                            : () => showTransferMatchDialog(
                                                context,
                                                c,
                                                c.entries[index],
                                              ),
                                        onEdit:
                                            c.entries[index].kind ==
                                                    FlowKind.transfer &&
                                                !c.entries[index].isImported &&
                                                !c
                                                    .entries[index]
                                                    .isOfxImported &&
                                                !c.entries[index].isCsvImported
                                            ? null
                                            : () => showEntryDialog(
                                                context,
                                                c,
                                                entry: c.entries[index],
                                              ),
                                        onDelete:
                                            c.saving ||
                                                c
                                                        .entries[index]
                                                        .matchedTransferId !=
                                                    null ||
                                                c.entries[index].isImported
                                            ? null
                                            : () => _delete(c.entries[index]),
                                      ),
                                    ),
                                  ),
                                ),
                              if (_page == 1 &&
                                  !c.loading &&
                                  !c.searching &&
                                  c.hasMore)
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.all(22),
                                    child: Center(
                                      child: OutlinedButton.icon(
                                        onPressed:
                                            c.loadingMore ||
                                                c.loading ||
                                                c.searching
                                            ? null
                                            : c.loadMore,
                                        icon: c.loadingMore
                                            ? const SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              )
                                            : const Icon(Icons.expand_more),
                                        label: Text(
                                          c.loadingMore
                                              ? 'Loading…'
                                              : 'Load more transactions',
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              const SliverToBoxAdapter(
                                child: SizedBox(height: 32),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: desktop
              ? null
              : NavigationBar(
                  selectedIndex: _page,
                  onDestinationSelected: _navigate,
                  backgroundColor: Colors.white,
                  indicatorColor: const Color(0xFFDCEFE7),
                  destinations: List.generate(
                    _titles.length,
                    (index) => NavigationDestination(
                      icon: Icon(_icons[index]),
                      label: _titles[index],
                    ),
                  ),
                ),
        );
      },
    ),
  );

  Widget _sidebar() => Container(
    width: 220,
    color: ink,
    padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
    child: LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: IntrinsicHeight(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _brandMark(),
                    const SizedBox(width: 10),
                    const Text(
                      'Lantern',
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        letterSpacing: -.6,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Padding(
                  padding: EdgeInsets.only(left: 2),
                  child: Text(
                    'A little more clarity.',
                    style: TextStyle(color: Color(0xFF94A9AC), fontSize: 12),
                  ),
                ),
                const SizedBox(height: 48),
                const Padding(
                  padding: EdgeInsets.only(left: 12, bottom: 15),
                  child: Text(
                    'YOUR FINANCES',
                    style: TextStyle(
                      color: Color(0xFF8FA4A7),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.6,
                    ),
                  ),
                ),
                for (var i = 0; i < _titles.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: _page == i
                          ? const Color(0xFF2C434A)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _navigate(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 15,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _icons[i],
                                size: 21,
                                color: _page == i
                                    ? const Color(0xFF91D8C5)
                                    : const Color(0xFFA8B9BA),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  _titles[i],
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: _page == i
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: _page == i
                                        ? Colors.white
                                        : const Color(0xFFC0CDCE),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: const Color(0xFF223840),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.devices_rounded,
                        color: Color(0xFF91D8C5),
                        size: 20,
                      ),
                      SizedBox(height: 12),
                      Text(
                        'Right here, on your device.',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                          height: 1.5,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        'Your overview works offline.',
                        style: TextStyle(
                          color: Color(0xFFA8B9BA),
                          fontSize: 11,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                const Padding(
                  padding: EdgeInsets.only(left: 5),
                  child: Text(
                    'EARLY PREVIEW  /  0.5',
                    style: TextStyle(
                      color: Color(0xFF839C9E),
                      fontSize: 10,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _brandMark() => Tooltip(
    message: 'Play with the storm lantern',
    child: Semantics(
      button: true,
      label: 'Play with the storm lantern',
      child: InkWell(
        onTap: () => showStormLanternDialog(context),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/branding/lantern-icon.png',
              width: 32,
              height: 32,
              excludeFromSemantics: true,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _mobileBrand() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 14, 0),
    child: Row(
      children: [
        _brandMark(),
        const SizedBox(width: 10),
        const Text(
          'Lantern',
          style: TextStyle(
            color: ink,
            fontSize: 21,
            letterSpacing: -.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const Spacer(),
        IconButton(
          tooltip: 'Refresh accounts and transactions',
          onPressed: c.loading || c.syncing ? null : c.refreshFromSource,
          icon: const Icon(Icons.refresh_rounded, size: 21, color: muted),
        ),
      ],
    ),
  );

  Widget _pageHeader() => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 600) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _titles[_page],
                    style: const TextStyle(
                      fontSize: 25,
                      letterSpacing: -.7,
                      fontWeight: FontWeight.w700,
                      color: ink,
                    ),
                  ),
                ),
                if (_page < 3) ...[
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    key: const ValueKey('add-primary'),
                    onPressed: c.loading || c.saving
                        ? null
                        : _page == 2
                        ? () => showAccountDialog(context, c)
                        : _addEntry,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(_page == 2 ? 'Account' : 'Add'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(switch (_page) {
              0 => 'A clear view of money in and money out.',
              1 => 'Find and organize your transactions.',
              2 => 'Current balances across your accounts.',
              3 => 'Plan upcoming bills and paychecks.',
              _ => 'Your local workspace and preferences.',
            }, style: const TextStyle(color: muted, height: 1.5, fontSize: 12)),
          ],
        );
      }
      final action = _page < 2
          ? FilledButton.icon(
              key: const ValueKey('add-primary'),
              onPressed: c.loading || c.saving ? null : _addEntry,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add transaction'),
            )
          : _page == 2
          ? FilledButton.icon(
              key: const ValueKey('add-primary'),
              onPressed: c.loading || c.saving
                  ? null
                  : () => showAccountDialog(context, c),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add account'),
            )
          : null;
      final title = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            switch (_page) {
              0 => 'YOUR MONEY, AT A GLANCE',
              1 => 'THE DETAILS BEHIND THE NUMBERS',
              2 => 'EVERY ACCOUNT, ONE PLACE',
              3 => 'A LOOK AT WHAT COMES NEXT',
              _ => 'MAKE YOURSELF AT HOME',
            },
            style: const TextStyle(
              fontSize: 10,
              letterSpacing: 1.6,
              fontWeight: FontWeight.w700,
              color: muted,
            ),
          ),
          const SizedBox(height: 9),
          Text(
            _titles[_page],
            style: const TextStyle(
              fontSize: 32,
              letterSpacing: -1,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
          const SizedBox(height: 7),
          Text(switch (_page) {
            0 => 'See what came in, what went out, and what stayed.',
            1 => 'Find, add, and organize your everyday money movements.',
            2 => 'Bank-reported and manual balances across your accounts.',
            3 => 'Recurring plans and an estimate of your future cash.',
            _ => 'Local data, sample mode, and what comes next.',
          }, style: const TextStyle(color: muted, height: 1.5, fontSize: 13)),
        ],
      );
      if (constraints.maxWidth < 650) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            if (action != null) ...[const SizedBox(height: 18), action],
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: title),
          if (action != null) ...[const SizedBox(width: 16), action],
        ],
      );
    },
  );

  Widget _demoBanner() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
    decoration: BoxDecoration(
      color: const Color(0xFFEAF2EB),
      border: Border.all(color: const Color(0xFFD7E5D8)),
      borderRadius: BorderRadius.circular(12),
    ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 540) {
          return Row(
            children: [
              const Icon(Icons.science_outlined, color: teal, size: 18),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Sample data',
                      style: TextStyle(
                        color: ink,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'No banks connected',
                      style: TextStyle(color: muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: c.loading || c.saving
                    ? null
                    : () => _switchMode(false),
                child: const Text(
                  'Use my data',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          );
        }
        final label = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.science_outlined, color: teal, size: 19),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'You’re exploring sample data. No bank accounts are connected.',
                style: TextStyle(color: ink, fontSize: 12, height: 1.5),
              ),
            ),
          ],
        );
        final button = TextButton(
          onPressed: c.loading || c.saving || c.syncing
              ? null
              : () => _switchMode(false),
          child: Text(
            _ownWorkspaceAction,
            style: const TextStyle(fontSize: 12),
          ),
        );
        return Row(
          children: [
            Expanded(child: label),
            const SizedBox(width: 12),
            button,
          ],
        );
      },
    ),
  );

  Widget _errorBanner() => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: const Color(0xFFFFEDE9),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.error_outline, color: Color(0xFFB3261E), size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            c.error!,
            style: const TextStyle(color: Color(0xFF8F2720), height: 1.4),
          ),
        ),
        IconButton(
          tooltip: 'Dismiss error',
          onPressed: c.clearError,
          icon: const Icon(Icons.close, size: 17),
        ),
      ],
    ),
  );

  Widget _filters() => LayoutBuilder(
    builder: (context, constraints) {
      final narrow = constraints.maxWidth < 340;
      final compact = constraints.maxWidth < 600;
      final compactWidth = (constraints.maxWidth - 12) / 2;
      return Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          SizedBox(
            width: narrow
                ? constraints.maxWidth
                : compact
                ? compactWidth
                : 185,
            child: DropdownButtonFormField<ReportPeriod>(
              key: ValueKey(c.period),
              initialValue: c.period,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Date range',
                prefixIcon: compact
                    ? null
                    : const Icon(Icons.calendar_today_outlined, size: 18),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 16,
                ),
              ),
              items: ReportPeriod.values
                  .map(
                    (period) => DropdownMenuItem(
                      value: period,
                      child: Text(
                        periodLabel(period),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: c.loading ? null : (value) => c.setPeriod(value!),
            ),
          ),
          SizedBox(
            width: narrow
                ? constraints.maxWidth
                : compact
                ? compactWidth
                : math.min(240, constraints.maxWidth - 197),
            child: DropdownButtonFormField<String>(
              key: ValueKey('${c.isDemo}:${c.accountId}:${c.accounts.length}'),
              initialValue: c.accountId ?? '',
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Account',
                prefixIcon: compact
                    ? null
                    : const Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 18,
                      ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 16,
                ),
              ),
              items: [
                const DropdownMenuItem(
                  value: '',
                  child: Text('All accounts', style: TextStyle(fontSize: 13)),
                ),
                ...c.accounts.map(
                  (account) => DropdownMenuItem(
                    value: account.id,
                    child: Text(
                      account.name,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              ],
              onChanged: c.loading
                  ? null
                  : (value) => c.setAccount(value == '' ? null : value),
            ),
          ),
        ],
      );
    },
  );

  Widget _loadingView() => const Surface(
    child: SizedBox(
      height: 180,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2, color: teal),
            ),
            SizedBox(height: 16),
            Text(
              'Updating this view…',
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _reviewNotice() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      BankAlert(
        message:
            '${c.report.reviewCount} bank ${c.report.reviewCount == 1 ? 'transaction needs' : 'transactions need'} classification. Income and spending totals exclude ${c.report.reviewCount == 1 ? 'it' : 'them'} until reviewed. Look for “Needs review” in Transactions.',
      ),
      if (_page != 1)
        TextButton(
          onPressed: () => _navigate(1),
          child: const Text('Review transactions'),
        ),
    ],
  );

  Widget _recoveredBanner() => Surface(
    padding: 18,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'RECOVERED ${c.workspaceKind.toUpperCase()} WORKSPACE · OFFLINE COPY',
          style: const TextStyle(
            color: ink,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          c.workspaceKind == 'sample' || c.workspaceKind == 'sandbox'
              ? 'This backup contains fictional or simulated data. Your main workspace is preserved separately. Bank sync is disabled in this copy.'
              : 'Your main workspace is preserved separately. This restored copy does not connect to banks; saved bank balances may be out of date.',
          style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: c.saving || c.loading || c.syncing
              ? null
              : () => _switchMode(false),
          child: const Text('Return to main workspace'),
        ),
      ],
    ),
  );

  String _bankRemovalLabel(String id) {
    final labels = c.authorizedBankConnections;
    final name = labels[id] ?? c.bankConnectionName(id);
    final matching = labels.entries
        .where((entry) => entry.value == name)
        .toList();
    if (matching.length < 2) return name;
    return name +
        ' · Connection ' +
        (matching.indexWhere((entry) => entry.key == id) + 1).toString();
  }

  Widget _bankPanel() => c.isRecoveredWorkspace
      ? const SizedBox.shrink()
      : BankConnectionPanel(
          isDemo: c.isDemo,
          encrypted: c.databaseEncrypted,
          configured: c.backendConfigured,
          linked: c.bankLinked,
          pendingConnection: c.hasPendingBankConnection,
          syncing: c.syncing,
          busy: c.saving || c.loading,
          now: c.now,
          backendAddress: c.backendUrl,
          managedLocally: c.usesLocalBankService,
          environment: c.bankEnvironment,
          lastSuccess: c.lastBankSync,
          error: c.bankSyncError,
          warnings: c.syncWarnings,
          onConfigure: () => showBackendSetupDialog(context, c),
          onBegin: () => beginBankConnection(context, c),
          onComplete: () => completeBankConnection(context, c),
          onReconnect: () => showBankReconnectDialog(context, c),
          onManage: () => showBankConnectionsDialog(
            context,
            c,
            diagnose: (id) => showBankDiagnosticsDialog(context, c, id),
          ),
          connections: [
            for (final entry in c.authorizedBankConnections.entries)
              BankConnectionPanelEntry(id: entry.key, name: entry.value),
          ],
          onDisconnectBank: (id) => confirmSingleBankDisconnect(
            context,
            c,
            id,
            _bankRemovalLabel(id),
            excluded: c.isBankConnectionExcluded(id),
          ),
          onSync: () async {
            try {
              await c.syncBanks(force: true);
            } catch (_) {
              _snack(
                c.bankSyncError ?? 'Bank refresh failed. Your saved transactions remain available.',
              );
            }
          },
          onDisconnect: () => confirmBankDisconnect(context, c),
          onCancelPending: () => confirmCancelBankSetup(context, c),
          onUsePersonal: () => _switchMode(false),
        );

  List<Widget> _overview() {
    if (c.loading) {
      return [
        _netWorth(),
        const SizedBox(height: 22),
        _filters(),
        const SizedBox(height: 20),
        _loadingView(),
      ];
    }
    return [
      _netWorth(),
      const SizedBox(height: 14),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('open-insights'),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => InsightsPage(controller: c)),
            ),
            icon: const Icon(Icons.insights_outlined),
            label: const Text('Explore insights & history'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('open-tax-estimate'),
            onPressed: c.saving
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => TaxEstimatePage(controller: c),
                    ),
                  ),
            icon: const Icon(Icons.calculate_outlined),
            label: const Text('Tax estimate'),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _filters(),
      const SizedBox(height: 20),
      if (c.report.reviewCount > 0) ...[
        _reviewNotice(),
        const SizedBox(height: 18),
      ],
      LayoutBuilder(
        builder: (context, constraints) {
          final cards = [
            MetricCard(
              label: 'Money in',
              amountMinor: c.report.incomeMinor,
              icon: Icons.south_west_rounded,
              caption: 'Posted income, after reversals',
            ),
            MetricCard(
              label: 'Money out',
              amountMinor: c.report.expenseMinor,
              icon: Icons.north_east_rounded,
              color: orange,
              caption: 'Posted spending, after refunds',
            ),
            MetricCard(
              label: 'Net cash flow',
              amountMinor: c.report.netMinor,
              icon: Icons.waves_rounded,
              featured: true,
              caption: 'Income minus spending',
            ),
          ];
          if (constraints.maxWidth < 650) {
            return Column(
              children: [
                if (constraints.maxWidth >= 330)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: cards[0]),
                      const SizedBox(width: 12),
                      Expanded(child: cards[1]),
                    ],
                  )
                else ...[
                  cards[0],
                  const SizedBox(height: 12),
                  cards[1],
                ],
                const SizedBox(height: 12),
                cards[2],
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                Expanded(child: cards[i]),
                if (i < cards.length - 1) const SizedBox(width: 16),
              ],
            ],
          );
        },
      ),
      const SizedBox(height: 22),
      CashflowChart(
        report: c.report,
        range: DateRange.forPeriod(c.period, c.now),
        now: c.now,
      ),
      const SizedBox(height: 22),
      SpendingGoalsPanel(
        summary: c.spendingGoals,
        loading: c.spendingGoalsLoading,
        disabled: c.saving || c.syncing,
        error: c.spendingGoalsError,
        onRetry: c.loadSpendingGoals,
        onSave: c.saveSpendingGoal,
        onDelete: c.deleteSpendingGoal,
      ),
      const SizedBox(height: 22),
      LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 800) {
            return Column(
              children: [_categories(), const SizedBox(height: 22), _recent()],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 4, child: _categories()),
              const SizedBox(width: 22),
              Expanded(flex: 6, child: _recent()),
            ],
          );
        },
      ),
      const SizedBox(height: 18),
      Text(
        '${c.report.pendingCount} pending ${c.report.pendingCount == 1 ? 'entry' : 'entries'} excluded from totals. Transfers between your accounts are excluded too.',
        style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
      ),
    ];
  }

  Widget _categories() => CategorySpendingChart(
    categories: c.report.categories,
    netExpenseMinor: c.report.expenseMinor,
  );

  Widget _recent() => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          'Recent activity',
          action: TextButton(
            onPressed: () => _navigate(1),
            child: const Text('View all', style: TextStyle(fontSize: 12)),
          ),
        ),
        const SizedBox(height: 8),
        if (c.entries.isEmpty)
          EmptyState(
            title: 'No transactions yet',
            message:
                'Add an account and your first transaction to get started.',
            action: OutlinedButton(
              onPressed: _addEntry,
              child: const Text('Add transaction'),
            ),
          ),
        for (var i = 0; i < math.min(c.entries.length, 5); i++) ...[
          EntryTile(
            entry: c.entries[i],
            accountName: c.accountName(c.entries[i].accountId),
            compact: true,
          ),
          if (i < math.min(c.entries.length, 5) - 1)
            const Divider(height: 1, color: line),
        ],
      ],
    ),
  );

  List<Widget> _transactionsHeader() => [
    _filters(),
    const SizedBox(height: 12),
    Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('transaction-category-rules'),
          onPressed: c.saving || c.syncing || c.loading
              ? null
              : () => showCategoryRulesPage(context, c),
          icon: const Icon(Icons.rule_outlined, size: 18),
          label: const Text('Category rules'),
        ),
        OutlinedButton.icon(
          onPressed: c.saving || c.syncing
              ? null
              : () => showIntegrityPage(context, c, initialTab: 2),
          icon: const Icon(Icons.history),
          label: const Text('Change history'),
        ),
        OutlinedButton.icon(
          onPressed: c.saving || c.syncing || c.loading
              ? null
              : () => showOfxImportDialog(context, c),
          icon: const Icon(Icons.description_outlined),
          label: const Text('Import OFX / QFX'),
        ),
        OutlinedButton.icon(
          onPressed: c.saving || c.syncing || c.loading
              ? null
              : () => showCsvImportDialog(context, c),
          icon: const Icon(Icons.file_upload_outlined, size: 18),
          label: const Text('Import CSV'),
        ),
        OutlinedButton.icon(
          onPressed: c.saving || c.syncing || c.loading
              ? null
              : () async {
                  _searchTimer?.cancel();
                  await c.setSearch(_search.text);
                  if (mounted) await exportTransactionsCsv(context, c);
                },
          icon: const Icon(Icons.file_download_outlined, size: 18),
          label: const Text('Export CSV'),
        ),
      ],
    ),
    const SizedBox(height: 18),
    LayoutBuilder(
      builder: (context, constraints) {
        final search = TextField(
          controller: _search,
          decoration: InputDecoration(
            hintText: 'Search payee, category, or note',
            prefixIcon: const Icon(Icons.search_rounded, size: 21),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _searchTimer?.cancel();
                      _search.clear();
                      c.setSearch('');
                      setState(() {});
                    },
                    icon: const Icon(Icons.close, size: 18),
                  ),
          ),
          onChanged: (value) {
            setState(() {});
            _searchTimer?.cancel();
            _searchTimer = Timer(
              const Duration(milliseconds: 250),
              () => c.setSearch(value),
            );
          },
        );
        final transfer = OutlinedButton.icon(
          onPressed: c.loading || c.saving
              ? null
              : () async {
                  if (c.accounts.where((account) => !account.isLinked).length <
                      2) {
                    _snack(
                      'Manual transfers need two manual accounts. For imported bank payments, edit the transaction and classify it as a transfer.',
                    );
                    return;
                  }
                  await showTransferDialog(context, c);
                },
          icon: const Icon(Icons.swap_horiz, size: 20),
          label: const Text('Transfer money'),
        );
        if (constraints.maxWidth < 600) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [search, const SizedBox(height: 12), transfer],
          );
        }
        return Row(
          children: [
            Expanded(child: search),
            const SizedBox(width: 14),
            transfer,
          ],
        );
      },
    ),
    const SizedBox(height: 18),
    if (!c.loading && c.report.reviewCount > 0) ...[
      _reviewNotice(),
      const SizedBox(height: 16),
    ],
    if (c.loading || c.searching)
      _loadingView()
    else ...[
      Text(
        '${c.entries.length}${c.hasMore ? '+' : ''} ${c.entries.length == 1 ? 'transaction' : 'transactions'} · Newest first',
        style: const TextStyle(color: muted, fontSize: 12),
      ),
      if (c.entries.isEmpty)
        Surface(
          child: EmptyState(
            title: c.search.isEmpty
                ? 'No transactions in this view'
                : 'No matching transactions',
            message: c.search.isEmpty
                ? 'Try another date range or add a transaction.'
                : 'Try a different payee, category, or note.',
          ),
        ),
    ],
  ];

  Widget _netWorth() => NetWorthCard(
    summary: c.netWorth,
    accounts: c.accounts,
    now: c.now,
    syncing: c.bankLinked && c.syncing,
    syncFailed: c.bankLinked && c.bankSyncError != null,
  );

  List<Widget> _accounts() => [
    _netWorth(),
    const SizedBox(height: 14),
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        key: const ValueKey('open-integrity'),
        onPressed: c.saving || c.syncing
            ? null
            : () => showIntegrityPage(context, c),
        icon: const Icon(Icons.fact_check_outlined),
        label: const Text('Check statements & transfers'),
      ),
    ),
    const SizedBox(height: 24),
    _bankPanel(),
    const SizedBox(height: 24),
    if (c.accounts.isEmpty)
      Surface(
        child: EmptyState(
          title: 'A place for your money',
          message: 'Connect a bank above or add a manual account. Optional assets and debts can also contribute to your net worth.',
          icon: Icons.account_balance_wallet_outlined,
          action: FilledButton(
            onPressed: () => showAccountDialog(context, c),
            child: const Text('Add your first account'),
          ),
        ),
      ),
    for (final account in c.accounts)
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Surface(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final details = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEAF2EB),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(
                      accountKindIcon(account.kind),
                      color: teal,
                      size: 23,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          account.name,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${accountKindLabel(account.kind)}${account.institution.isEmpty ? '' : ' · ${account.institution}'}',
                          style: const TextStyle(color: muted, fontSize: 12),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          account.isLinked
                              ? 'Bank account · ${account.reportedBalanceAt == null ? 'Retrieval date unavailable' : 'Bank balance retrieved ${formatSyncTime(account.reportedBalanceAt!)}'}'
                              : 'Manual account · Saved balance plus posted activity',
                          style: const TextStyle(color: muted, fontSize: 12),
                        ),
                        if (account.isLinked) ...[
                          if (account.availableBalanceMinor != null) ...[
                            const SizedBox(height: 7),
                            Text(
                              '${account.kind == AccountKind.creditCard ? 'Available credit' : 'Available balance'} ${formatMoney(account.availableBalanceMinor!)}',
                              style: const TextStyle(
                                color: muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                          const SizedBox(height: 7),
                          Text(
                            'Recorded activity balance ${formatMoney(account.ledgerBalanceMinor)} · Imported history may be incomplete.',
                            style: const TextStyle(
                              color: muted,
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                          if (account.needsReview) ...[
                            const SizedBox(height: 7),
                            const Text(
                              'Some transactions need classification.',
                              style: TextStyle(color: orange, fontSize: 12),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ],
              );
              final balance = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    account.isLinked
                        ? 'BANK-REPORTED BALANCE'
                        : 'CURRENT SAVED BALANCE',
                    style: const TextStyle(
                      color: muted,
                      fontSize: 10,
                      letterSpacing: .7,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    formatMoney(account.balanceMinor),
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: ink,
                      letterSpacing: -.5,
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      c.setAccount(account.id);
                      _navigate(1);
                    },
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      alignment: Alignment.centerLeft,
                    ),
                    child: const Text(
                      'View transactions',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  if (!account.isLinked)
                    TextButton.icon(
                      key: ValueKey('update-balance-${account.id}'),
                      onPressed: c.saving || c.loading
                          ? null
                          : () => showAccountBalanceDialog(context, c, account),
                      icon: const Icon(Icons.edit_outlined, size: 15),
                      label: const Text(
                        'Update balance',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        alignment: Alignment.centerLeft,
                      ),
                    ),
                  TextButton.icon(
                    onPressed: c.saving || c.syncing
                        ? null
                        : () => showReconciliationDialog(
                            context,
                            c,
                            accountId: account.id,
                          ),
                    icon: const Icon(Icons.fact_check_outlined, size: 15),
                    label: const Text(
                      'Check statement',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              );
              if (constraints.maxWidth < 550) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [details, const SizedBox(height: 20), balance],
                );
              }
              return Row(
                children: [
                  Expanded(child: details),
                  const SizedBox(width: 24),
                  balance,
                ],
              );
            },
          ),
        ),
      ),
  ];

  List<Widget> _settings() => [
    Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            'Your workspace',
            subtitle: 'Personal, Sandbox, and sample data live in separate databases.',
          ),
          const SizedBox(height: 20),
          Text(
            c.isRecoveredWorkspace
                ? 'Recovered ${c.workspaceKind} workspace'
                : c.isDemo
                ? 'Sample workspace'
                : c.bankEnvironment == 'sandbox'
                ? 'Sandbox workspace'
                : 'Personal workspace',
            style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            c.isRecoveredWorkspace
                ? 'This restored copy is separate from your main workspace and stays offline. Use the banner above to return to your main data.'
                : c.isDemo
                ? c.bankEnvironment == 'sandbox'
                      ? 'Explore the fictional sample records here. Open Sandbox to try simulated bank imports in its own database.'
                      : 'Experiment freely here. Switching to your own data opens a separate, empty workspace on first use.'
                : c.bankEnvironment == 'sandbox'
                ? 'This workspace is for simulated bank activity and test entries. Connect a Production service in Connector settings to open your personal database. Both workspaces keep their records when you switch.'
                : 'Your personal accounts and transactions are saved on this device. Connecting a Sandbox service opens a separate test database and preserves these records.',
            style: const TextStyle(color: muted, height: 1.6),
          ),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: c.loading || c.saving || c.syncing
                ? null
                : () => _switchMode(!c.isDemo),
            icon: Icon(
              c.isDemo ? Icons.person_outline : Icons.science_outlined,
            ),
            label: Text(c.isDemo ? _ownWorkspaceAction : 'Explore sample data'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('open-category-rules'),
            onPressed: c.loading || c.saving || c.syncing
                ? null
                : () => showCategoryRulesPage(context, c),
            icon: const Icon(Icons.rule_outlined, size: 18),
            label: const Text('Category rules'),
          ),
        ],
      ),
    ),
    const SizedBox(height: 20),
    Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle(
            'Stored on this device',
            subtitle: c.databaseEncrypted
                ? 'Encrypted local database'
                : c.isDemo
                ? 'Fictional sample database'
                : 'Local database · Encryption not active',
          ),
          const SizedBox(height: 18),
          Text(
            c.databaseEncrypted
                ? 'The active database is encrypted using a key protected on this device. Keep secure backups; a database file alone may not be recoverable if its device key is lost.'
                : c.isDemo
                ? 'This workspace contains fictional sample records. Your personal data is kept in a separate database.'
                : 'Bank linking is unavailable until encrypted storage is ready. Protect this device and keep backups of important records.',
            style: const TextStyle(color: muted, height: 1.6),
          ),
          const SizedBox(height: 20),
          const Text(
            'DATABASE LOCATION',
            style: TextStyle(
              color: muted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
            ),
          ),
          const SizedBox(height: 9),
          SelectableText(
            c.databasePath,
            style: const TextStyle(color: ink, fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: c.databasePath));
              _snack('Database path copied.');
            },
            icon: const Icon(Icons.copy_outlined, size: 17),
            label: const Text('Copy file path'),
          ),
        ],
      ),
    ),
    const SizedBox(height: 20),
    DataToolsPanel(controller: c),
    const SizedBox(height: 20),
    _bankPanel(),
    const SizedBox(height: 20),
    OutlinedButton.icon(
      onPressed: () => showStormLanternDialog(context),
      icon: const Icon(Icons.lightbulb_outline),
      label: const Text('Play with the storm lantern'),
    ),
    const SizedBox(height: 12),
    const Text(
      'Lantern · Early preview 0.5\nUSD accounts only in this version.',
      style: TextStyle(color: muted, fontSize: 12, height: 1.8),
    ),
  ];
}
