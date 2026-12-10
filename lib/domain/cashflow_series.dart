import 'models.dart';

enum FlowInterval { day, week, month }

class FlowBucket {
  const FlowBucket({
    required this.start,
    required this.endExclusive,
    required this.incomeMinor,
    required this.expenseMinor,
  });

  /// The actual included dates, clipped to the selected range.
  final DateTime start;
  final DateTime endExclusive;
  final int incomeMinor;
  final int expenseMinor;
  int get netMinor => incomeMinor - expenseMinor;
}

class CashflowSeries {
  const CashflowSeries({
    required this.buckets,
    required this.interval,
    required this.start,
    required this.endExclusive,
    this.hasPartialIntervals = false,
  });

  factory CashflowSeries.fromDaily(
    Iterable<DailyFlow> daily,
    DateRange range,
    DateTime now,
  ) {
    final end =
        range.endExclusive ?? DateTime(now.year, now.month, now.day + 1);
    final available = daily
        .where((day) => calendarDate(day.date).isBefore(end))
        .toList();
    final start =
        range.start ??
        (available.isEmpty
            ? DateTime(end.year, end.month, end.day - 1)
            : available
                  .map((day) => calendarDate(day.date))
                  .reduce((a, b) => a.isBefore(b) ? a : b));
    // Calendar dates count equally across 23- and 25-hour DST days.
    final days = DateTime.utc(
      end.year,
      end.month,
      end.day,
    ).difference(DateTime.utc(start.year, start.month, start.day)).inDays;
    final interval = days > 100
        ? FlowInterval.month
        : days > 35
        ? FlowInterval.week
        : FlowInterval.day;
    if (!start.isBefore(end)) {
      return CashflowSeries(
        buckets: const [],
        interval: interval,
        start: start,
        endExclusive: end,
      );
    }
    DateTime anchor(DateTime date) => switch (interval) {
      FlowInterval.month => DateTime(date.year, date.month),
      FlowInterval.week => DateTime(
        date.year,
        date.month,
        date.day - date.weekday + 1,
      ),
      FlowInterval.day => calendarDate(date),
    };
    DateTime next(DateTime date) => switch (interval) {
      FlowInterval.month => DateTime(date.year, date.month + 1),
      FlowInterval.week => DateTime(date.year, date.month, date.day + 7),
      FlowInterval.day => DateTime(date.year, date.month, date.day + 1),
    };
    final totals = <DateTime, (int, int)>{};
    for (final day in available) {
      final date = calendarDate(day.date);
      if (date.isBefore(start)) continue;
      final key = anchor(date);
      final previous = totals[key] ?? (0, 0);
      totals[key] = (
        previous.$1 + day.incomeMinor,
        previous.$2 + day.expenseMinor,
      );
    }
    final buckets = <FlowBucket>[];
    var cursor = anchor(start);
    var partial = false;
    while (cursor.isBefore(end)) {
      final following = next(cursor);
      final includedStart = cursor.isBefore(start) ? start : cursor;
      final includedEnd = following.isAfter(end) ? end : following;
      partial |= includedStart != cursor || includedEnd != following;
      final total = totals[cursor] ?? (0, 0);
      buckets.add(
        FlowBucket(
          start: includedStart,
          endExclusive: includedEnd,
          incomeMinor: total.$1,
          expenseMinor: total.$2,
        ),
      );
      cursor = following;
    }
    return CashflowSeries(
      buckets: List.unmodifiable(buckets),
      interval: interval,
      start: start,
      endExclusive: end,
      hasPartialIntervals: partial,
    );
  }

  final List<FlowBucket> buckets;
  final FlowInterval interval;
  final DateTime start;
  final DateTime endExclusive;
  final bool hasPartialIntervals;
  String get intervalLabel => switch (interval) {
    FlowInterval.day => 'Daily totals',
    FlowInterval.week => 'Weekly totals (Mon–Sun)',
    FlowInterval.month => 'Monthly totals',
  };
  DateTime get lastIncludedDate =>
      DateTime(endExclusive.year, endExclusive.month, endExclusive.day - 1);
}

/// Regular interval ticks always include both ends of the timeline.
List<int> cashflowTickIndices(int bucketCount, double width) {
  if (bucketCount <= 0 || width <= 0) return const [];
  if (bucketCount == 1) return const [0];
  final rawCapacity = width.isFinite ? (width / 70).floor() : 8;
  final capacity = rawCapacity < 2
      ? 2
      : rawCapacity > 8
      ? 8
      : rawCapacity;
  final count = bucketCount < capacity ? bucketCount : capacity;
  final stride = ((bucketCount - 1) / (count - 1)).ceil();
  return [
    for (var index = 0; index < bucketCount; index += stride) index,
    if ((bucketCount - 1) % stride != 0) bucketCount - 1,
  ];
}
