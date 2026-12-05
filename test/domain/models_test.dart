import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('money parsing and formatting remain exact to the cent', () {
    expect(parseMoneyMinor('0.29'), 29);
    expect(parseMoneyMinor('  -1234567.89 '), -123456789);
    expect(parseMoneyMinor('+12.3'), 1230);
    expect(parseMoneyMinor('0'), 0);
    expect(parseMoneyMinor('9999999999.99'), maxMoneyMinor);
    expect(formatMoney(-123456789), r'-$1,234,567.89');
    expect(formatMoney(1), r'$0.01');
    for (final input in [
      '',
      '.29',
      '1.001',
      'NaN',
      '1e3',
      '1,000',
      r'$2',
      '10000000000',
      '1.2.3',
    ]) {
      expect(
        () => parseMoneyMinor(input),
        throwsFormatException,
        reason: input,
      );
    }
  });

  test('last 30 days includes today and precisely 29 previous dates', () {
    final range = DateRange.forPeriod(
      ReportPeriod.last30Days,
      DateTime(2024, 3, 10, 23, 59),
    );
    expect(range.start, DateTime(2024, 2, 10));
    expect(range.endExclusive, DateTime(2024, 3, 11));
    final year = DateRange.forPeriod(
      ReportPeriod.thisYear,
      DateTime(2026, 12, 4, 15),
    );
    expect(year.start, DateTime(2026));
    expect(year.endExclusive, DateTime(2026, 12, 5));
    final all = DateRange.forPeriod(
      ReportPeriod.allTime,
      DateTime(2026, 12, 4),
    );
    expect(all.start, isNull);
    expect(all.endExclusive, DateTime(2026, 12, 5));
    expect(
      () => DateRange(
        start: DateTime(2026, 1, 2),
        endExclusive: DateTime(2026, 1, 1),
      ),
      throwsArgumentError,
    );
  });

  test('net worth uses signed current values rather than account labels', () {
    Account value(String id, AccountKind kind, int balance, {int? reported}) =>
        Account(
          id: id,
          name: id,
          institution: '',
          kind: kind,
          openingBalanceMinor: 0,
          balanceMinor: balance,
          reportedBalanceMinor: reported,
        );
    final positive = NetWorthSummary.fromAccounts([
      value('Checking', AccountKind.checking, 100000),
      value('Card debt', AccountKind.creditCard, -40000),
      value('Card overpayment', AccountKind.creditCard, -99999, reported: 5000),
      value('Overdraft', AccountKind.checking, -1000),
      value('House', AccountKind.asset, 500000),
      value('Loan', AccountKind.liability, -250000),
    ]);
    expect(positive.assetsMinor, 605000);
    expect(positive.debtsMinor, 291000);
    expect(positive.netMinor, 314000);
    final negative = NetWorthSummary.fromAccounts([
      value('Cash', AccountKind.cash, 1000),
      value('Debt', AccountKind.liability, -2500),
    ]);
    expect(negative.netMinor, -1500);
    expect(NetWorthSummary.fromAccounts([]).netMinor, 0);
  });
}
