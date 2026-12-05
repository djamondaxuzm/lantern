import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:flutter_test/flutter_test.dart';

ScheduledItem plan({
  String id = 'plan',
  FlowKind kind = FlowKind.expense,
  int amount = 10000,
  ScheduleFrequency frequency = ScheduleFrequency.monthly,
  DateTime? first,
  DateTime? end,
  bool enabled = true,
  List<DateTime> skips = const [],
  String accountId = 'cash',
}) => ScheduledItem(
  id: id,
  name: 'Test plan',
  accountId: accountId,
  kind: kind,
  amountMinor: amount,
  frequency: frequency,
  firstDueOn: first ?? DateTime(2026, 1, 31),
  endsOn: end,
  enabled: enabled,
  skippedOn: skips,
);
Account account(
  String id,
  AccountKind kind,
  int balance, {
  int? reported,
  int? available,
}) => Account(
  id: id,
  name: id,
  institution: '',
  kind: kind,
  openingBalanceMinor: balance,
  balanceMinor: balance,
  reportedBalanceMinor: reported,
  availableBalanceMinor: available,
);

void main() {
  test('monthly recurrence retains original anchor after short months', () {
    final occurrences = scheduledOccurrences(
      [plan()],
      DateTime(2026, 1, 1),
      DateTime(2026, 5, 1),
    );
    expect(occurrences.map((value) => value.date), [
      DateTime(2026, 1, 31),
      DateTime(2026, 2, 28),
      DateTime(2026, 3, 31),
      DateTime(2026, 4, 30),
    ]);
    expect(isScheduledOccurrence(plan(), DateTime(2026, 3, 28)), isFalse);
    expect(isScheduledOccurrence(plan(), DateTime(2025, 12, 31)), isFalse);
  });

  test('annual leap-day plans recover leap day and respect inclusive end', () {
    final item = plan(
      frequency: ScheduleFrequency.yearly,
      first: DateTime(2024, 2, 29),
      end: DateTime(2028, 2, 29),
    );
    final dates = scheduledOccurrences(
      [item],
      DateTime(2024),
      DateTime(2029),
    ).map((entry) => entry.date).toList();
    expect(dates, [
      DateTime(2024, 2, 29),
      DateTime(2025, 2, 28),
      DateTime(2026, 2, 28),
      DateTime(2027, 2, 28),
      DateTime(2028, 2, 29),
    ]);
    expect(isScheduledOccurrence(item, DateTime(2029, 2, 28)), isFalse);
  });

  test(
    'weekly and fortnightly calendar dates survive daylight-saving boundaries',
    () {
      final weekly = plan(
        frequency: ScheduleFrequency.weekly,
        first: DateTime(2026, 3, 1),
      );
      final fortnightly = plan(
        frequency: ScheduleFrequency.fortnightly,
        first: DateTime(2026, 3, 1),
      );
      expect(
        scheduledOccurrences(
          [weekly],
          DateTime(2026, 3, 1),
          DateTime(2026, 3, 30),
        ).map((value) => value.date),
        [
          DateTime(2026, 3, 1),
          DateTime(2026, 3, 8),
          DateTime(2026, 3, 15),
          DateTime(2026, 3, 22),
          DateTime(2026, 3, 29),
        ],
      );
      expect(
        scheduledOccurrences(
          [fortnightly],
          DateTime(2026, 3, 2),
          DateTime(2026, 3, 30),
        ).map((value) => value.date),
        [DateTime(2026, 3, 15), DateTime(2026, 3, 29)],
      );
    },
  );

  test(
    'skips and pause exclude forecasts but preserve valid recurrence identity',
    () {
      final item = plan(skips: [DateTime(2026, 2, 28)]);
      expect(
        isScheduledOccurrence(
          item.copyWith(enabled: false),
          DateTime(2026, 2, 28),
        ),
        isTrue,
      );
      expect(
        scheduledOccurrences(
          [item],
          DateTime(2026, 2),
          DateTime(2026, 3, 31),
        ).map((entry) => entry.date),
        [DateTime(2026, 3, 31)],
      );
      expect(
        scheduledOccurrences(
          [item.copyWith(enabled: false)],
          DateTime(2026, 2),
          DateTime(2026, 4),
        ),
        isEmpty,
      );
    },
  );

  test('forecast uses authoritative liquid balances and bills before same-day income', () {
    final accounts = [
      account(
        'cash',
        AccountKind.checking,
        99000,
        reported: 100000,
        available: 80000,
      ),
      account('savings', AccountKind.savings, 20000),
      account('overdraft', AccountKind.cash, -5000),
      account('card', AccountKind.creditCard, -25000, available: 900000),
      account('asset', AccountKind.asset, 5000000),
      account('debt', AccountKind.liability, -1000000),
    ];
    final items = [
      plan(
        id: 'pay',
        kind: FlowKind.income,
        amount: 200000,
        first: DateTime(2026, 12, 4),
      ),
      plan(id: 'bill', amount: 150000, first: DateTime(2026, 12, 4)),
      plan(
        id: 'past',
        amount: 999999,
        first: DateTime(2025, 12, 1),
        end: DateTime(2025, 12, 1),
      ),
    ];
    final forecast = buildCashForecast(
      accounts: accounts,
      items: items,
      today: DateTime(2026, 12, 4),
      days: 30,
    );
    expect(forecast.openingMinor, 115000);
    expect(forecast.incomeMinor, 200000);
    expect(forecast.expenseMinor, 150000);
    expect(forecast.endingMinor, 165000);
    expect(forecast.lowestMinor, -35000);
    expect(forecast.lowestOn, DateTime(2026, 12, 4));
    expect(forecast.points.length, 30);
    expect(forecast.endsOn, DateTime(2027, 1, 2));
    expect(
      forecast.endingMinor,
      forecast.openingMinor + forecast.incomeMinor - forecast.expenseMinor,
    );
    expect(accounts.first.balanceMinor, 99000);
  });

  test(
    'invalid amounts, dates, skips and expansion limits fail explicitly',
    () {
      expect(
        () => validateScheduledItem(plan(amount: 0)),
        throwsFormatException,
      );
      expect(
        () => validateScheduledItem(plan(kind: FlowKind.transfer)),
        throwsFormatException,
      );
      expect(
        () => validateScheduledItem(plan(end: DateTime(2026, 1, 1))),
        throwsFormatException,
      );
      expect(
        () => validateScheduledItem(plan(skips: [DateTime(2026, 2, 15)])),
        throwsFormatException,
      );
      expect(
        () => scheduledOccurrences(
          [plan(frequency: ScheduleFrequency.weekly, first: DateTime(2026))],
          DateTime(2026),
          DateTime(2027),
          limit: 10,
        ),
        throwsFormatException,
      );
      expect(
        () => buildCashForecast(
          accounts: [account('cash', AccountKind.creditCard, -10000)],
          items: [plan()],
          today: DateTime(2026),
        ),
        throwsFormatException,
      );
    },
  );
}
