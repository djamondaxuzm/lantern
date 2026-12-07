enum AccountKind { checking, savings, creditCard, cash, asset, liability }

enum FlowKind { income, expense, transfer }

enum ReportPeriod {
  thisMonth,
  last30Days,
  last3Months,
  last6Months,
  thisYear,
  allTime,
}

// A deliberately bounded amount avoids both accidental extra digits and
// imprecise conversions when amounts eventually cross an API boundary.
const int maxMoneyMinor = 999999999999;

class Account {
  const Account({
    required this.id,
    required this.name,
    required this.institution,
    required this.kind,
    this.currency = 'USD',
    required this.openingBalanceMinor,
    required this.balanceMinor,
    int? ledgerBalanceMinor,
    this.reportedBalanceMinor,
    this.availableBalanceMinor,
    this.reportedBalanceAt,
    this.lastSyncedAt,
    this.needsReview = false,
  }) : ledgerBalanceMinor = ledgerBalanceMinor ?? balanceMinor;

  final String id;
  final String name;
  final String institution;
  final String currency;
  final AccountKind kind;
  final int openingBalanceMinor;
  final int balanceMinor;
  final int ledgerBalanceMinor;
  final int? reportedBalanceMinor;
  final int? availableBalanceMinor;
  final DateTime? reportedBalanceAt;
  final DateTime? lastSyncedAt;
  final bool needsReview;
  bool get isLinked => reportedBalanceMinor != null;
}

/// Current balances across all accounts, independent of report date filters.
/// Balance signs determine assets/debt, including overdrafts and overpayments.
class NetWorthSummary {
  const NetWorthSummary({this.assetsMinor = 0, this.debtsMinor = 0});

  factory NetWorthSummary.fromAccounts(Iterable<Account> accounts) {
    var assets = 0;
    var debts = 0;
    for (final account in accounts) {
      if (account.currency != 'USD') {
        throw ArgumentError('Net worth cannot combine unsupported currencies.');
      }
      final balance = account.reportedBalanceMinor ?? account.balanceMinor;
      if (balance >= 0) {
        assets += balance;
      } else {
        debts -= balance;
      }
    }
    return NetWorthSummary(assetsMinor: assets, debtsMinor: debts);
  }

  final int assetsMinor;
  final int debtsMinor;
  int get netMinor => assetsMinor - debtsMinor;
}

class LedgerEntry {
  const LedgerEntry({
    required this.id,
    required this.accountId,
    required this.occurredOn,
    required this.payee,
    required this.category,
    required this.amountMinor,
    required this.kind,
    this.note = '',
    this.isPending = false,
    this.transferGroupId,
    this.isImported = false,
    this.isCsvImported = false,
    this.isOfxImported = false,
    this.categoryLocked = true,
    this.needsReview = false,
    this.splitCount = 0,
    this.isSplitCurrent = true,
    this.matchedTransferId,
    this.integrityWarning,
  });

  final String id;
  final String accountId;
  final DateTime occurredOn;
  final String payee;
  final String category;
  final String note;
  final int amountMinor;
  final FlowKind kind;
  final bool isPending;
  final String? transferGroupId;
  final bool isImported;
  final bool isCsvImported;
  final bool isOfxImported;
  final bool categoryLocked;
  final bool needsReview;
  final int splitCount;
  final bool isSplitCurrent;
  final String? matchedTransferId, integrityWarning;
}

DateTime calendarDate(DateTime date) =>
    DateTime(date.year, date.month, date.day);

class DateRange {
  DateRange({DateTime? start, DateTime? endExclusive})
    : start = start == null ? null : calendarDate(start),
      endExclusive = endExclusive == null ? null : calendarDate(endExclusive) {
    if (this.start != null &&
        this.endExclusive != null &&
        !this.start!.isBefore(this.endExclusive!)) {
      throw ArgumentError('The date range must end after it starts.');
    }
  }

  factory DateRange.forPeriod(ReportPeriod period, DateTime now) {
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    return DateRange(
      start: switch (period) {
        ReportPeriod.thisMonth => DateTime(now.year, now.month),
        // Calendar arithmetic also works across daylight-saving transitions.
        ReportPeriod.last30Days => DateTime(now.year, now.month, now.day - 29),
        ReportPeriod.last3Months => _calendarMonthsBefore(tomorrow, 3),
        ReportPeriod.last6Months => _calendarMonthsBefore(tomorrow, 6),
        ReportPeriod.thisYear => DateTime(now.year),
        ReportPeriod.allTime => null,
      },
      endExclusive: tomorrow,
    );
  }

  final DateTime? start;
  final DateTime? endExclusive;
}

// Anchor rolling calendar-month windows to the exclusive end, just as the
// 30-day view counts today plus the preceding 29 dates. Clamp the target day
// rather than allowing DateTime to overflow short months into the next month.
DateTime _calendarMonthsBefore(DateTime endExclusive, int months) {
  final target = DateTime(endExclusive.year, endExclusive.month - months);
  final lastDay = DateTime(target.year, target.month + 1, 0).day;
  return DateTime(
    target.year,
    target.month,
    endExclusive.day < lastDay ? endExclusive.day : lastDay,
  );
}

class DailyFlow {
  const DailyFlow({
    required this.date,
    required this.incomeMinor,
    required this.expenseMinor,
  });

  final DateTime date;
  final int incomeMinor;
  final int expenseMinor;
  int get netMinor => incomeMinor - expenseMinor;
}

class CategoryTotal {
  const CategoryTotal({required this.category, required this.amountMinor});

  final String category;
  final int amountMinor;
}

class CashflowReport {
  const CashflowReport({
    this.incomeMinor = 0,
    this.expenseMinor = 0,
    this.pendingCount = 0,
    this.transferCount = 0,
    this.reviewCount = 0,
    this.daily = const [],
    this.categories = const [],
  });

  final int incomeMinor;
  final int expenseMinor;
  final int pendingCount;
  final int transferCount;
  final int reviewCount;
  final List<DailyFlow> daily;
  final List<CategoryTotal> categories;
  int get netMinor => incomeMinor - expenseMinor;
}

class LedgerPage {
  const LedgerPage({required this.entries, required this.hasMore});

  final List<LedgerEntry> entries;
  final bool hasMore;
}

/// Parse decimal dollars without using binary floating-point arithmetic.
/// Commas, currency symbols and exponents are intentionally not accepted.
int parseMoneyMinor(String value) {
  final input = value.trim();
  final match = RegExp(r'^([+-]?)(\d+)(?:\.(\d{1,2}))?$').firstMatch(input);
  if (match == null) {
    throw const FormatException(
      'Enter an amount such as 125.50 (up to 2 decimals).',
    );
  }
  final dollars = int.tryParse(match.group(2)!);
  if (dollars == null || dollars > maxMoneyMinor ~/ 100) {
    throw const FormatException('That amount is too large.');
  }
  final cents = int.parse((match.group(3) ?? '').padRight(2, '0'));
  final minor = dollars * 100 + cents;
  if (minor > maxMoneyMinor) {
    throw const FormatException('That amount is too large.');
  }
  return match.group(1) == '-' ? -minor : minor;
}

String formatMoney(int minor) {
  final magnitude = minor.abs();
  final whole = (magnitude ~/ 100).toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  final cents = (magnitude % 100).toString().padLeft(2, '0');
  return '${minor < 0 ? '-' : ''}\$$whole.$cents';
}

String formatDate(DateTime date) =>
    '${date.month.toString().padLeft(2, '0')}/'
    '${date.day.toString().padLeft(2, '0')}/${date.year}';

String periodLabel(ReportPeriod period) => switch (period) {
  ReportPeriod.thisMonth => 'This month',
  ReportPeriod.last30Days => 'Last 30 days',
  ReportPeriod.last3Months => 'Last 3 months',
  ReportPeriod.last6Months => 'Last 6 months',
  ReportPeriod.thisYear => 'This year',
  ReportPeriod.allTime => 'All time',
};

String accountKindLabel(AccountKind kind) => switch (kind) {
  AccountKind.checking => 'Checking',
  AccountKind.savings => 'Savings',
  AccountKind.creditCard => 'Credit card',
  AccountKind.cash => 'Cash',
  AccountKind.asset => 'Asset',
  AccountKind.liability => 'Loan or debt',
};
