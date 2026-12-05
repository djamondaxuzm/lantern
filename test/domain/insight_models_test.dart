import 'package:cashflow/domain/insight_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:flutter_test/flutter_test.dart';

LedgerEntry entry(
  DateTime date, {
  int amount = -1299,
  String id = '',
  String account = 'checking',
  String payee = 'Music subscription',
  FlowKind kind = FlowKind.expense,
  bool pending = false,
  bool review = false,
}) => LedgerEntry(
  id: id.isEmpty ? date.toIso8601String() : id,
  accountId: account,
  occurredOn: date,
  payee: payee,
  category: 'Subscriptions',
  kind: kind,
  amountMinor: amount,
  isPending: pending,
  needsReview: review,
);

void main() {
  test('comparison has equal calendar days across leap year and DST, without comparing all-time', () {
    final current = DateRange(
      start: DateTime(2024, 3, 1),
      endExclusive: DateTime(2024, 4, 1),
    );
    final prior = previousInsightRange(current)!;
    expect(prior.start, DateTime(2024, 1, 30));
    expect(prior.endExclusive, DateTime(2024, 3, 1));
    expect(insightDay(prior.endExclusive!) - insightDay(prior.start!), 31);
    expect(
      previousInsightRange(DateRange(endExclusive: DateTime(2026, 1, 1))),
      isNull,
    );
  });

  test('month-end candidate preserves evidence and amount change; plans suppress duplicates', () {
    final observations = [
      entry(DateTime(2026, 1, 31)),
      entry(DateTime(2026, 2, 28)),
      entry(DateTime(2026, 3, 31), amount: -1499),
    ];
    final candidate = detectRecurringCandidates(
      observations,
      now: DateTime(2026, 4, 2),
    ).single;
    expect(candidate.frequency, ScheduleFrequency.monthly);
    expect(candidate.nextExpectedOn, DateTime(2026, 4, 30));
    expect(candidate.latestAmountMinor, 1499);
    expect(candidate.changeMinor, 200);
    final converted = ScheduledItem(
      name: candidate.merchant,
      accountId: candidate.accountId,
      kind: candidate.kind,
      amountMinor: candidate.latestAmountMinor,
      frequency: candidate.frequency,
      firstDueOn: candidate.planAnchorOn,
    );
    expect(
      scheduledOccurrences(
        [converted],
        DateTime(2026, 4, 2),
        DateTime(2026, 5, 31),
      ).map((e) => e.date),
      [DateTime(2026, 4, 30), DateTime(2026, 5, 31)],
    );
    expect(candidate.evidence.map((e) => e.amountMinor), [-1299, -1299, -1499]);
    final planned = detectRecurringCandidates(
      observations,
      now: DateTime(2026, 4, 2),
      plans: [
        ScheduledItem(
          name: ' MUSIC SUBSCRIPTION ',
          accountId: 'checking',
          kind: FlowKind.expense,
          amountMinor: 1499,
          frequency: ScheduleFrequency.monthly,
          firstDueOn: DateTime(2026, 4, 30),
          enabled: false,
        ),
      ],
    ).single;
    expect(
      planned.alreadyPlanned,
      isTrue,
      reason: 'Paused plans must not silently be duplicated',
    );
  });

  test('yearly needs three actual years; weekly income and half-month cadence are distinct', () {
    final annual = detectRecurringCandidates([
      for (final year in [2024, 2025, 2026]) entry(DateTime(year, 2, 29)),
    ], now: DateTime(2026, 3, 2));
    // DateTime normalizes non-leap Feb29 to Mar1, so this data is not a stable
    // month-specific annual sequence and should not be invented as one.
    expect(annual, isEmpty);
    final leap = detectRecurringCandidates([
      entry(DateTime(2024, 2, 29)),
      entry(DateTime(2025, 2, 28)),
      entry(DateTime(2026, 2, 28)),
    ], now: DateTime(2026, 3, 1)).single;
    expect(leap.frequency, ScheduleFrequency.yearly);
    expect(leap.nextExpectedOn, DateTime(2027, 2, 28));
    final salary = detectRecurringCandidates([
      for (final day in [1, 15, 29])
        entry(DateTime(2026, 5, day), amount: 200000, kind: FlowKind.income),
    ], now: DateTime(2026, 6, 1)).single;
    expect(salary.frequency, ScheduleFrequency.fortnightly);
    expect(salary.nextExpectedOn, DateTime(2026, 6, 12));
  });

  test(
    'exclude refunds, reversals, pending, transfers, review and future records',
    () {
      final dates = [
        DateTime(2026, 1, 10),
        DateTime(2026, 2, 10),
        DateTime(2026, 3, 10),
      ];
      for (final entries in [
        dates.map((d) => entry(d, amount: 100)),
        dates.map((d) => entry(d, amount: -100, kind: FlowKind.income)),
        dates.map((d) => entry(d, pending: true)),
        dates.map((d) => entry(d, review: true)),
        dates.map((d) => entry(d, kind: FlowKind.transfer)),
      ]) {
        expect(
          detectRecurringCandidates(entries, now: DateTime(2026, 3, 11)),
          isEmpty,
        );
      }
      expect(
        detectRecurringCandidates(dates.map(entry), now: DateTime(2026, 2, 11)),
        isEmpty,
      );
      expect(
        detectRecurringCandidates(dates.map(entry), now: DateTime(2026, 7, 1)),
        isEmpty,
        reason: 'Dormant history must not promise a future bill',
      );
    },
  );

  test('unclamped monthly suggestions start at their next date instead of past history', () {
    final candidate = detectRecurringCandidates([
      entry(DateTime(2026, 9, 5)),
      entry(DateTime(2026, 10, 5)),
      entry(DateTime(2026, 11, 5)),
    ], now: DateTime(2026, 12, 1)).single;
    expect(candidate.planAnchorOn, DateTime(2026, 12, 5));
  });

  test('separate accounts, irregular spending and same-day duplicate charges are not combined', () {
    final data = [
      entry(DateTime(2026, 1, 10)),
      entry(DateTime(2026, 2, 10), account: 'other'),
      entry(DateTime(2026, 3, 10)),
    ];
    expect(
      detectRecurringCandidates(data, now: DateTime(2026, 3, 12)),
      isEmpty,
    );
    expect(
      detectRecurringCandidates([
        entry(DateTime(2026, 1, 1)),
        entry(DateTime(2026, 2, 15)),
        entry(DateTime(2026, 3, 18)),
      ], now: DateTime(2026, 3, 19)),
      isEmpty,
    );
    expect(
      detectRecurringCandidates([
        entry(DateTime(2026, 1, 10)),
        entry(DateTime(2026, 2, 10)),
        entry(DateTime(2026, 3, 10)),
        entry(DateTime(2026, 3, 10), id: 'duplicate'),
      ], now: DateTime(2026, 3, 12)),
      isEmpty,
    );
  });
}
