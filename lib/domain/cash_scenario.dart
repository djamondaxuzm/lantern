import 'models.dart';
import 'schedule_models.dart';

// The same exact-integer boundary on native Dart and a future web build.
const int maxScenarioTotalMinor = 9007199254740991;
const int maxScenarioChanges = 20;
const scenarioHorizons = {30, 90, 180};

class CashScenarioChange {
  const CashScenarioChange({
    required this.id,
    required this.label,
    required this.date,
    required this.signedAmountMinor,
  });
  final String id, label;
  final DateTime date;

  /// Cash received is positive (including refunds); cash spent is negative.
  /// This never assigns a real transaction's financial classification.
  final int signedAmountMinor;
}

class CashScenarioProjection {
  const CashScenarioProjection._({
    required this.openingMinor,
    required this.endingMinor,
    required this.lowestMinor,
    required this.lowestOn,
    required this.firstBelowBufferOn,
    required this.shortfallMinor,
    required this.belowBufferDays,
    required this.points,
  });
  final int openingMinor,
      endingMinor,
      lowestMinor,
      shortfallMinor,
      belowBufferDays;
  final DateTime lowestOn;
  final DateTime? firstBelowBufferOn;
  final List<CashForecastPoint> points;
}

class CashScenarioComparison {
  const CashScenarioComparison._({
    required this.baseline,
    required this.scenario,
    required this.bufferMinor,
    required this.changes,
  });
  final CashScenarioProjection baseline, scenario;
  final int bufferMinor;
  final List<CashScenarioChange> changes;
  int get endingDifferenceMinor => scenario.endingMinor - baseline.endingMinor;
}

/// Expands saved recurrence once for a selected account and horizon. Repeated
/// what-if edits only add up to 20 changes to its bounded daily points.
class CashScenarioBaseline {
  CashScenarioBaseline._({
    required this.account,
    required this.startsOn,
    required this.endsOn,
    required this.days,
    required this.openingMinor,
    required this.points,
    required this.plannedOccurrenceCount,
  });
  final Account account;
  final DateTime startsOn, endsOn;
  final int days, openingMinor, plannedOccurrenceCount;
  final List<CashForecastPoint> points;

  factory CashScenarioBaseline.build({
    required Account account,
    required Iterable<ScheduledItem> plans,
    required DateTime today,
    int days = 30,
  }) {
    if (!isLiquidAccount(account) || account.id.isEmpty) {
      throw const FormatException(
        'Choose a USD checking, savings, or cash account.',
      );
    }
    if (!scenarioHorizons.contains(days)) {
      throw const FormatException('Choose a 30, 90, or 180 day preview.');
    }
    _validDate(today);
    final start = calendarDate(today);
    final startOrdinal = _day(start);
    final end = _date(startOrdinal + days - 1);
    _validDate(end);
    final opening = account.reportedBalanceMinor ?? account.balanceMinor;
    _exact(BigInt.from(opening));
    // Use the shared, tested recurrence, month-end, leap-day and skip rules.
    // Other accounts never contribute cash or plans to this account's preview.
    final occurrences = scheduledOccurrences(
      plans.where((plan) => plan.accountId == account.id),
      start,
      end,
    );
    final movements = List<BigInt>.filled(days, BigInt.zero);
    for (final occurrence in occurrences) {
      final index = _day(occurrence.date) - startOrdinal;
      movements[index] += BigInt.from(occurrence.signedAmountMinor);
    }
    var balance = BigInt.from(opening);
    final points = <CashForecastPoint>[];
    for (var index = 0; index < days; index++) {
      balance += movements[index];
      points.add(
        CashForecastPoint(
          date: _date(startOrdinal + index),
          balanceMinor: _exact(balance),
        ),
      );
    }
    return CashScenarioBaseline._(
      account: account,
      startsOn: start,
      endsOn: end,
      days: days,
      openingMinor: opening,
      points: List.unmodifiable(points),
      plannedOccurrenceCount: occurrences.length,
    );
  }

  CashScenarioComparison compare(
    Iterable<CashScenarioChange> changes, {
    int bufferMinor = 0,
  }) {
    if (bufferMinor < 0 || bufferMinor > maxMoneyMinor) {
      throw const FormatException(
        'Enter a cash buffer from zero to the supported amount limit.',
      );
    }
    final rows = changes.toList(growable: false);
    if (rows.length > maxScenarioChanges) {
      throw const FormatException(
        'A preview supports up to 20 temporary changes.',
      );
    }
    final ids = <String>{};
    final movements = List<BigInt>.filled(days, BigInt.zero);
    for (final change in rows) {
      if (change.id.trim().isEmpty ||
          change.id.length > 120 ||
          !ids.add(change.id)) {
        throw const FormatException(
          'Each temporary change needs a distinct identifier.',
        );
      }
      if (change.label.trim().isEmpty || change.label.length > 120) {
        throw const FormatException(
          'Give each temporary change a name of 1-120 characters.',
        );
      }
      if (change.signedAmountMinor == 0 ||
          (change.signedAmountMinor < -maxMoneyMinor ||
              change.signedAmountMinor > maxMoneyMinor)) {
        throw const FormatException(
          'Enter a nonzero change within the supported amount limit.',
        );
      }
      _validDate(change.date);
      final index = _day(change.date) - _day(startsOn);
      if (index < 0 || index >= days) {
        throw const FormatException(
          'Move or remove changes outside the selected preview dates.',
        );
      }
      movements[index] += BigInt.from(change.signedAmountMinor);
    }
    var difference = BigInt.zero;
    final altered = <CashForecastPoint>[];
    for (var index = 0; index < days; index++) {
      difference += movements[index];
      altered.add(
        CashForecastPoint(
          date: points[index].date,
          balanceMinor: _exact(
            BigInt.from(points[index].balanceMinor) + difference,
          ),
        ),
      );
    }
    // Validate the displayed difference too, rather than allowing two extreme
    // but individually valid balances to produce an imprecise delta.
    _exact(
      BigInt.from(altered.last.balanceMinor) -
          BigInt.from(points.last.balanceMinor),
    );
    return CashScenarioComparison._(
      baseline: _summarize(points, openingMinor, bufferMinor),
      scenario: _summarize(
        List.unmodifiable(altered),
        openingMinor,
        bufferMinor,
      ),
      bufferMinor: bufferMinor,
      changes: List.unmodifiable(rows),
    );
  }
}

CashScenarioProjection _summarize(
  List<CashForecastPoint> points,
  int opening,
  int buffer,
) {
  var lowest = points.first;
  DateTime? firstBelow;
  var belowDays = 0;
  for (final point in points) {
    if (point.balanceMinor < lowest.balanceMinor) lowest = point;
    if (point.balanceMinor < buffer) {
      firstBelow ??= point.date;
      belowDays++;
    }
  }
  final gap = BigInt.from(buffer) - BigInt.from(lowest.balanceMinor);
  return CashScenarioProjection._(
    openingMinor: opening,
    endingMinor: points.last.balanceMinor,
    lowestMinor: lowest.balanceMinor,
    lowestOn: lowest.date,
    firstBelowBufferOn: firstBelow,
    shortfallMinor: gap.isNegative ? 0 : _exact(gap),
    belowBufferDays: belowDays,
    points: points,
  );
}

int _exact(BigInt amount) {
  final limit = BigInt.from(maxScenarioTotalMinor);
  if (amount < -limit || amount > limit) {
    throw const FormatException(
      'This preview exceeds the exact supported cash-total range. Reduce its amounts or horizon.',
    );
  }
  return amount.toInt();
}

void _validDate(DateTime date) {
  if (date.year < 1900 || date.year > 2200) {
    throw const FormatException('Preview dates must be between 1900 and 2200.');
  }
}

int _day(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;
DateTime _date(int ordinal) {
  final utc = DateTime.fromMillisecondsSinceEpoch(
    ordinal * Duration.millisecondsPerDay,
    isUtc: true,
  );
  return DateTime(utc.year, utc.month, utc.day);
}
