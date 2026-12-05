import 'models.dart';
import 'schedule_models.dart';

enum InsightDimension { category, merchant }

/// Uses the same ASCII case folding as SQLite lower(), without removing parts
/// of a merchant name that could distinguish two genuinely different payees.
String insightMerchantKey(String value) => value.trim().replaceAllMapped(
  RegExp('[A-Z]'),
  (match) => match[0]!.toLowerCase(),
);

class CashflowComparison {
  const CashflowComparison({
    required this.range,
    required this.current,
    this.previousRange,
    this.previous,
  });
  final DateRange range;
  final CashflowReport current;
  final DateRange? previousRange;
  final CashflowReport? previous;
}

/// The preceding equal number of calendar days; avoids DST-duration errors.
DateRange? previousInsightRange(DateRange range) {
  final start = range.start, end = range.endExclusive;
  if (start == null || end == null) return null;
  final days = insightDay(end) - insightDay(start);
  return DateRange(
    start: insightDate(insightDay(start) - days),
    endExclusive: start,
  );
}

class InsightGroup {
  const InsightGroup({
    required this.value,
    required this.label,
    required this.incomeMinor,
    required this.expenseMinor,
    required this.count,
  });
  final String value, label;
  final int incomeMinor, expenseMinor, count;
  int get netMinor => incomeMinor - expenseMinor;
}

class InsightDetail {
  const InsightDetail({required this.entry, required this.includedAmountMinor});
  final LedgerEntry entry;

  /// A category drilldown may include only some split allocations.
  final int includedAmountMinor;
}

class InsightDetailPage {
  const InsightDetailPage({required this.rows, required this.hasMore});
  final List<InsightDetail> rows;
  final bool hasMore;
}

class NetWorthSnapshot {
  const NetWorthSnapshot({
    required this.day,
    required this.capturedAt,
    required this.assetsMinor,
    required this.debtsMinor,
    required this.accountCount,
    this.oldestBankBalanceAt,
    this.staleBankCount = 0,
  });
  final DateTime day, capturedAt;
  final DateTime? oldestBankBalanceAt;
  final int assetsMinor, debtsMinor, accountCount, staleBankCount;
  int get netMinor => assetsMinor - debtsMinor;
}

class RecurringCandidate {
  const RecurringCandidate({
    required this.accountId,
    required this.merchant,
    required this.kind,
    required this.frequency,
    required this.evidence,
    required this.nextExpectedOn,
    this.alreadyPlanned = false,
  });
  final String accountId, merchant;
  final FlowKind kind;
  final ScheduleFrequency frequency;

  /// Ordered oldest to newest, actual posted transactions only.
  final List<LedgerEntry> evidence;
  final DateTime nextExpectedOn;
  final bool alreadyPlanned;
  int get latestAmountMinor => evidence.last.amountMinor.abs();
  int get priorAmountMinor => evidence[evidence.length - 2].amountMinor.abs();
  int get changeMinor => latestAmountMinor - priorAmountMinor;

  /// Starting a Jan31 cadence at its next Feb28 occurrence would permanently
  /// drift it to the 28th. Reuse a real observed anchor; planning ignores past
  /// occurrences and therefore does not invent historical transactions.
  DateTime get planAnchorOn {
    if (frequency == ScheduleFrequency.weekly ||
        frequency == ScheduleFrequency.fortnightly)
      return nextExpectedOn;
    final anchor = evidence
        .map((entry) => entry.occurredOn.day)
        .reduce((a, b) => a > b ? a : b);
    if (nextExpectedOn.day == anchor) return nextExpectedOn;
    return evidence
        .lastWhere((entry) => entry.occurredOn.day == anchor)
        .occurredOn;
  }
}

class InsightsBundle {
  const InsightsBundle({
    required this.asOf,
    required this.comparison,
    required this.accountId,
    required this.snapshots,
    required this.categories,
    required this.merchants,
    required this.recurring,
    this.categoriesTruncated = false,
    this.merchantsTruncated = false,
    this.recurringTruncated = false,
  });
  final DateTime asOf;
  final String? accountId;
  final CashflowComparison comparison;
  final List<NetWorthSnapshot> snapshots;
  final List<InsightGroup> categories, merchants;
  final List<RecurringCandidate> recurring;
  final bool categoriesTruncated, merchantsTruncated, recurringTruncated;
}

/// Conservative pattern discovery, not a claim that a charge is a subscription.
/// Exact normalized merchant + account + direction; at least three consecutive
/// observations and no same-day duplicates. Refunds/reversals are not bills/pay.
List<RecurringCandidate> detectRecurringCandidates(
  Iterable<LedgerEntry> entries, {
  required DateTime now,
  Iterable<ScheduledItem> plans = const [],
  int limit = 30,
}) {
  if (limit < 1 || limit > 100) throw ArgumentError('Invalid candidate limit.');
  final groups = <(String, String, FlowKind), List<LedgerEntry>>{};
  final today = insightDay(now);
  for (final entry in entries) {
    if (entry.isPending ||
        entry.needsReview ||
        entry.kind == FlowKind.transfer ||
        insightDay(entry.occurredOn) > today ||
        (entry.kind == FlowKind.expense && entry.amountMinor >= 0) ||
        (entry.kind == FlowKind.income && entry.amountMinor <= 0))
      continue;
    final key = (entry.accountId, insightMerchantKey(entry.payee), entry.kind);
    groups.putIfAbsent(key, () => []).add(entry);
  }
  final result = <RecurringCandidate>[];
  for (final entry in groups.entries) {
    final observations = entry.value
      ..sort((a, b) => a.occurredOn.compareTo(b.occurredOn));
    if (observations.length < 3) continue;
    // Recent stable sequences matter; a long-ago cadence must not dominate.
    final evidence = observations
        .skip(observations.length > 8 ? observations.length - 8 : 0)
        .toList();
    if (evidence.map((e) => insightDay(e.occurredOn)).toSet().length !=
        evidence.length)
      continue;
    ScheduleFrequency? frequency;
    bool everyGap(int expected, int tolerance) {
      for (var i = 1; i < evidence.length; i++) {
        final gap =
            insightDay(evidence[i].occurredOn) -
            insightDay(evidence[i - 1].occurredOn);
        if ((gap - expected).abs() > tolerance) return false;
      }
      return true;
    }

    bool calendarCadence(int months) {
      for (var i = 1; i < evidence.length; i++) {
        final a = evidence[i - 1].occurredOn, b = evidence[i].occurredOn;
        if ((b.year - a.year) * 12 + b.month - a.month != months) return false;
        final bothMonthEnd =
            a.day >= DateTime(a.year, a.month + 1, 0).day - 2 &&
            b.day >= DateTime(b.year, b.month + 1, 0).day - 2;
        if (!bothMonthEnd && (a.day - b.day).abs() > 3) return false;
      }
      return true;
    }

    if (everyGap(7, 1)) {
      frequency = ScheduleFrequency.weekly;
    } else if (everyGap(14, 2)) {
      frequency = ScheduleFrequency.fortnightly;
    } else if (calendarCadence(1)) {
      frequency = ScheduleFrequency.monthly;
    } else if (calendarCadence(12)) {
      frequency = ScheduleFrequency.yearly;
    }
    if (frequency == null) continue;
    final last = evidence.last.occurredOn;
    final maximumAge = switch (frequency) {
      ScheduleFrequency.weekly => 16,
      ScheduleFrequency.fortnightly => 30,
      ScheduleFrequency.monthly => 65,
      ScheduleFrequency.yearly => 400,
    };
    if (today - insightDay(last) > maximumAge) continue;
    // Preserve observed month-end anchors (Jan31/Feb28/Mar31 -> Apr30).
    final anchor = evidence
        .map((e) => e.occurredOn.day)
        .reduce((a, b) => a > b ? a : b);
    DateTime next = last;
    do {
      next = switch (frequency) {
        ScheduleFrequency.weekly => insightDate(insightDay(next) + 7),
        ScheduleFrequency.fortnightly => insightDate(insightDay(next) + 14),
        ScheduleFrequency.monthly => _insightMonth(
          next.year,
          next.month + 1,
          anchor,
        ),
        ScheduleFrequency.yearly => _insightMonth(
          next.year + 1,
          last.month,
          anchor,
        ),
      };
    } while (insightDay(next) < today);
    result.add(
      RecurringCandidate(
        accountId: entry.key.$1,
        merchant: evidence.last.payee,
        kind: entry.key.$3,
        frequency: frequency,
        evidence: List.unmodifiable(evidence),
        nextExpectedOn: next,
        alreadyPlanned: plans.any(
          (plan) =>
              plan.accountId == entry.key.$1 &&
              plan.kind == entry.key.$3 &&
              insightMerchantKey(plan.name) == entry.key.$2,
        ),
      ),
    );
  }
  result.sort((a, b) {
    final latest = b.evidence.last.occurredOn.compareTo(
      a.evidence.last.occurredOn,
    );
    if (latest != 0) return latest;
    final merchant = a.merchant.compareTo(b.merchant);
    return merchant != 0 ? merchant : a.accountId.compareTo(b.accountId);
  });
  return List.unmodifiable(result.take(limit));
}

int insightDay(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;
DateTime insightDate(int day) {
  final value = DateTime.fromMillisecondsSinceEpoch(
    day * Duration.millisecondsPerDay,
    isUtc: true,
  );
  return DateTime(value.year, value.month, value.day);
}

DateTime _insightMonth(int year, int month, int anchor) {
  final first = DateTime(year, month);
  final last = DateTime(first.year, first.month + 1, 0).day;
  return DateTime(first.year, first.month, anchor > last ? last : anchor);
}
