import 'package:cashflow/domain/category_spending.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

CategoryTotal category(String name, int amount) =>
    CategoryTotal(category: name, amountMinor: amount);

void main() {
  test('refund categories reconcile separately and never create negative pie slices', () {
    final breakdown = CategorySpendingBreakdown.fromCategories([
      category('Groceries', 10000),
      category('Rent', 50000),
      category('Returned purchase', -12000),
    ], netExpenseMinor: 48000);
    expect(breakdown.reconciles, true);
    expect(breakdown.positiveTotalMinor, 60000);
    expect(breakdown.refundCreditMinor, 12000);
    expect(breakdown.netMinor, 48000);
    expect(breakdown.slices().every((s) => s.amountMinor > 0), true);
    expect(breakdown.slices().map((s) => s.percentTenths), [833, 167]);
    expect(breakdown.refunds.single.category, 'Returned purchase');
  });

  test('top categories plus remaining reconcile every cent and percentage', () {
    final original = [
      for (var i = 1; i <= 12; i++) category('Category $i', i * 123),
    ];
    final total = original.fold<int>(0, (sum, c) => sum + c.amountMinor);
    final breakdown = CategorySpendingBreakdown.fromCategories(
      original,
      netExpenseMinor: total,
    );
    final slices = breakdown.slices();
    expect(slices.length, 6);
    expect(slices.last.label, 'Remaining 7 categories');
    expect(slices.last.categories.length, 7);
    expect(slices.fold<int>(0, (sum, s) => sum + s.amountMinor), total);
    expect(slices.fold<int>(0, (sum, s) => sum + s.percentTenths), 1000);
    expect(
      slices.expand((s) => s.categories).map((c) => c.category).toSet().length,
      12,
    );
    expect(
      breakdown.allPositiveSlices.fold<int>(
        0,
        (sum, s) => sum + s.percentTenths,
      ),
      1000,
    );
  });

  test('percentage rounding is deterministic and safe for large aggregate cent totals', () {
    final breakdown = CategorySpendingBreakdown.fromCategories([
      category('C', 900000000000000000),
      category('B', 900000000000000000),
      category('A', 900000000000000000),
    ], netExpenseMinor: 2700000000000000000);
    expect(breakdown.slices().map((s) => s.label), ['A', 'B', 'C']);
    expect(breakdown.slices().map((s) => s.percentTenths), [334, 333, 333]);
    final tiny = CategorySpendingBreakdown.fromCategories([
      category('Major', 999999),
      category('Tiny', 1),
    ], netExpenseMinor: 1000000);
    expect(tiny.slices().last.percentageLabel, '<0.1%');
  });

  test('duplicates offset within their category before totals or slices are computed', () {
    final breakdown = CategorySpendingBreakdown.fromCategories([
      category('Same', 10000),
      category('Same', -2000),
      category('Cancelled', 3000),
      category('Cancelled', -3000),
    ], netExpenseMinor: 8000);
    expect(breakdown.slices().single.amountMinor, 8000);
    expect(breakdown.slices().single.percentTenths, 1000);
    expect(breakdown.refunds, isEmpty);
  });

  test(
    'empty, refund-only, and inconsistent reports are deliberate states',
    () {
      final empty = CategorySpendingBreakdown.fromCategories(
        [],
        netExpenseMinor: 0,
      );
      expect(empty.reconciles, true);
      expect(empty.slices(), isEmpty);
      final refunds = CategorySpendingBreakdown.fromCategories([
        category('Refund A', -10000),
        category('Refund B', -3000),
      ], netExpenseMinor: -13000);
      expect(refunds.slices(), isEmpty);
      expect(refunds.netMinor, -13000);
      expect(refunds.refundCreditMinor, 13000);
      expect(refunds.reconciles, true);
      final inconsistent = CategorySpendingBreakdown.fromCategories([
        category('Wrong snapshot', 100),
      ], netExpenseMinor: 101);
      expect(inconsistent.reconciles, false);
    },
  );
}
