import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/cashflow_series.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'three and six calendar months include today and clamp short months',
    () {
      final cases = [
        (
          ReportPeriod.last3Months,
          DateTime(2026, 12, 6, 23, 59),
          DateTime(2026, 9, 7),
        ),
        (ReportPeriod.last6Months, DateTime(2026, 12, 6), DateTime(2026, 6, 7)),
        (
          ReportPeriod.last3Months,
          DateTime(2024, 5, 30),
          DateTime(2024, 2, 29),
        ),
        (
          ReportPeriod.last3Months,
          DateTime(2023, 5, 30),
          DateTime(2023, 2, 28),
        ),
        (
          ReportPeriod.last6Months,
          DateTime(2024, 8, 30),
          DateTime(2024, 2, 29),
        ),
        (
          ReportPeriod.last6Months,
          DateTime(2023, 8, 30),
          DateTime(2023, 2, 28),
        ),
        (
          ReportPeriod.last3Months,
          DateTime(2024, 2, 29),
          DateTime(2023, 12, 1),
        ),
        (ReportPeriod.last6Months, DateTime(2024, 2, 29), DateTime(2023, 9, 1)),
        (
          ReportPeriod.last3Months,
          DateTime(2024, 1, 31),
          DateTime(2023, 11, 1),
        ),
        (ReportPeriod.last6Months, DateTime(2024, 1, 31), DateTime(2023, 8, 1)),
      ];
      for (final (period, now, start) in cases) {
        final range = DateRange.forPeriod(period, now);
        expect(range.start, start, reason: '$period at $now');
        expect(range.endExclusive, DateTime(now.year, now.month, now.day + 1));
      }
      expect(periodLabel(ReportPeriod.last3Months), 'Last 3 months');
      expect(periodLabel(ReportPeriod.last6Months), 'Last 6 months');
    },
  );

  test(
    'calendar-day interval thresholds do not lose a day across daylight saving',
    () {
      final weekly = CashflowSeries.fromDaily(
        [],
        DateRange(
          start: DateTime(2024, 3, 1),
          endExclusive: DateTime(2024, 4, 6),
        ),
        DateTime(2024, 4, 5),
      );
      expect(weekly.interval, FlowInterval.week);
      final monthly = CashflowSeries.fromDaily(
        [],
        DateRange(
          start: DateTime(2024, 3, 1),
          endExclusive: DateTime(2024, 6, 10),
        ),
        DateTime(2024, 6, 9),
      );
      expect(monthly.interval, FlowInterval.month);
    },
  );

  for (final period in ReportPeriod.values) {
    test(
      '$period buckets cover every included date once and preserve cents',
      () {
        final now = DateTime(2024, 3, 10, 23, 59);
        final selected = DateRange.forPeriod(period, now);
        final start = selected.start ?? DateTime(2023, 11, 27);
        final end = selected.endExclusive!;
        final included = <DailyFlow>[];
        var cursor = start;
        var n = 0;
        while (cursor.isBefore(end)) {
          included.add(
            DailyFlow(
              date: cursor,
              incomeMinor: n.isEven ? 103 : -7,
              expenseMinor: n % 3 == 0 ? -29 : 81,
            ),
          );
          n++;
          cursor = DateTime(cursor.year, cursor.month, cursor.day + 1);
        }
        final input = [
          DailyFlow(date: end, incomeMinor: 999999, expenseMinor: 999999),
          ...included.reversed,
          if (selected.start != null)
            DailyFlow(
              date: DateTime(start.year, start.month, start.day - 1),
              incomeMinor: 999999,
              expenseMinor: 999999,
            ),
        ];
        final series = CashflowSeries.fromDaily(input, selected, now);
        expect(series.buckets.first.start, start);
        expect(series.buckets.last.endExclusive, end);
        for (var i = 0; i < series.buckets.length; i++) {
          final bucket = series.buckets[i];
          expect(bucket.start.isBefore(bucket.endExclusive), true);
          if (i > 0) expect(series.buckets[i - 1].endExclusive, bucket.start);
          final expected = included.where(
            (day) =>
                !day.date.isBefore(bucket.start) &&
                day.date.isBefore(bucket.endExclusive),
          );
          expect(
            bucket.incomeMinor,
            expected.fold<int>(0, (sum, day) => sum + day.incomeMinor),
          );
          expect(
            bucket.expenseMinor,
            expected.fold<int>(0, (sum, day) => sum + day.expenseMinor),
          );
        }
        expect(
          series.buckets.fold<int>(0, (sum, b) => sum + b.netMinor),
          included.fold<int>(0, (sum, day) => sum + day.netMinor),
        );
        if (period == ReportPeriod.last3Months)
          expect(series.interval, FlowInterval.week);
        if (period == ReportPeriod.last6Months)
          expect(series.interval, FlowInterval.month);
      },
    );
  }

  test('partial weeks are clipped and dates outside the range never leak into totals', () {
    final range = DateRange(
      start: DateTime(2026, 10, 15),
      endExclusive: DateTime(2026, 12, 7),
    );
    final series = CashflowSeries.fromDaily(
      [
        DailyFlow(
          date: DateTime(2026, 10, 12),
          incomeMinor: 99900,
          expenseMinor: 0,
        ),
        DailyFlow(
          date: DateTime(2026, 10, 15, 12),
          incomeMinor: 12345,
          expenseMinor: 0,
        ),
        DailyFlow(
          date: DateTime(2026, 12, 6),
          incomeMinor: -45,
          expenseMinor: 222,
        ),
        DailyFlow(
          date: DateTime(2026, 12, 7),
          incomeMinor: 99900,
          expenseMinor: 0,
        ),
      ],
      range,
      DateTime(2026, 12, 6),
    );
    expect(series.hasPartialIntervals, true);
    expect(series.buckets.first.start, DateTime(2026, 10, 15));
    expect(series.buckets.first.endExclusive, DateTime(2026, 10, 19));
    expect(series.buckets.last.start, DateTime(2026, 11, 30));
    expect(series.buckets.last.endExclusive, DateTime(2026, 12, 7));
    expect(series.buckets.fold<int>(0, (sum, b) => sum + b.incomeMinor), 12300);
    expect(
      series.buckets.where((b) => b.incomeMinor == 0 && b.expenseMinor == 0),
      isNotEmpty,
    );
  });

  test('tick labels remain ordered and include both timeline endpoints at every width', () {
    for (final count in [1, 2, 3, 7, 13, 14, 30, 365]) {
      for (final width in [70.0, 240.0, 390.0, 900.0, 1280.0]) {
        final ticks = cashflowTickIndices(count, width);
        expect(ticks.first, 0);
        expect(ticks.last, count - 1);
        expect(ticks.toSet().length, ticks.length);
        expect(ticks.length, lessThanOrEqualTo(8));
        for (var i = 1; i < ticks.length; i++)
          expect(ticks[i], greaterThan(ticks[i - 1]));
      }
    }
    expect(cashflowTickIndices(0, 390), isEmpty);
    expect(cashflowTickIndices(13, 900), [0, 2, 4, 6, 8, 10, 12]);
  });
}
