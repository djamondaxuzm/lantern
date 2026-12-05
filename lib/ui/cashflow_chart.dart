import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import 'ui_components.dart';

class CashflowChart extends StatelessWidget {
  const CashflowChart({
    super.key,
    required this.report,
    required this.range,
    required this.now,
  });

  final CashflowReport report;
  final DateRange range;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final buckets = _buckets(report.daily, range, now);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            'Money in motion',
            subtitle:
                'Posted income and spending. Transfers stay out of the totals.',
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              _legend(teal, 'Income'),
              _legend(orange, 'Spending'),
              Text(
                buckets.label,
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (report.daily.isEmpty)
            const EmptyState(
              title: 'A clear view starts here',
              message: 'Add a transaction to see your money move.',
              icon: Icons.bar_chart_rounded,
            )
          else
            Semantics(
              label:
                  '${formatMoney(report.incomeMinor)} income and ${formatMoney(report.expenseMinor)} net spending. ${buckets.label}.',
              child: LayoutBuilder(
                builder: (context, constraints) => SizedBox(
                  height: 210,
                  width: constraints.maxWidth,
                  child: CustomPaint(
                    painter: _FlowPainter(
                      buckets.values,
                      Theme.of(context).textTheme.bodySmall?.fontFamily,
                      monthly: buckets.label == 'Monthly totals',
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _legend(Color color, String title) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      const SizedBox(width: 7),
      Text(title, style: const TextStyle(color: muted, fontSize: 12)),
    ],
  );
}

class _Bucket {
  _Bucket(this.date);
  final DateTime date;
  int income = 0;
  int expense = 0;
}

class _Buckets {
  const _Buckets(this.values, this.label);
  final List<_Bucket> values;
  final String label;
}

_Buckets _buckets(List<DailyFlow> daily, DateRange range, DateTime now) {
  final end = range.endExclusive ?? DateTime(now.year, now.month, now.day + 1);
  final start =
      range.start ??
      (daily.isEmpty
          ? DateTime(now.year, now.month, 1)
          : daily.map((d) => d.date).reduce((a, b) => a.isBefore(b) ? a : b));
  final days = end.difference(start).inDays;
  final monthly = days > 100;
  final weekly = !monthly && days > 35;
  DateTime key(DateTime date) => monthly
      ? DateTime(date.year, date.month)
      : weekly
      ? DateTime(date.year, date.month, date.day - date.weekday + 1)
      : DateTime(date.year, date.month, date.day);
  final values = <DateTime, _Bucket>{};
  var cursor = key(start);
  // Bounded by the selected date span, never by transaction count.
  while (cursor.isBefore(end)) {
    values[cursor] = _Bucket(cursor);
    cursor = monthly
        ? DateTime(cursor.year, cursor.month + 1)
        : DateTime(cursor.year, cursor.month, cursor.day + (weekly ? 7 : 1));
  }
  for (final day in daily) {
    final bucket = values[key(day.date)];
    if (bucket != null) {
      bucket.income += day.incomeMinor;
      bucket.expense += day.expenseMinor;
    }
  }
  return _Buckets(
    values.values.toList(),
    monthly
        ? 'Monthly totals'
        : weekly
        ? 'Weekly totals'
        : 'Daily totals',
  );
}

class _FlowPainter extends CustomPainter {
  _FlowPainter(this.buckets, this.fontFamily, {required this.monthly});
  final List<_Bucket> buckets;
  final String? fontFamily;
  final bool monthly;

  @override
  void paint(Canvas canvas, Size size) {
    if (buckets.isEmpty || size.width < 70) return;
    const left = 48.0;
    const top = 10.0;
    final bottom = size.height - 30;
    final width = size.width - left - 4;
    var minimum = 0.0;
    var maximum = 100.0;
    for (final bucket in buckets) {
      minimum = math.min(
        minimum,
        math.min(bucket.income, bucket.expense).toDouble(),
      );
      maximum = math.max(
        maximum,
        math.max(bucket.income, bucket.expense).toDouble(),
      );
    }
    maximum *= 1.12;
    if (minimum < 0) minimum *= 1.12;
    double y(double value) =>
        bottom - (value - minimum) / (maximum - minimum) * (bottom - top);
    final zero = y(0);
    for (var i = 0; i < 4; i++) {
      final value = minimum + (maximum - minimum) * i / 3;
      final position = y(value);
      canvas.drawLine(
        Offset(left, position),
        Offset(size.width, position),
        Paint()
          ..color = line
          ..strokeWidth = 1,
      );
      _text(canvas, _shortMoney(value), Offset(0, position - 6), 10, muted);
    }
    canvas.drawLine(
      Offset(left, zero),
      Offset(size.width, zero),
      Paint()
        ..color = const Color(0xFFADB8B3)
        ..strokeWidth = 1,
    );
    final step = width / buckets.length;
    final barWidth = math.min(15.0, step * .32);
    for (var i = 0; i < buckets.length; i++) {
      final center = left + step * (i + .5);
      void bar(int value, double x, Color color) {
        if (value == 0) return;
        final point = y(value.toDouble());
        final rect = Rect.fromLTRB(
          x,
          math.min(point, zero),
          x + barWidth,
          math.max(point, zero),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect,
            Radius.circular(math.min(3, barWidth / 2)),
          ),
          Paint()..color = color,
        );
      }

      bar(buckets[i].income, center - barWidth - 1, teal);
      bar(buckets[i].expense, center + 1, orange);
    }
    final indices = <int>{
      0,
      if (buckets.length > 3 && width > 260) buckets.length ~/ 2,
      buckets.length - 1,
    };
    for (final index in indices) {
      final date = buckets[index].date;
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      final multipleYears = buckets.first.date.year != buckets.last.date.year;
      final label = monthly
          ? '${months[date.month - 1]}${multipleYears ? ' ${date.year}' : ''}'
          : '${date.month}/${date.day}';
      final x = left + step * (index + .5);
      final text = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontSize: 10, color: muted, fontFamily: fontFamily),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(
        canvas,
        Offset(
          (x - text.width / 2).clamp(left, size.width - text.width).toDouble(),
          bottom + 13,
        ),
      );
    }
  }

  void _text(
    Canvas canvas,
    String value,
    Offset position,
    double size,
    Color color,
  ) {
    final text = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(fontSize: size, color: color, fontFamily: fontFamily),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 45);
    text.paint(canvas, position);
  }

  String _shortMoney(double cents) {
    final dollars = cents / 100;
    final sign = dollars < 0 ? '-' : '';
    if (dollars.abs() >= 1000000) {
      return '$sign\$${(dollars.abs() / 1000000).toStringAsFixed(1)}m';
    }
    if (dollars.abs() >= 1000) {
      return '$sign\$${(dollars.abs() / 1000).toStringAsFixed(1)}k';
    }
    return '$sign\$${dollars.abs().round()}';
  }

  @override
  bool shouldRepaint(covariant _FlowPainter oldDelegate) =>
      oldDelegate.buckets != buckets ||
      oldDelegate.fontFamily != fontFamily ||
      oldDelegate.monthly != monthly;
}
