import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import '../domain/schedule_models.dart';
import 'bank_connection_panel.dart';
import 'cash_scenario_dialog.dart';
import 'tax_estimate_page.dart';
import 'entry_dialogs.dart';
import 'ui_components.dart';

class PlanningPage extends StatefulWidget {
  const PlanningPage({super.key, required this.controller});
  final AppController controller;
  @override
  State<PlanningPage> createState() => _PlanningPageState();
}

class _PlanningPageState extends State<PlanningPage> {
  int _days = 30;
  AppController get c => widget.controller;

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException
                  ? error.message
                  : 'The planning change could not be saved. Please retry.',
            ),
          ),
        );
    }
  }

  Future<void> _delete(ScheduledItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this plan?'),
        content: Text(
          'Remove ${item.name} and its skipped dates from planning? Your actual accounts and transactions stay unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete plan'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _act(() => c.deleteScheduledItem(item.id));
  }

  Future<void> _skip(ScheduledOccurrence occurrence) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Skip this occurrence?'),
        content: Text(
          'Exclude ${occurrence.item.name} on ${formatDate(occurrence.date)} from the forecast if it is already handled or will not happen. This does not create, pay, or change a transaction. You can restore it under Skipped dates.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep planned'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Skip occurrence'),
          ),
        ],
      ),
    );
    if (confirmed == true)
      await _act(
        () => c.skipScheduledOccurrence(occurrence.item.id, occurrence.date),
      );
  }

  @override
  Widget build(BuildContext context) {
    CashForecast? forecast;
    String? forecastError;
    try {
      forecast = buildCashForecast(
        accounts: c.accounts,
        items: c.scheduledItems,
        today: c.now,
        days: _days,
      );
    } on FormatException catch (error) {
      forecastError = error.message;
    }
    final liquid = c.accounts.where(isLiquidAccount).toList();
    final dated = liquid
        .where((account) => account.isLinked)
        .map((account) => account.reportedBalanceAt)
        .toList();
    final stale = dated.any(
      (date) =>
          date == null || c.now.difference(date) >= const Duration(hours: 48),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 16,
          runSpacing: 14,
          children: [
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 30, label: Text('30 days')),
                ButtonSegment(value: 90, label: Text('90 days')),
              ],
              selected: {_days},
              onSelectionChanged: (values) =>
                  setState(() => _days = values.single),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('planning-tax-estimate'),
                  onPressed: c.saving || c.loading
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => TaxEstimatePage(controller: c),
                          ),
                        ),
                  icon: const Icon(Icons.calculate_outlined, size: 18),
                  label: const Text('Tax estimate'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('try-cash-scenario'),
                  onPressed: c.saving || c.loading || liquid.isEmpty
                      ? null
                      : () => showCashScenarioDialog(
                          context,
                          accounts: c.accounts,
                          plans: c.scheduledItems,
                          asOf: c.now,
                          initialDays: _days,
                        ),
                  icon: const Icon(Icons.science_outlined, size: 18),
                  label: const Text('Try a what-if'),
                ),
                FilledButton.icon(
                  key: const ValueKey('add-plan'),
                  onPressed: c.saving || c.loading || liquid.isEmpty
                      ? null
                      : () => showScheduledItemDialog(context, c),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add plan'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          'A planning estimate, separate from actual transactions. Bills and paychecks never create ledger entries automatically. Skip any occurrence that is already reflected in today’s balance.',
          style: TextStyle(color: muted, height: 1.6, fontSize: 13),
        ),
        const SizedBox(height: 20),
        if (liquid.isEmpty) ...[
          Surface(
            child: EmptyState(
              title: 'Start with a cash account',
              message: 'Connect a checking or savings account, or add a manual checking, savings, or cash account. Credit limits and optional asset values are not spendable cash.',
              icon: Icons.account_balance_wallet_outlined,
              action: OutlinedButton(
                onPressed: () => showAccountDialog(context, c),
                child: const Text('Add manual account'),
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (forecastError != null) ...[
          BankAlert(message: forecastError, error: true),
          const SizedBox(height: 20),
        ],
        if (forecast != null && liquid.isNotEmpty) ...[
          _ForecastCard(forecast: forecast),
          const SizedBox(height: 12),
          if (stale || c.bankSyncError != null) ...[
            const BankAlert(
              message: 'Some bank balances may be stale or could not be refreshed. This estimate still starts from the last saved balances.',
            ),
            const SizedBox(height: 12),
          ],
          const Text(
            'Only saved checking, savings, and cash balances plus the plans shown here are included. Variable spending, unscheduled income, bank delays, and future valuation changes are not predicted. Same-day bills are applied before paychecks when estimating the low point.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 22),
          _upcoming(forecast),
          const SizedBox(height: 22),
        ],
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionTitle(
                'Your recurring plans',
                subtitle: 'Edit, pause, or remove plans without changing real transactions.',
              ),
              if (c.scheduledItems.isEmpty)
                const EmptyState(
                  title: 'What comes next?',
                  message: 'Add a recurring bill or paycheck to see how it may affect your available cash.',
                  icon: Icons.event_repeat_outlined,
                ),
              for (final item in c.scheduledItems)
                Padding(
                  padding: const EdgeInsets.only(top: 18),
                  child: _planTile(item),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _upcoming(CashForecast forecast) {
    final upcoming = forecast.occurrences
        .where(
          (occurrence) =>
              DateTime.utc(
                    occurrence.date.year,
                    occurrence.date.month,
                    occurrence.date.day,
                  )
                  .difference(DateTime.utc(c.now.year, c.now.month, c.now.day))
                  .inDays <
              14,
        )
        .take(12)
        .toList();
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            'Coming up in 14 days',
            subtitle: 'Planned dates only; a listed bill is not evidence that it is unpaid.',
          ),
          if (upcoming.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 20),
              child: Text(
                'No active planned occurrences in the next 14 days.',
                style: TextStyle(color: muted, height: 1.5),
              ),
            ),
          for (final occurrence in upcoming)
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    occurrence.item.kind == FlowKind.income
                        ? Icons.south_west_rounded
                        : Icons.north_east_rounded,
                    size: 18,
                    color: occurrence.item.kind == FlowKind.income
                        ? teal
                        : orange,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          occurrence.item.name,
                          style: const TextStyle(
                            color: ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '${formatDate(occurrence.date)} · ${c.accountName(occurrence.item.accountId)}',
                          style: const TextStyle(
                            color: muted,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          formatMoney(occurrence.signedAmountMinor),
                          style: TextStyle(
                            color: occurrence.item.kind == FlowKind.income
                                ? teal
                                : orange,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Planned occurrence actions',
                    enabled: !c.saving,
                    onSelected: (_) => _skip(occurrence),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'skip',
                        child: Text('Skip occurrence'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (forecast.occurrences
                  .where(
                    (occurrence) => occurrence.date.isBefore(
                      DateTime(c.now.year, c.now.month, c.now.day + 14),
                    ),
                  )
                  .length >
              12)
            const Padding(
              padding: EdgeInsets.only(top: 14),
              child: Text(
                'Showing the next 12 occurrences; all planned occurrences still count in the estimate.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _planTile(ScheduledItem item) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(
        item.enabled ? Icons.event_repeat_outlined : Icons.pause_circle_outline,
        color: item.enabled ? teal : muted,
        size: 22,
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.name,
              style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 5),
            Text(
              '${item.kind == FlowKind.income ? 'Income' : 'Bill'} · ${formatMoney(item.amountMinor)} · ${scheduleFrequencyLabel(item.frequency)}${item.enabled ? '' : ' · Paused'}',
              style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 4),
            Text(
              '${c.accountName(item.accountId)} · Starts ${formatDate(item.firstDueOn)}${item.endsOn == null ? '' : ' · Ends ${formatDate(item.endsOn!)}'}',
              style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
          ],
        ),
      ),
      PopupMenuButton<String>(
        tooltip: 'Plan actions',
        enabled: !c.saving,
        onSelected: (action) {
          switch (action) {
            case 'edit':
              showScheduledItemDialog(context, c, item: item);
            case 'pause':
              _act(
                () =>
                    c.saveScheduledItem(item.copyWith(enabled: !item.enabled)),
              );
            case 'skips':
              _showSkipped(context, c, item.id);
            case 'delete':
              _delete(item);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'edit', child: Text('Edit plan')),
          PopupMenuItem(
            value: 'pause',
            child: Text(item.enabled ? 'Pause plan' : 'Resume plan'),
          ),
          if (item.skippedOn.isNotEmpty)
            const PopupMenuItem(value: 'skips', child: Text('Skipped dates')),
          const PopupMenuItem(value: 'delete', child: Text('Delete plan')),
        ],
      ),
    ],
  );
}

class _ForecastCard extends StatelessWidget {
  const _ForecastCard({required this.forecast});
  final CashForecast forecast;
  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          'Estimated cash ahead',
          subtitle:
              '${formatDate(forecast.startsOn)} – ${formatDate(forecast.endsOn)} · Includes today',
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 28,
          runSpacing: 18,
          children: [
            _number('Starting cash', forecast.openingMinor),
            _number(
              'Projected end',
              forecast.endingMinor,
              valueKey: 'forecast-ending',
            ),
            _number(
              'Lowest estimate',
              forecast.lowestMinor,
              valueKey: 'forecast-lowest',
            ),
          ],
        ),
        const SizedBox(height: 20),
        Semantics(
          label:
              'Projected cash starts at ${formatMoney(forecast.openingMinor)} and ends at ${formatMoney(forecast.endingMinor)}. Lowest estimate ${formatMoney(forecast.lowestMinor)} on ${formatDate(forecast.lowestOn)}.',
          child: SizedBox(
            height: 130,
            width: double.infinity,
            child: CustomPaint(
              painter: _ForecastPainter([
                forecast.openingMinor,
                ...forecast.points.map((point) => point.balanceMinor),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Planned in ${formatMoney(forecast.incomeMinor)} · Planned out ${formatMoney(forecast.expenseMinor)}',
          style: const TextStyle(color: muted, height: 1.5, fontSize: 12),
        ),
        if (forecast.lowestMinor < 0) ...[
          const SizedBox(height: 14),
          BankAlert(
            message:
                'Cash may fall below zero around ${formatDate(forecast.lowestOn)}. Review the timing and amount of your plans.',
            error: true,
          ),
        ],
      ],
    ),
  );

  Widget _number(String label, int amount, {String? valueKey}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: muted, fontSize: 12)),
      const SizedBox(height: 6),
      Text(
        formatMoney(amount),
        key: valueKey == null ? null : ValueKey(valueKey),
        style: TextStyle(
          color: amount < 0 ? orange : ink,
          fontSize: 23,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

class _ForecastPainter extends CustomPainter {
  const _ForecastPainter(this.values);
  final List<int> values;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final minimum = math.min(0, values.reduce(math.min));
    final maximum = math.max(0, values.reduce(math.max));
    final span = math.max(1, maximum - minimum).toDouble();
    double y(int value) => maximum == minimum
        ? size.height / 2
        : 8 + (maximum - value) / span * (size.height - 16);
    final base = y(0);
    canvas.drawLine(
      Offset(0, base),
      Offset(size.width, base),
      Paint()
        ..color = line
        ..strokeWidth = 1,
    );
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = i * size.width / (values.length - 1);
      if (i == 0) {
        path.moveTo(x, y(values[i]));
      } else {
        path.lineTo(x, y(values[i]));
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = teal
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_ForecastPainter oldDelegate) =>
      values != oldDelegate.values;
}

Future<void> showScheduledItemDialog(
  BuildContext context,
  AppController controller, {
  ScheduledItem? item,
}) => showDialog<void>(
  context: context,
  builder: (_) => _ScheduledItemDialog(controller: controller, item: item),
);

class _ScheduledItemDialog extends StatefulWidget {
  const _ScheduledItemDialog({required this.controller, this.item});
  final AppController controller;
  final ScheduledItem? item;
  @override
  State<_ScheduledItemDialog> createState() => _ScheduledItemDialogState();
}

class _ScheduledItemDialogState extends State<_ScheduledItemDialog> {
  final _form = GlobalKey<FormState>();
  late final String _workspace;
  late final _name = TextEditingController(text: widget.item?.name ?? '');
  late final _amount = TextEditingController(
    text: widget.item == null
        ? ''
        : (widget.item!.amountMinor / 100).toStringAsFixed(2),
  );
  late final _note = TextEditingController(text: widget.item?.note ?? '');
  late FlowKind _kind = widget.item?.kind ?? FlowKind.expense;
  late ScheduleFrequency _frequency =
      widget.item?.frequency ?? ScheduleFrequency.monthly;
  late DateTime _first =
      widget.item?.firstDueOn ?? calendarDate(widget.controller.now);
  late DateTime? _end = widget.item?.endsOn;
  late String? _account =
      widget.controller.accounts
          .where(isLiquidAccount)
          .any((account) => account.id == widget.item?.accountId)
      ? widget.item!.accountId
      : null;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _workspace = widget.controller.databasePath;
  }

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_workspace != widget.controller.databasePath) {
        throw const FormatException(
          'The workspace changed. Reopen this plan in the current workspace.',
        );
      }
      final item = ScheduledItem(
        id: widget.item?.id ?? '',
        name: _name.text.trim(),
        accountId: _account!,
        kind: _kind,
        amountMinor: parseMoneyMinor(_amount.text),
        frequency: _frequency,
        firstDueOn: _first,
        endsOn: _end,
        enabled: widget.item?.enabled ?? true,
        note: _note.text.trim(),
      );
      validateScheduledItem(item);
      await widget.controller.saveScheduledItem(item);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted)
        setState(
          () => _error = error is FormatException
              ? error.message
              : 'The plan could not be saved. Check its account and try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseDate(bool end) async {
    final date = await showDatePicker(
      context: context,
      initialDate: end ? (_end ?? _first) : _first,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200, 12, 31),
      helpText: end ? 'Last planned date (inclusive)' : 'First planned date',
    );
    if (date != null && mounted)
      setState(() {
        if (end) {
          _end = date;
        } else {
          _first = date;
        }
      });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.item?.id.isNotEmpty == true
            ? 'Edit recurring plan'
            : 'Add recurring plan',
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This is an estimate only. It will not create an actual bill, income, or bank transaction.',
                  style: TextStyle(color: muted, height: 1.5, fontSize: 13),
                ),
                const SizedBox(height: 18),
                TextFormField(
                  key: const ValueKey('plan-name'),
                  controller: _name,
                  enabled: !_busy,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'Plan name',
                    hintText: 'Rent or paycheck',
                    counterText: '',
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Give this plan a name.'
                      : null,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<FlowKind>(
                  initialValue: _kind,
                  decoration: const InputDecoration(
                    labelText: 'Planned movement',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: FlowKind.expense,
                      child: Text('Bill / money out'),
                    ),
                    DropdownMenuItem(
                      value: FlowKind.income,
                      child: Text('Paycheck / money in'),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _kind = value!),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const ValueKey('plan-amount'),
                  controller: _amount,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'Planned amount',
                    prefixText: '\$ ',
                    suffixText: 'USD',
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (value) {
                    try {
                      if (parseMoneyMinor(value ?? '') <= 0)
                        return 'Enter an amount above zero.';
                      return null;
                    } on FormatException catch (error) {
                      return error.message;
                    }
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  key: const ValueKey('plan-account'),
                  initialValue: _account,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Cash account'),
                  hint: const Text('Choose an account'),
                  items: widget.controller.accounts
                      .where(isLiquidAccount)
                      .map(
                        (account) => DropdownMenuItem(
                          value: account.id,
                          child: Text(
                            account.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _account = value),
                  validator: (value) => value == null
                      ? 'Choose a checking, savings, or cash account.'
                      : null,
                ),
                const SizedBox(height: 8),
                const Text(
                  'For a credit-card payment, choose the checking or savings account that will pay it.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<ScheduleFrequency>(
                  initialValue: _frequency,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Repeats'),
                  items: ScheduleFrequency.values
                      .map(
                        (frequency) => DropdownMenuItem(
                          value: frequency,
                          child: Text(scheduleFrequencyLabel(frequency)),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _frequency = value!),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  key: const ValueKey('plan-start-date'),
                  onPressed: _busy ? null : () => _chooseDate(false),
                  icon: const Icon(Icons.calendar_today_outlined, size: 17),
                  label: Text('Starts ${formatDate(_first)}'),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: _busy ? null : () => _chooseDate(true),
                      child: Text(
                        _end == null
                            ? 'Add an end date (optional)'
                            : 'Ends ${formatDate(_end!)}',
                      ),
                    ),
                    if (_end != null)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() => _end = null),
                        child: const Text('Remove end date'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Monthly plans keep the original day, using month-end when needed: January 31, then February 28, then March 31. Yearly leap-day plans use February 28 in other years. Dates before today do not enter the forecast.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _note,
                  enabled: !_busy,
                  maxLength: 2000,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Note (optional)',
                    counterText: '',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  BankAlert(message: _error!, error: true),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('save-plan'),
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving…' : 'Save plan'),
        ),
      ],
    ),
  );
}

Future<void> _showSkipped(BuildContext context, AppController c, String id) =>
    showDialog<void>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final matches = c.scheduledItems.where((item) => item.id == id);
          final dates =
              matches.isEmpty ? <DateTime>[] : [...matches.single.skippedOn]
                ..sort((a, b) => b.compareTo(a));
          return AlertDialog(
            title: const Text('Skipped planned dates'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Restoring a date puts that occurrence back into planning. It does not change a real transaction.',
                      style: TextStyle(color: muted, height: 1.5),
                    ),
                    if (dates.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 18),
                        child: Text('No skipped dates.'),
                      ),
                    for (final date in dates)
                      Row(
                        children: [
                          Expanded(child: Text(formatDate(date))),
                          TextButton(
                            onPressed: c.saving
                                ? null
                                : () async {
                                    try {
                                      await c.restoreSkippedOccurrence(
                                        id,
                                        date,
                                      );
                                    } catch (_) {
                                      if (context.mounted)
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                  'Could not restore the date. Please retry.',
                                                ),
                                              ),
                                            );
                                    }
                                  },
                            child: const Text('Restore'),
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
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    );
