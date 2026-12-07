import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../domain/category_spending.dart';
import '../domain/models.dart';
import 'ui_components.dart';

const _categoryColors = [
  Color(0xFF087F75),
  Color(0xFFBB693B),
  Color(0xFF6682B5),
  Color(0xFF9575A4),
  Color(0xFFA58A36),
  Color(0xFF6E7F83),
];

class CategorySpendingChart extends StatelessWidget {
  const CategorySpendingChart({
    super.key,
    required this.categories,
    required this.netExpenseMinor,
  });
  final List<CategoryTotal> categories;
  final int netExpenseMinor;

  @override
  Widget build(BuildContext context) {
    final breakdown = CategorySpendingBreakdown.fromCategories(
      categories,
      netExpenseMinor: netExpenseMinor,
    );
    final slices = breakdown.slices();
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(
            'Where it went',
            subtitle: 'Net spending by category',
          ),
          const SizedBox(height: 18),
          if (!breakdown.reconciles)
            const Text(
              'The category amounts do not match this report. Refresh the view before using this chart.',
              style: TextStyle(color: orange, height: 1.5),
            )
          else if (categories.isEmpty ||
              (breakdown.positive.isEmpty && breakdown.refunds.isEmpty))
            const EmptyState(
              title: 'No net spending in this view',
              message: 'Posted purchases and refunds appear here when a category has a nonzero total.',
              icon: Icons.donut_large_outlined,
            )
          else ...[
            if (slices.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) {
                  final donut = _Donut(
                    slices: slices,
                    totalMinor: breakdown.positiveTotalMinor,
                  );
                  final legend = Column(
                    children: [
                      for (var i = 0; i < slices.length; i++)
                        _SliceRow(
                          slice: slices[i],
                          color: _categoryColors[i % _categoryColors.length],
                          onTap: slices[i].grouped
                              ? () => _showCategories(context, breakdown)
                              : null,
                        ),
                    ],
                  );
                  return constraints.maxWidth >= 620
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            donut,
                            const SizedBox(width: 28),
                            Expanded(child: legend),
                          ],
                        )
                      : Column(
                          children: [donut, const SizedBox(height: 16), legend],
                        );
                },
              )
            else
              const Text(
                'This view contains net refunds, so there are no positive category amounts to divide into slices.',
                style: TextStyle(color: muted, height: 1.5),
              ),
            if (slices.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                'Percentages use the positive category total. Refunds already reduce their category’s amount.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
            ],
            if (breakdown.refunds.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text(
                'Categories with net refunds',
                style: TextStyle(
                  color: ink,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 7),
              for (final category in breakdown.refunds.take(3))
                _RefundRow(category: category),
              if (breakdown.refunds.length > 3)
                Text(
                  '${breakdown.refunds.length - 3} more refund categories in the full breakdown',
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
            ],
            const Divider(height: 28, color: line),
            _TotalRow('Positive category total', breakdown.positiveTotalMinor),
            if (breakdown.refundCreditMinor > 0)
              _TotalRow(
                'Net refunds in other categories',
                -breakdown.refundCreditMinor,
              ),
            _TotalRow('Net spending', breakdown.netMinor, emphasized: true),
            if (breakdown.positive.length > slices.length ||
                breakdown.refunds.length > 3) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('show-all-spending-categories'),
                  onPressed: () => _showCategories(context, breakdown),
                  child: Text(
                    'View all ${breakdown.positive.length + breakdown.refunds.length} categories',
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _showCategories(
    BuildContext context,
    CategorySpendingBreakdown breakdown,
  ) => showDialog<void>(
    context: context,
    builder: (context) {
      final positive = breakdown.allPositiveSlices;
      return AlertDialog(
        title: const Text('All spending categories'),
        content: SizedBox(
          width: 520,
          height: 380,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Positive total ${formatMoney(breakdown.positiveTotalMinor)} · Net spending ${formatMoney(breakdown.netMinor)}',
                style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: ListView.builder(
                  itemCount: positive.length + breakdown.refunds.length,
                  itemBuilder: (_, index) {
                    if (index >= positive.length) {
                      return _RefundRow(
                        category: breakdown.refunds[index - positive.length],
                      );
                    }
                    return _SliceRow(
                      slice: positive[index],
                      color: _categoryColors[index % _categoryColors.length],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    },
  );
}

class _Donut extends StatelessWidget {
  const _Donut({required this.slices, required this.totalMinor});
  final List<CategorySpendingSlice> slices;
  final int totalMinor;
  @override
  Widget build(BuildContext context) => Semantics(
    label:
        'Category spending chart. Positive category total ${formatMoney(totalMinor)}. Exact category amounts and percentages are listed below.',
    image: true,
    excludeSemantics: true,
    child: SizedBox(
      width: 208,
      height: 208,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CustomPaint(painter: _DonutPainter(slices, totalMinor)),
          ),
          SizedBox(
            width: 132,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Positive total',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatMoney(totalMinor),
                    style: const TextStyle(
                      color: ink,
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _SliceRow extends StatelessWidget {
  const _SliceRow({required this.slice, required this.color, this.onTap});
  final CategorySpendingSlice slice;
  final Color color;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    label:
        '${slice.label}, ${formatMoney(slice.amountMinor)}, ${slice.percentageLabel} of positive category totals',
    button: onTap != null,
    onTap: onTap,
    excludeSemantics: true,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                slice.label,
                style: const TextStyle(color: ink, fontSize: 13, height: 1.4),
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatMoney(slice.amountMinor),
                  style: const TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  slice.percentageLabel,
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _RefundRow extends StatelessWidget {
  const _RefundRow({required this.category});
  final CategoryTotal category;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            category.category,
            style: const TextStyle(color: ink, fontSize: 13, height: 1.4),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          formatMoney(category.amountMinor),
          style: const TextStyle(
            color: teal,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

class _TotalRow extends StatelessWidget {
  const _TotalRow(this.label, this.amount, {this.emphasized = false});
  final String label;
  final int amount;
  final bool emphasized;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: emphasized ? ink : muted,
              fontSize: 12,
              fontWeight: emphasized ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          formatMoney(amount),
          style: TextStyle(
            color: ink,
            fontSize: 13,
            fontWeight: emphasized ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    ),
  );
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.slices, this.totalMinor);
  final List<CategorySpendingSlice> slices;
  final int totalMinor;
  @override
  void paint(Canvas canvas, Size size) {
    if (totalMinor <= 0) return;
    final center = size.center(Offset.zero);
    const stroke = 27.0;
    final radius = math.min(size.width, size.height) / 2 - stroke / 2 - 4;
    final rect = Rect.fromCircle(center: center, radius: radius);
    var start = -math.pi / 2;
    var remaining = math.pi * 2;
    for (var i = 0; i < slices.length; i++) {
      final sweep = i == slices.length - 1
          ? remaining
          : slices[i].amountMinor / totalMinor * math.pi * 2;
      canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = _categoryColors[i % _categoryColors.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.butt,
      );
      start += sweep;
      remaining -= sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) =>
      oldDelegate.totalMinor != totalMinor || oldDelegate.slices != slices;
}
