import 'models.dart';

class CategorySpendingSlice {
  const CategorySpendingSlice({
    required this.label,
    required this.amountMinor,
    required this.percentTenths,
    required this.categories,
  });
  final String label;
  final int amountMinor;
  final int percentTenths;
  final List<CategoryTotal> categories;
  bool get grouped => categories.length > 1;
  String get percentageLabel => percentTenths == 0
      ? '<0.1%'
      : '${percentTenths ~/ 10}.${percentTenths % 10}%';
}

/// A donut can represent positive values only. Refund-dominant categories are
/// retained separately; their signed amounts still reconcile to net spending.
class CategorySpendingBreakdown {
  CategorySpendingBreakdown._({
    required this.positive,
    required this.refunds,
    required this.positiveTotalMinor,
    required this.refundCreditMinor,
    required this.expectedNetMinor,
  });

  factory CategorySpendingBreakdown.fromCategories(
    Iterable<CategoryTotal> categories, {
    required int netExpenseMinor,
  }) {
    final combined = <String, int>{};
    for (final category in categories) {
      combined.update(
        category.category,
        (value) => value + category.amountMinor,
        ifAbsent: () => category.amountMinor,
      );
    }
    final positive = <CategoryTotal>[], refunds = <CategoryTotal>[];
    var positiveTotal = 0, credit = 0;
    for (final category in combined.entries) {
      final value = CategoryTotal(
        category: category.key,
        amountMinor: category.value,
      );
      if (value.amountMinor > 0) {
        positive.add(value);
        positiveTotal += value.amountMinor;
      } else if (value.amountMinor < 0) {
        refunds.add(value);
        credit -= value.amountMinor;
      }
    }
    positive.sort((a, b) {
      final amount = b.amountMinor.compareTo(a.amountMinor);
      return amount == 0 ? a.category.compareTo(b.category) : amount;
    });
    refunds.sort((a, b) {
      final amount = a.amountMinor.compareTo(b.amountMinor);
      return amount == 0 ? a.category.compareTo(b.category) : amount;
    });
    return CategorySpendingBreakdown._(
      positive: List.unmodifiable(positive),
      refunds: List.unmodifiable(refunds),
      positiveTotalMinor: positiveTotal,
      refundCreditMinor: credit,
      expectedNetMinor: netExpenseMinor,
    );
  }

  final List<CategoryTotal> positive, refunds;
  final int positiveTotalMinor, refundCreditMinor, expectedNetMinor;
  int get netMinor => positiveTotalMinor - refundCreditMinor;
  bool get reconciles => netMinor == expectedNetMinor;

  List<CategorySpendingSlice> slices({int maxSlices = 6}) {
    if (maxSlices < 2 || maxSlices > 12) {
      throw ArgumentError('Choose between 2 and 12 chart slices.');
    }
    if (positive.length <= maxSlices) return allPositiveSlices;
    final first = positive.take(maxSlices - 1).toList();
    final remaining = positive.skip(maxSlices - 1).toList();
    return _withPercentages([
      for (final category in first) (category.category, [category]),
      ('Remaining ${remaining.length} categories', remaining),
    ]);
  }

  List<CategorySpendingSlice> get allPositiveSlices => _withPercentages([
    for (final category in positive) (category.category, [category]),
  ]);

  List<CategorySpendingSlice> _withPercentages(
    List<(String, List<CategoryTotal>)> groups,
  ) {
    if (groups.isEmpty) return const [];
    final denominator = BigInt.from(positiveTotalMinor);
    final amounts = groups
        .map(
          (group) => group.$2.fold<int>(
            0,
            (sum, category) => sum + category.amountMinor,
          ),
        )
        .toList();
    // Largest-remainder allocation keeps displayed tenths at 100.0% without
    // multiplying potentially large cent totals in fixed-width arithmetic.
    final scaled = amounts
        .map((amount) => BigInt.from(amount) * BigInt.from(1000))
        .toList();
    final tenths = scaled
        .map((amount) => (amount ~/ denominator).toInt())
        .toList();
    final order = List.generate(groups.length, (i) => i)
      ..sort((a, b) {
        final remainder = (scaled[b] % denominator).compareTo(
          scaled[a] % denominator,
        );
        return remainder == 0 ? a.compareTo(b) : remainder;
      });
    final extra = 1000 - tenths.fold<int>(0, (sum, value) => sum + value);
    for (var i = 0; i < extra; i++) {
      tenths[order[i]]++;
    }
    return List.unmodifiable([
      for (var i = 0; i < groups.length; i++)
        CategorySpendingSlice(
          label: groups[i].$1,
          amountMinor: amounts[i],
          percentTenths: tenths[i],
          categories: List.unmodifiable(groups[i].$2),
        ),
    ]);
  }
}
