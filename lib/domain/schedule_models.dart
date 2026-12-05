import 'models.dart';

enum ScheduleFrequency { weekly, fortnightly, monthly, yearly }

String scheduleFrequencyLabel(ScheduleFrequency value) => switch (value) {
  ScheduleFrequency.weekly => 'Every week',
  ScheduleFrequency.fortnightly => 'Every 2 weeks',
  ScheduleFrequency.monthly => 'Every month',
  ScheduleFrequency.yearly => 'Every year',
};

bool isLiquidAccount(Account account) =>
    account.currency == 'USD' &&
    [
      AccountKind.checking,
      AccountKind.savings,
      AccountKind.cash,
    ].contains(account.kind);

class ScheduledItem {
  const ScheduledItem({
    this.id = '',
    required this.name,
    required this.accountId,
    required this.kind,
    required this.amountMinor,
    required this.frequency,
    required this.firstDueOn,
    this.endsOn,
    this.enabled = true,
    this.note = '',
    this.skippedOn = const [],
  });

  final String id, name, accountId, note;
  final FlowKind kind;
  final int amountMinor;
  final ScheduleFrequency frequency;
  final DateTime firstDueOn;
  final DateTime? endsOn;
  final bool enabled;
  final List<DateTime> skippedOn;

  ScheduledItem copyWith({bool? enabled}) => ScheduledItem(
    id: id,
    name: name,
    accountId: accountId,
    kind: kind,
    amountMinor: amountMinor,
    frequency: frequency,
    firstDueOn: firstDueOn,
    endsOn: endsOn,
    enabled: enabled ?? this.enabled,
    note: note,
    skippedOn: skippedOn,
  );
}

void validateScheduledItem(ScheduledItem item) {
  if (item.name.trim().isEmpty || item.name.length > 120)
    throw const FormatException('Give the plan a name of 1–120 characters.');
  if (item.accountId.isEmpty)
    throw const FormatException('Choose a checking, savings, or cash account.');
  if (item.kind == FlowKind.transfer)
    throw const FormatException('A plan must be a bill or income.');
  if (item.amountMinor <= 0 || item.amountMinor > maxMoneyMinor)
    throw const FormatException(
      'Enter a positive planned amount within the supported limit.',
    );
  if (item.note.length > 2000)
    throw const FormatException('Keep the note within 2,000 characters.');
  _validateDate(item.firstDueOn);
  if (item.endsOn case final end?) {
    _validateDate(end);
    if (_ordinal(end) < _ordinal(item.firstDueOn))
      throw const FormatException(
        'The end date must be on or after the first due date.',
      );
  }
  if (item.skippedOn.length > 10000)
    throw const FormatException('This plan has too many skipped occurrences.');
  for (final date in item.skippedOn) {
    _validateDate(date);
    if (!isScheduledOccurrence(item, date))
      throw const FormatException(
        'A skipped date must match the plan’s recurrence.',
      );
  }
}

/// Ignores enabled/skipped status so stored exceptions can be restored safely.
bool isScheduledOccurrence(ScheduledItem item, DateTime date) {
  final first = item.firstDueOn;
  final day = _ordinal(date);
  if (date.year < 1900 ||
      date.year > 2200 ||
      day < _ordinal(first) ||
      (item.endsOn != null && day > _ordinal(item.endsOn!)))
    return false;
  return switch (item.frequency) {
    ScheduleFrequency.weekly => (day - _ordinal(first)) % 7 == 0,
    ScheduleFrequency.fortnightly => (day - _ordinal(first)) % 14 == 0,
    ScheduleFrequency.monthly =>
      date.day == _clampedDay(date.year, date.month, first.day),
    ScheduleFrequency.yearly =>
      date.month == first.month &&
          date.day == _clampedDay(date.year, first.month, first.day),
  };
}

class ScheduledOccurrence {
  const ScheduledOccurrence({required this.item, required this.date});
  final ScheduledItem item;
  final DateTime date;
  int get signedAmountMinor =>
      item.kind == FlowKind.income ? item.amountMinor : -item.amountMinor;
}

/// Inclusive calendar bounds; calculations never add local 24-hour durations.
List<ScheduledOccurrence> scheduledOccurrences(
  Iterable<ScheduledItem> items,
  DateTime from,
  DateTime through, {
  int limit = 10000,
}) {
  _validateDate(from);
  _validateDate(through);
  if (limit < 1 || limit > 10000)
    throw const FormatException('Invalid occurrence limit.');
  if (_ordinal(through) < _ordinal(from)) return const [];
  final result = <ScheduledOccurrence>[];
  for (final item in items) {
    validateScheduledItem(item);
    if (!item.enabled) continue;
    final skipped = item.skippedOn.map(_ordinal).toSet();
    final anchor = item.firstDueOn;
    final firstDay = _ordinal(from) > _ordinal(anchor)
        ? _ordinal(from)
        : _ordinal(anchor);
    final lastDay =
        item.endsOn != null && _ordinal(item.endsOn!) < _ordinal(through)
        ? _ordinal(item.endsOn!)
        : _ordinal(through);
    if (lastDay < firstDay) continue;
    void include(DateTime candidate) {
      final value = _ordinal(candidate);
      if (value < firstDay || value > lastDay || skipped.contains(value))
        return;
      if (result.length >= limit)
        throw const FormatException(
          'Too many planned occurrences. Shorten the forecast or reduce active plans.',
        );
      result.add(
        ScheduledOccurrence(item: item, date: calendarDate(candidate)),
      );
    }

    switch (item.frequency) {
      case ScheduleFrequency.weekly:
      case ScheduleFrequency.fortnightly:
        final interval = item.frequency == ScheduleFrequency.weekly ? 7 : 14;
        final offset =
            ((firstDay - _ordinal(anchor)) + interval - 1) ~/ interval;
        for (
          var day = _ordinal(anchor) + offset * interval;
          day <= lastDay;
          day += interval
        ) {
          include(_fromOrdinal(day));
        }
      case ScheduleFrequency.monthly:
        final start = _fromOrdinal(firstDay);
        final end = _fromOrdinal(lastDay);
        for (
          var month = start.year * 12 + start.month - 1;
          month <= end.year * 12 + end.month - 1;
          month++
        ) {
          final year = month ~/ 12;
          final number = month % 12 + 1;
          include(
            DateTime(year, number, _clampedDay(year, number, anchor.day)),
          );
        }
      case ScheduleFrequency.yearly:
        for (
          var year = _fromOrdinal(firstDay).year;
          year <= _fromOrdinal(lastDay).year;
          year++
        ) {
          include(
            DateTime(
              year,
              anchor.month,
              _clampedDay(year, anchor.month, anchor.day),
            ),
          );
        }
    }
  }
  result.sort((a, b) {
    final date = _ordinal(a.date).compareTo(_ordinal(b.date));
    if (date != 0) return date;
    final kind = (a.item.kind == FlowKind.expense ? 0 : 1).compareTo(
      b.item.kind == FlowKind.expense ? 0 : 1,
    );
    if (kind != 0) return kind;
    return a.item.id.compareTo(b.item.id);
  });
  return List.unmodifiable(result);
}

class CashForecastPoint {
  const CashForecastPoint({required this.date, required this.balanceMinor});
  final DateTime date;
  final int balanceMinor;
}

class CashForecast {
  const CashForecast({
    required this.startsOn,
    required this.endsOn,
    required this.openingMinor,
    required this.incomeMinor,
    required this.expenseMinor,
    required this.endingMinor,
    required this.lowestMinor,
    required this.lowestOn,
    required this.points,
    required this.occurrences,
  });
  final DateTime startsOn, endsOn, lowestOn;
  final int openingMinor, incomeMinor, expenseMinor, endingMinor, lowestMinor;
  final List<CashForecastPoint> points;
  final List<ScheduledOccurrence> occurrences;
}

CashForecast buildCashForecast({
  required Iterable<Account> accounts,
  required Iterable<ScheduledItem> items,
  required DateTime today,
  int days = 30,
}) {
  _validateDate(today);
  if (days < 1 || days > 366)
    throw const FormatException('Forecasts support 1–366 days.');
  final start = calendarDate(today);
  final end = _fromOrdinal(_ordinal(start) + days - 1);
  _validateDate(end);
  final liquid = accounts.where(isLiquidAccount).toList();
  final ids = liquid.map((account) => account.id).toSet();
  final plans = items.toList();
  for (final item in plans.where((item) => item.enabled)) {
    if (!ids.contains(item.accountId))
      throw const FormatException(
        'An active plan needs a checking, savings, or cash account. Edit or pause it before forecasting.',
      );
  }
  final occurrences = scheduledOccurrences(plans, start, end);
  final opening = liquid.fold<int>(
    0,
    (sum, account) =>
        sum + (account.reportedBalanceMinor ?? account.balanceMinor),
  );
  var balance = opening;
  var lowest = opening;
  var lowestOn = start;
  var income = 0;
  var expense = 0;
  final points = <CashForecastPoint>[];
  var next = 0;
  for (var day = _ordinal(start); day <= _ordinal(end); day++) {
    while (next < occurrences.length &&
        _ordinal(occurrences[next].date) == day) {
      final occurrence = occurrences[next++];
      balance += occurrence.signedAmountMinor;
      if (occurrence.item.kind == FlowKind.income) {
        income += occurrence.item.amountMinor;
      } else {
        expense += occurrence.item.amountMinor;
      }
      if (balance < lowest) {
        lowest = balance;
        lowestOn = occurrence.date;
      }
    }
    points.add(
      CashForecastPoint(date: _fromOrdinal(day), balanceMinor: balance),
    );
  }
  return CashForecast(
    startsOn: start,
    endsOn: end,
    openingMinor: opening,
    incomeMinor: income,
    expenseMinor: expense,
    endingMinor: balance,
    lowestMinor: lowest,
    lowestOn: lowestOn,
    points: List.unmodifiable(points),
    occurrences: occurrences,
  );
}

void _validateDate(DateTime date) {
  if (date.year < 1900 || date.year > 2200)
    throw const FormatException('Plan dates must be between 1900 and 2200.');
}

int _ordinal(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;
DateTime _fromOrdinal(int day) {
  final utc = DateTime.fromMillisecondsSinceEpoch(
    day * Duration.millisecondsPerDay,
    isUtc: true,
  );
  return DateTime(utc.year, utc.month, utc.day);
}

int _clampedDay(int year, int month, int anchor) {
  final last = DateTime.utc(year, month + 1, 0).day;
  return anchor < last ? anchor : last;
}
