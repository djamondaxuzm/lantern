import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import '../domain/cashflow_series.dart';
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
    final series = CashflowSeries.fromDaily(report.daily, range, now);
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
                series.intervalLabel,
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${formatDate(series.start)} – ${formatDate(series.lastIncludedDate)}'
            '${series.hasPartialIntervals ? ' · Edge intervals cover only the selected dates.' : ''}',
            style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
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
                  '${formatMoney(report.incomeMinor)} income and ${formatMoney(report.expenseMinor)} net spending. ${series.intervalLabel}.',
              child: LayoutBuilder(
                builder: (context, constraints) => SizedBox(
                  height: 210,
                  width: constraints.maxWidth,
                  child: CustomPaint(
                    painter: _FlowPainter(
                      series.buckets,
                      Theme.of(context).textTheme.bodySmall?.fontFamily,
                      monthly: series.interval == FlowInterval.month,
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

class _FlowPainter extends CustomPainter {
  _FlowPainter(this.buckets, this.fontFamily, {required this.monthly});
  final List<FlowBucket> buckets;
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
        math.min(bucket.incomeMinor, bucket.expenseMinor).toDouble(),
      );
      maximum = math.max(
        maximum,
        math.max(bucket.incomeMinor, bucket.expenseMinor).toDouble(),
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

      bar(buckets[i].incomeMinor, center - barWidth - 1, teal);
      bar(buckets[i].expenseMinor, center + 1, orange);
    }
    final indices = cashflowTickIndices(buckets.length, width);
    for (final index in indices) {
      final date = buckets[index].start;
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
      final multipleYears = buckets.first.start.year != buckets.last.start.year;
      final label = monthly
          ? '${months[date.month - 1]}${multipleYears ? ' ${date.year}' : ''}'
          : '${date.month}/${date.day}${multipleYears ? '/${(date.year % 100).toString().padLeft(2, '0')}' : ''}';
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
    if (dollars.abs() < 10) {
      return '$sign\$${dollars.abs().toStringAsFixed(2)}';
    }
    return '$sign\$${dollars.abs().round()}';
  }

  @override
  bool shouldRepaint(covariant _FlowPainter oldDelegate) =>
      oldDelegate.buckets != buckets ||
      oldDelegate.fontFamily != fontFamily ||
      oldDelegate.monthly != monthly;
}
