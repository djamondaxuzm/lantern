import 'models.dart';

/// Familiar categories are available before the first transaction is imported.
const defaultSpendingGoalCategories = <String>[
  'Housing',
  'Groceries',
  'Dining',
  'Transportation',
  'Shopping',
  'Utilities',
  'Health',
  'Other',
];

class SpendingGoalProgress {
  const SpendingGoalProgress({
    required this.category,
    required this.limitMinor,
    required this.spentMinor,
  }) : assert(limitMinor > 0 && limitMinor <= maxMoneyMinor);

  final String category;
  final int limitMinor;

  /// Posted, reviewed expenses less refunds. A net refund remains negative.
  final int spentMinor;
  int get remainingMinor => limitMinor - spentMinor;
  int get overMinor => remainingMinor < 0 ? -remainingMinor : 0;
  double get progress => (spentMinor / limitMinor).clamp(0.0, 1.0);
}

class SpendingGoalsSummary {
  const SpendingGoalsSummary({
    required this.monthStart,
    required this.monthEndExclusive,
    required this.throughDate,
    required this.goals,
    required this.availableCategories,
    this.pendingCount = 0,
    this.reviewCount = 0,
  });

  final DateTime monthStart, monthEndExclusive, throughDate;
  final List<SpendingGoalProgress> goals;
  final List<String> availableCategories;

  /// Counts are distinct expense transactions, not split allocations.
  final int pendingCount, reviewCount;
}
