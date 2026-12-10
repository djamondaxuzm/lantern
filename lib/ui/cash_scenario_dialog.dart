import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/cash_scenario.dart';
import '../domain/models.dart';
import '../domain/schedule_models.dart';
import 'ui_components.dart';

Future<void> showCashScenarioDialog(
  BuildContext context, {
  required List<Account> accounts,
  required List<ScheduledItem> plans,
  required DateTime asOf,
  int initialDays = 30,
}) => showDialog<void>(
  context: context,
  builder: (_) => CashScenarioDialog(
    accounts: accounts,
    plans: plans,
    asOf: asOf,
    initialDays: initialDays,
  ),
);

/// Temporary snapshot only: no controller, repository or save callback.
class CashScenarioDialog extends StatefulWidget {
  const CashScenarioDialog({
    super.key,
    required this.accounts,
    required this.plans,
    required this.asOf,
    this.initialDays = 30,
  });
  final List<Account> accounts;
  final List<ScheduledItem> plans;
  final DateTime asOf;
  final int initialDays;
  @override
  State<CashScenarioDialog> createState() => _CashScenarioDialogState();
}

class _CashScenarioDialogState extends State<CashScenarioDialog> {
  late final List<Account> _accounts;
  late final List<ScheduledItem> _plans;
  late final DateTime _asOf;
  final _buffer = TextEditingController();
  final _scroll = ScrollController();
  final _changes = <CashScenarioChange>[];
  String? _accountId, _error;
  late int _days;
  int _nextId = 1;
  CashScenarioBaseline? _baseline;
  CashScenarioComparison? _comparison;

  @override
  void initState() {
    super.initState();
    _accounts = List.unmodifiable(widget.accounts.where(isLiquidAccount));
    _plans = List.unmodifiable(widget.plans);
    _asOf = widget.asOf;
    _days = scenarioHorizons.contains(widget.initialDays)
        ? widget.initialDays
        : 30;
    _accountId = _accounts.isEmpty ? null : _accounts.first.id;
    _calculate();
  }

  @override
  void dispose() {
    _buffer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _calculate() {
    _error = null;
    _comparison = null;
    if (_accountId == null) return;
    try {
      final account = _accounts.singleWhere(
        (account) => account.id == _accountId,
      );
      if (_baseline?.account.id != account.id || _baseline?.days != _days) {
        _baseline = null;
        _baseline = CashScenarioBaseline.build(
          account: account,
          plans: _plans,
          today: _asOf,
          days: _days,
        );
      }
      final buffer = _buffer.text.trim().isEmpty
          ? 0
          : parseMoneyMinor(_buffer.text);
      _comparison = _baseline!.compare(_changes, bufferMinor: buffer);
    } on FormatException catch (error) {
      _error = error.message;
    }
  }

  Future<void> _edit([CashScenarioChange? previous]) async {
    final baseline = _baseline;
    if (baseline == null ||
        (previous == null && _changes.length >= maxScenarioChanges))
      return;
    final changed = await showDialog<CashScenarioChange>(
      context: context,
      builder: (_) => _ChangeEditor(
        id: previous?.id ?? 'temporary-${_nextId++}',
        previous: previous,
        startsOn: baseline.startsOn,
        endsOn: baseline.endsOn,
      ),
    );
    if (changed == null || !mounted) return;
    setState(() {
      final index = _changes.indexWhere((row) => row.id == changed.id);
      if (index < 0) {
        _changes.add(changed);
      } else {
        _changes[index] = changed;
      }
      _calculate();
    });
  }

  void _reset() => setState(() {
    _changes.clear();
    _buffer.clear();
    _calculate();
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final height = math.max(
      200.0,
      math.min(900.0, media.size.height - media.viewInsets.bottom - 32),
    );
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        width: 1060,
        height: height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Try a what-if',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: ink,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('scenario-close'),
                    tooltip: 'Close what-if preview',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Scrollbar(
                controller: _scroll,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: _accounts.isEmpty
                      ? const EmptyState(
                          title: 'Choose a cash account first',
                          message: 'Add a USD checking, savings, or cash account to preview hypothetical changes.',
                          icon: Icons.account_balance_wallet_outlined,
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'A temporary comparison. Nothing here saves a plan, changes a balance, or creates a transaction.',
                              style: TextStyle(color: muted, height: 1.5),
                            ),
                            const SizedBox(height: 18),
                            _controls(),
                            if (_baseline case final baseline?) ...[
                              const SizedBox(height: 12),
                              Text(
                                'Recorded starting cash: ${formatMoney(baseline.openingMinor)}. '
                                'Snapshot from ${formatDate(_asOf)}; preview ends ${formatDate(baseline.endsOn)}.',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 12,
                                  height: 1.5,
                                ),
                              ),
                              if (baseline.account.isLinked &&
                                  (baseline.account.reportedBalanceAt == null ||
                                      _asOf.difference(
                                            baseline.account.reportedBalanceAt!,
                                          ) >=
                                          const Duration(hours: 48))) ...[
                                const SizedBox(height: 8),
                                const Text(
                                  'This bank balance may be stale. The preview uses the last saved balance.',
                                  style: TextStyle(
                                    color: orange,
                                    fontSize: 12,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ],
                            const SizedBox(height: 20),
                            _changesPanel(),
                            const SizedBox(height: 18),
                            if (_error != null)
                              Text(
                                _error!,
                                key: const ValueKey('scenario-error'),
                                style: const TextStyle(
                                  color: orange,
                                  fontWeight: FontWeight.w600,
                                  height: 1.5,
                                ),
                              ),
                            if (_comparison case final comparison?) ...[
                              _comparisonCards(comparison),
                              const SizedBox(height: 18),
                              _ScenarioChart(comparison: comparison),
                            ],
                            const SizedBox(height: 18),
                            const Text(
                              'Only this account’s recorded balance, active saved plans and temporary changes are included. '
                              'Skip saved occurrences already reflected in the balance before opening this preview. '
                              'Variable spending and transfers not entered as plans are not predicted. '
                              'Charts, low points and buffer checks use end-of-day totals; they do not predict the order of payments within a day. '
                              'Close and reopen to use updated balances or plans.',
                              style: TextStyle(
                                color: muted,
                                fontSize: 12,
                                height: 1.6,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls() => LayoutBuilder(
    builder: (context, constraints) {
      final account = DropdownButtonFormField<String>(
        key: const ValueKey('scenario-account'),
        initialValue: _accountId,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Preview cash account'),
        items: _accounts
            .map(
              (account) => DropdownMenuItem(
                value: account.id,
                child: Text(account.name, overflow: TextOverflow.ellipsis),
              ),
            )
            .toList(),
        onChanged: (value) => setState(() {
          _accountId = value;
          _calculate();
        }),
      );
      final buffer = TextField(
        key: const ValueKey('scenario-buffer'),
        controller: _buffer,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(
          labelText: 'Minimum cash buffer (optional)',
          prefixText: '\$ ',
          hintText: '0.00',
        ),
        onChanged: (_) => setState(_calculate),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (constraints.maxWidth >= 650)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: account),
                const SizedBox(width: 16),
                SizedBox(width: 260, child: buffer),
              ],
            )
          else ...[
            account,
            const SizedBox(height: 16),
            buffer,
          ],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<int>(
              key: const ValueKey('scenario-horizon'),
              segments: const [
                ButtonSegment(value: 30, label: Text('30 days')),
                ButtonSegment(value: 90, label: Text('90 days')),
                ButtonSegment(value: 180, label: Text('180 days')),
              ],
              selected: {_days},
              onSelectionChanged: (values) => setState(() {
                _days = values.single;
                _calculate();
              }),
            ),
          ),
        ],
      );
    },
  );

  Widget _changesPanel() => Surface(
    padding: 16,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 8,
          spacing: 12,
          children: [
            const Text(
              'Temporary changes',
              style: TextStyle(
                color: ink,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                if (_changes.isNotEmpty || _buffer.text.isNotEmpty)
                  TextButton(
                    key: const ValueKey('scenario-reset'),
                    onPressed: _reset,
                    child: const Text('Reset preview'),
                  ),
                FilledButton.icon(
                  key: const ValueKey('scenario-add'),
                  onPressed:
                      _baseline == null || _changes.length >= maxScenarioChanges
                      ? null
                      : () => _edit(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add change'),
                ),
              ],
            ),
          ],
        ),
        if (_changes.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Try a one-off purchase, extra paycheck, refund or unexpected bill.',
              style: TextStyle(color: muted, fontSize: 13, height: 1.5),
            ),
          ),
        for (final change in _changes)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        change.label,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${formatDate(change.date)} · ${_signedMoney(change.signedAmountMinor)}',
                        style: TextStyle(
                          color: change.signedAmountMinor > 0 ? teal : orange,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Edit ${change.label}',
                  onPressed: () => _edit(change),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                ),
                IconButton(
                  tooltip: 'Remove ${change.label}',
                  onPressed: () => setState(() {
                    _changes.removeWhere((row) => row.id == change.id);
                    _calculate();
                  }),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
          ),
        if (_changes.length >= maxScenarioChanges)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text(
              '20 changes maximum. Edit or remove a change to try another.',
            ),
          ),
      ],
    ),
  );

  Widget _comparisonCards(CashScenarioComparison value) => LayoutBuilder(
    builder: (context, constraints) {
      final baseline = _summary('Saved plans', value.baseline, muted);
      final scenario = _summary('With your changes', value.scenario, teal);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (constraints.maxWidth >= 620)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: baseline),
                const SizedBox(width: 14),
                Expanded(child: scenario),
              ],
            )
          else ...[
            baseline,
            const SizedBox(height: 12),
            scenario,
          ],
          const SizedBox(height: 12),
          Text(
            'Change to ending cash: ${_signedMoney(value.endingDifferenceMinor)}',
            key: const ValueKey('scenario-ending-difference'),
            style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
          ),
        ],
      );
    },
  );
  Widget _summary(
    String label,
    CashScenarioProjection value,
    Color color,
  ) => Surface(
    padding: 18,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w700,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 14),
        const Text('Ending cash', style: TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 4),
        Text(
          formatMoney(value.endingMinor),
          style: const TextStyle(
            color: ink,
            fontWeight: FontWeight.w700,
            fontSize: 24,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Lowest day-end cash: ${formatMoney(value.lowestMinor)}',
          style: const TextStyle(color: ink, fontWeight: FontWeight.w600),
        ),
        Text(
          formatDate(value.lowestOn),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
        const SizedBox(height: 12),
        Text(
          value.firstBelowBufferOn == null
              ? 'No day ends below your cash buffer.'
              : 'First day below buffer: ${formatDate(value.firstBelowBufferOn!)}',
          style: TextStyle(
            color: value.firstBelowBufferOn == null ? teal : orange,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        if (value.firstBelowBufferOn != null)
          Text(
            'Largest shortfall: ${formatMoney(value.shortfallMinor)}',
            style: const TextStyle(color: orange, fontSize: 12, height: 1.5),
          ),
      ],
    ),
  );
}

String _signedMoney(int amount) =>
    '${amount > 0 ? '+' : ''}${formatMoney(amount)}';

const _scenarioAxisLeft = 64.0;
const _scenarioAxisRight = 8.0;

class _ScenarioChart extends StatefulWidget {
  const _ScenarioChart({required this.comparison});
  final CashScenarioComparison comparison;
  @override
  State<_ScenarioChart> createState() => _ScenarioChartState();
}

class _ScenarioChartState extends State<_ScenarioChart> {
  int _selected = 0;
  @override
  void didUpdateWidget(covariant _ScenarioChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selected = math.min(
      _selected,
      widget.comparison.scenario.points.length - 1,
    );
  }

  void _inspect(double x, double width) {
    if (width <= _scenarioAxisLeft + _scenarioAxisRight) return;
    final count = widget.comparison.scenario.points.length;
    final index =
        ((x - _scenarioAxisLeft) /
                (width - _scenarioAxisLeft - _scenarioAxisRight) *
                (count - 1))
            .round()
            .clamp(0, count - 1);
    if (index != _selected) setState(() => _selected = index);
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.comparison;
    final base = value.baseline.points[_selected],
        scenario = value.scenario.points[_selected];
    return Surface(
      padding: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Projected day-end cash',
            style: TextStyle(
              color: ink,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              _legend('Saved plans', muted),
              _legend('With your changes', teal),
              _legend('Buffer ${formatMoney(value.bufferMinor)}', orange),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) => MouseRegion(
              onHover: (event) =>
                  _inspect(event.localPosition.dx, constraints.maxWidth),
              child: GestureDetector(
                onTapDown: (details) =>
                    _inspect(details.localPosition.dx, constraints.maxWidth),
                onHorizontalDragUpdate: (details) =>
                    _inspect(details.localPosition.dx, constraints.maxWidth),
                child: Semantics(
                  label: 'Daily cash comparison. Use previous and next day controls to inspect exact balances.',
                  child: RepaintBoundary(
                    child: CustomPaint(
                      key: const ValueKey('scenario-chart'),
                      size: Size(constraints.maxWidth, 235),
                      painter: _ScenarioPainter(
                        value,
                        _selected,
                        Theme.of(context).textTheme.bodySmall?.fontFamily,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              IconButton(
                tooltip: 'Previous forecast day',
                onPressed: _selected == 0
                    ? null
                    : () => setState(() => _selected--),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  formatDate(base.date),
                  key: const ValueKey('scenario-selected-date'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: 'Next forecast day',
                onPressed: _selected == value.scenario.points.length - 1
                    ? null
                    : () => setState(() => _selected++),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 18,
            runSpacing: 6,
            children: [
              Text(
                'Saved plans: ${formatMoney(base.balanceMinor)}',
                style: const TextStyle(color: muted, fontSize: 12),
              ),
              Text(
                'With changes: ${formatMoney(scenario.balanceMinor)}',
                style: const TextStyle(color: teal, fontSize: 12),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _legend(String text, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 16, height: 3, color: color),
      const SizedBox(width: 6),
      Text(text, style: const TextStyle(fontSize: 12, color: muted)),
    ],
  );
}

class _ScenarioPainter extends CustomPainter {
  _ScenarioPainter(this.value, this.selected, this.fontFamily);
  final String? fontFamily;
  final CashScenarioComparison value;
  final int selected;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= _scenarioAxisLeft + _scenarioAxisRight ||
        size.height <= 40)
      return;
    final base = value.baseline.points, changed = value.scenario.points;
    var minimum = math.min(0, value.bufferMinor).toDouble();
    var maximum = math.max(0, value.bufferMinor).toDouble();
    for (final point in [...base, ...changed]) {
      minimum = math.min(minimum, point.balanceMinor.toDouble());
      maximum = math.max(maximum, point.balanceMinor.toDouble());
    }
    final span = math.max(100.0, maximum - minimum);
    minimum -= span * .08;
    maximum += span * .08;
    final plot = Rect.fromLTRB(
      _scenarioAxisLeft,
      12,
      size.width - _scenarioAxisRight,
      size.height - 26,
    );
    double x(int index) => plot.left + plot.width * index / (base.length - 1);
    double y(int amount) =>
        plot.bottom - (amount - minimum) / (maximum - minimum) * plot.height;
    void label(
      String value,
      Offset position, {
      bool right = false,
      bool centered = false,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(color: muted, fontSize: 10, fontFamily: fontFamily),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      try {
        final dx = right
            ? position.dx - painter.width
            : centered
            ? position.dx - painter.width / 2
            : position.dx;
        painter.paint(
          canvas,
          Offset(dx.clamp(0.0, size.width - painter.width), position.dy),
        );
      } finally {
        painter.dispose();
      }
    }

    for (var index = 0; index <= 4; index++) {
      final dy = plot.top + plot.height * index / 4;
      final amount = maximum - (maximum - minimum) * index / 4;
      label(
        _compactScenarioMoney(amount),
        Offset(plot.left - 7, dy - 6),
        right: true,
      );
      canvas.drawLine(
        Offset(plot.left, dy),
        Offset(plot.right, dy),
        Paint()
          ..color = line
          ..strokeWidth = 1,
      );
    }
    final middle = (base.length - 1) ~/ 2;
    for (final index in [0, middle, base.length - 1]) {
      label(
        formatDate(base[index].date),
        Offset(x(index), plot.bottom + 9),
        centered: true,
      );
    }
    final bufferY = y(value.bufferMinor);
    final dash = Paint()
      ..color = orange.withAlpha(165)
      ..strokeWidth = 1;
    for (var dx = plot.left; dx < plot.right; dx += 9) {
      canvas.drawLine(
        Offset(dx, bufferY),
        Offset(math.min(dx + 5, plot.right), bufferY),
        dash,
      );
    }
    void series(List<CashForecastPoint> points, Color color, double width) {
      final path = Path()..moveTo(x(0), y(points.first.balanceMinor));
      for (var index = 1; index < points.length; index++) {
        path.lineTo(x(index), y(points[index].balanceMinor));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = width
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }

    series(base, muted.withAlpha(190), 3.4);
    series(changed, teal, 2);
    canvas.drawLine(
      Offset(x(selected), plot.top),
      Offset(x(selected), plot.bottom),
      Paint()
        ..color = ink.withAlpha(70)
        ..strokeWidth = 1,
    );
    canvas.drawCircle(
      Offset(x(selected), y(changed[selected].balanceMinor)),
      4,
      Paint()..color = teal,
    );
  }

  @override
  bool shouldRepaint(covariant _ScenarioPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.selected != selected ||
      oldDelegate.fontFamily != fontFamily;
}

// Approximate axis labels only. The selected-day readout always shows exact cents.
String _compactScenarioMoney(double minor) {
  final dollars = minor / 100;
  final magnitude = dollars.abs();
  final (scale, suffix) = switch (magnitude) {
    >= 1e12 => (1e12, 'T'),
    >= 1e9 => (1e9, 'B'),
    >= 1e6 => (1e6, 'M'),
    >= 1e3 => (1e3, 'k'),
    _ => (1.0, ''),
  };
  final scaled = magnitude / scale;
  final digits = suffix.isNotEmpty
      ? (scaled < 10 ? 1 : 0)
      : magnitude < 1
      ? 2
      : magnitude < 100
      ? 1
      : 0;
  final text = scaled.toStringAsFixed(digits);
  final sign = dollars < 0 && double.parse(text) != 0 ? '-' : '';
  return sign + r'$' + text + suffix;
}

class _ChangeEditor extends StatefulWidget {
  const _ChangeEditor({
    required this.id,
    required this.startsOn,
    required this.endsOn,
    this.previous,
  });
  final String id;
  final DateTime startsOn, endsOn;
  final CashScenarioChange? previous;
  @override
  State<_ChangeEditor> createState() => _ChangeEditorState();
}

class _ChangeEditorState extends State<_ChangeEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _label = TextEditingController(
    text: widget.previous?.label ?? '',
  );
  late final TextEditingController _amount = TextEditingController(
    text: widget.previous == null
        ? ''
        : _moneyInput(widget.previous!.signedAmountMinor.abs()),
  );
  late DateTime _date = calendarDate(widget.previous?.date ?? widget.startsOn);
  late bool _inflow = (widget.previous?.signedAmountMinor ?? -1) > 0;
  String? _dateError;
  @override
  void dispose() {
    _label.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    if (_date.isBefore(widget.startsOn) || _date.isAfter(widget.endsOn)) {
      setState(() => _dateError = 'Choose a date inside the current preview.');
      return;
    }
    final amount = parseMoneyMinor(_amount.text);
    Navigator.pop(
      context,
      CashScenarioChange(
        id: widget.id,
        label: _label.text.trim(),
        date: _date,
        signedAmountMinor: _inflow ? amount : -amount,
      ),
    );
  }

  Future<void> _pickDate() async {
    final initial = _date.isBefore(widget.startsOn)
        ? widget.startsOn
        : _date.isAfter(widget.endsOn)
        ? widget.endsOn
        : _date;
    final chosen = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: widget.startsOn,
      lastDate: widget.endsOn,
      helpText: 'Hypothetical cash movement date',
    );
    if (chosen != null && mounted)
      setState(() {
        _date = calendarDate(chosen);
        _dateError = null;
      });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.previous == null
          ? 'Add temporary change'
          : 'Edit temporary change',
    ),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'This affects only your what-if preview.',
                style: TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 18),
              TextFormField(
                key: const ValueKey('scenario-change-label'),
                controller: _label,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'Car repair',
                  counterText: '',
                ),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Give this change a name.'
                    : null,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<bool>(
                key: const ValueKey('scenario-change-direction'),
                initialValue: _inflow,
                decoration: const InputDecoration(labelText: 'Cash movement'),
                items: const [
                  DropdownMenuItem(value: false, child: Text('Money out')),
                  DropdownMenuItem(value: true, child: Text('Money in')),
                ],
                onChanged: (value) => setState(() => _inflow = value!),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('scenario-change-amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Amount',
                  prefixText: '\$ ',
                  suffixText: 'USD',
                ),
                validator: (value) {
                  try {
                    if (parseMoneyMinor(value ?? '') <= 0)
                      return 'Enter an amount above zero.';
                  } on FormatException catch (error) {
                    return error.message;
                  }
                  return null;
                },
              ),
              const SizedBox(height: 10),
              const Text(
                'Refunds and extra cash received are money in. Card payments are money out of the account paying them.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                key: const ValueKey('scenario-change-date'),
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text(formatDate(_date)),
              ),
              if (_dateError != null)
                Text(_dateError!, style: const TextStyle(color: orange)),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('scenario-change-save'),
        onPressed: _save,
        child: Text(
          widget.previous == null ? 'Add to preview' : 'Update preview',
        ),
      ),
    ],
  );
}

String _moneyInput(int amount) =>
    '${amount ~/ 100}.${(amount % 100).toString().padLeft(2, '0')}';
