import 'package:cashflow/domain/cash_scenario.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/schedule_models.dart';
import 'package:flutter_test/flutter_test.dart';

Account cash({
  String id = 'checking',
  int balance = 100000,
  int? reported,
  AccountKind kind = AccountKind.checking,
  String currency = 'USD',
}) => Account(
  id: id,
  name: id,
  institution: 'Synthetic bank',
  kind: kind,
  currency: currency,
  openingBalanceMinor: balance,
  balanceMinor: balance,
  reportedBalanceMinor: reported,
);
ScheduledItem plan(
  String id,
  int amount,
  DateTime first, {
  String accountId = 'checking',
  FlowKind kind = FlowKind.expense,
  ScheduleFrequency frequency = ScheduleFrequency.monthly,
  List<DateTime> skips = const [],
}) => ScheduledItem(
  id: id,
  name: id,
  accountId: accountId,
  kind: kind,
  amountMinor: amount,
  frequency: frequency,
  firstDueOn: first,
  skippedOn: skips,
);
CashScenarioChange change(String id, int amount, DateTime date) =>
    CashScenarioChange(
      id: id,
      label: id,
      date: date,
      signedAmountMinor: amount,
    );

void main() {
  final today = DateTime(2026, 12, 7);
  test(
    'baseline is the selected recorded cash balance and its saved plans only',
    () {
      final account = cash(balance: 1, reported: 100000);
      final plans = [
        plan('rent', 75000, DateTime(2026, 12, 10)),
        plan('salary', 200000, DateTime(2026, 12, 15), kind: FlowKind.income),
        plan('different account', 99999999, today, accountId: 'savings'),
      ];
      final base = CashScenarioBaseline.build(
        account: account,
        plans: plans,
        today: today,
      );
      final old = buildCashForecast(
        accounts: [account],
        items: plans.take(2),
        today: today,
      );
      final result = base.compare([]);
      expect(base.openingMinor, 100000);
      expect(base.plannedOccurrenceCount, 2);
      expect(
        base.points.map((p) => p.balanceMinor),
        old.points.map((p) => p.balanceMinor),
      );
      expect(result.scenario.endingMinor, 225000);
      expect(result.scenario.lowestMinor, 25000);
      expect(result.scenario.lowestOn, DateTime(2026, 12, 10));
      expect(result.endingDifferenceMinor, 0);
      expect(account.balanceMinor, 1);
      expect(plans.length, 3);
    },
  );
  test('one-off expense and refund reconcile every closing day and buffer shortfall exactly', () {
    final base = CashScenarioBaseline.build(
      account: cash(),
      today: today,
      plans: [
        plan('rent', 75000, DateTime(2026, 12, 10)),
        plan('salary', 200000, DateTime(2026, 12, 15), kind: FlowKind.income),
      ],
    );
    final result = base.compare([
      change('repair', -40000, DateTime(2026, 12, 8)),
      change('refund', 10000, DateTime(2026, 12, 9)),
    ], bufferMinor: 50000);
    expect(result.baseline.firstBelowBufferOn, DateTime(2026, 12, 10));
    expect(result.baseline.shortfallMinor, 25000);
    expect(result.scenario.endingMinor, 195000);
    expect(result.scenario.lowestMinor, -5000);
    expect(result.scenario.firstBelowBufferOn, DateTime(2026, 12, 10));
    expect(result.scenario.shortfallMinor, 55000);
    expect(result.scenario.belowBufferDays, 5);
    expect(result.endingDifferenceMinor, -30000);
    expect(result.scenario.points[1].balanceMinor, 60000);
    expect(result.scenario.points[2].balanceMinor, 70000);
  });
  test('same-day deposits and payments use day-end totals and never invent intraday order', () {
    final plans = [
      plan('payment', 20000, today),
      plan('deposit', 20000, today, kind: FlowKind.income),
    ];
    final base = CashScenarioBaseline.build(
      account: cash(balance: 10000),
      plans: plans,
      today: today,
    );
    final old = buildCashForecast(
      accounts: [cash(balance: 10000)],
      items: plans,
      today: today,
    );
    expect(old.lowestMinor, -10000);
    final result = base.compare([
      change('purchase', -25000, today),
      change('reimbursement', 25000, today),
    ]);
    expect(result.scenario.lowestMinor, 10000);
    expect(result.scenario.firstBelowBufferOn, isNull);
  });
  test(
    'negative opening is shown separately from a recovered first day-end',
    () {
      final base = CashScenarioBaseline.build(
        account: cash(balance: -1000),
        plans: [plan('pay', 2000, today, kind: FlowKind.income)],
        today: today,
      );
      final result = base.compare([]);
      expect(result.baseline.openingMinor, -1000);
      expect(result.baseline.lowestMinor, 1000);
      expect(result.baseline.firstBelowBufferOn, isNull);
    },
  );
  test('today and inclusive last day count, but dates outside the horizon are rejected', () {
    final base = CashScenarioBaseline.build(
      account: cash(),
      plans: [],
      today: today,
    );
    expect(base.endsOn, DateTime(2027, 1, 5));
    expect(base.points.length, 30);
    expect(
      base.compare([
        change('today', -1, today),
        change('last', 2, base.endsOn),
      ]).endingDifferenceMinor,
      1,
    );
    for (final date in [DateTime(2026, 12, 6), DateTime(2027, 1, 6)]) {
      expect(
        () => base.compare([change('outside', 1, date)]),
        throwsFormatException,
      );
    }
  });
  test(
    'shared recurrence retains month-end, leap days and skipped occurrences',
    () {
      final base = CashScenarioBaseline.build(
        account: cash(),
        today: DateTime(2028, 1, 31),
        days: 90,
        plans: [
          plan(
            'month end',
            10000,
            DateTime(2028, 1, 31),
            skips: [DateTime(2028, 2, 29)],
          ),
        ],
      );
      expect(base.plannedOccurrenceCount, 2);
      expect(base.points.last.balanceMinor, 80000);
      final result = base.compare([
        change('leap refund', 100, DateTime(2028, 2, 29)),
      ]);
      expect(result.endingDifferenceMinor, 100);
      expect(
        result.scenario.points
            .where((p) => p.date == DateTime(2028, 2, 29))
            .single
            .balanceMinor,
        90100,
      );
    },
  );
  test('daily date progression is calendar-based across daylight-saving boundaries', () {
    final base = CashScenarioBaseline.build(
      account: cash(),
      today: DateTime(2026, 3, 1, 23, 59),
      plans: [],
      days: 30,
    );
    expect(
      base.points.map((point) => point.date),
      List.generate(30, (index) => DateTime(2026, 3, index + 1)),
    );
    expect(
      base.compare([
        change('after DST', -1, DateTime.utc(2026, 3, 9, 18)),
      ]).endingDifferenceMinor,
      -1,
    );
  });
  test(
    'buffer equality is not a shortfall and low-point ties keep the first date',
    () {
      final base = CashScenarioBaseline.build(
        account: cash(balance: 100),
        today: today,
        plans: [],
      );
      expect(
        base.compare([], bufferMinor: 100).baseline.firstBelowBufferOn,
        isNull,
      );
      final result = base.compare([], bufferMinor: 101);
      expect(result.baseline.firstBelowBufferOn, today);
      expect(result.baseline.lowestOn, today);
      expect(result.baseline.shortfallMinor, 1);
      expect(result.baseline.belowBufferDays, 30);
    },
  );
  test('unsupported accounts, dates and horizons fail explicitly', () {
    for (final account in [
      cash(kind: AccountKind.creditCard),
      cash(kind: AccountKind.asset),
      cash(kind: AccountKind.liability),
      cash(currency: 'EUR'),
      cash(id: ''),
    ]) {
      expect(
        () => CashScenarioBaseline.build(
          account: account,
          plans: [],
          today: today,
        ),
        throwsFormatException,
      );
    }
    for (final days in [0, 29, 365]) {
      expect(
        () => CashScenarioBaseline.build(
          account: cash(),
          plans: [],
          today: today,
          days: days,
        ),
        throwsFormatException,
      );
    }
    expect(
      () => CashScenarioBaseline.build(
        account: cash(),
        plans: [],
        today: DateTime(2200, 12, 31),
      ),
      throwsFormatException,
    );
    expect(
      CashScenarioBaseline.build(
        account: cash(),
        plans: [],
        today: today,
        days: 180,
      ).points.length,
      180,
    );
  });
  test(
    'invalid amounts, duplicate identifiers and too many changes are rejected',
    () {
      final base = CashScenarioBaseline.build(
        account: cash(),
        plans: [],
        today: today,
      );
      for (final rows in <List<CashScenarioChange>>[
        [change('zero', 0, today)],
        [change('large', maxMoneyMinor + 1, today)],
        [change('large negative', -maxMoneyMinor - 1, today)],
        [change('same', 1, today), change('same', 2, today)],
        [change('', 1, today)],
        [
          CashScenarioChange(
            id: 'blank',
            label: ' ',
            date: today,
            signedAmountMinor: 1,
          ),
        ],
        List.generate(21, (index) => change('$index', 1, today)),
      ]) {
        expect(() => base.compare(rows), throwsFormatException);
      }
      expect(() => base.compare([], bufferMinor: -1), throwsFormatException);
      expect(
        () => base.compare([], bufferMinor: maxMoneyMinor + 1),
        throwsFormatException,
      );
      expect(
        base
            .compare(List.generate(20, (index) => change('$index', 1, today)))
            .endingDifferenceMinor,
        20,
      );
    },
  );
  test(
    'exact-integer overflow fails instead of rounding or wrapping a projection',
    () {
      final nearLimit = CashScenarioBaseline.build(
        account: cash(balance: maxScenarioTotalMinor),
        plans: [],
        today: today,
      );
      expect(
        () => nearLimit.compare([change('one more cent', 1, today)]),
        throwsFormatException,
      );
      expect(
        nearLimit
            .compare([change('one less cent', -1, today)])
            .scenario
            .endingMinor,
        maxScenarioTotalMinor - 1,
      );
      expect(
        () => CashScenarioBaseline.build(
          account: cash(),
          plans: List.generate(
            10000,
            (index) => plan('large-$index', maxMoneyMinor, today),
          ),
          today: today,
        ),
        throwsFormatException,
      );
    },
  );
  test('cached baselines and comparison lists cannot mutate source accounts or plans', () {
    final plans = [plan('bill', 100, today)];
    final changes = [change('one', -1, today)];
    final base = CashScenarioBaseline.build(
      account: cash(),
      plans: plans,
      today: today,
    );
    final result = base.compare(changes);
    plans.clear();
    changes.clear();
    expect(base.compare([]).baseline.endingMinor, 99900);
    expect(result.changes.length, 1);
    expect(result.scenario.endingMinor, 99899);
    expect(() => result.changes.clear(), throwsUnsupportedError);
    expect(() => result.scenario.points.clear(), throwsUnsupportedError);
    expect(() => base.points.clear(), throwsUnsupportedError);
  });
}
