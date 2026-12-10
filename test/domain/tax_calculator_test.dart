import 'package:cashflow/domain/tax_calculator.dart';
import 'package:cashflow/domain/tax_models.dart';
import 'package:flutter_test/flutter_test.dart';

TaxProfile taxable(
  int dollars, {
  int year = 2026,
  TaxFilingStatus status = TaxFilingStatus.single,
}) => TaxProfile(
  year: year,
  filingStatus: status,
  useRecordedIncome: false,
  annualIncomeMinor: dollars * 100,
  useFederalStandardDeduction: false,
  useStateStandardDeduction: false,
);

TaxEstimate calculate(TaxProfile profile, {int recorded = 0}) =>
    calculateTaxEstimate(profile, recordedIncomeMinor: recorded);

void main() {
  test(
    '2026 standard deduction examples use separate federal and CA totals',
    () {
      final single = calculate(
        const TaxProfile(
          year: 2026,
          useRecordedIncome: false,
          annualIncomeMinor: 10000000,
        ),
      );
      expect(single.federalTaxableMinor, 8390000);
      expect(single.federalIncomeTaxMinor, 1317000);
      expect(single.stateTaxableMinor, 9410000);
      expect(single.stateIncomeTaxMinor, 506886);
      expect(single.totalTaxMinor, 1823886);
      final joint = calculate(
        const TaxProfile(
          year: 2026,
          filingStatus: TaxFilingStatus.marriedJoint,
          useRecordedIncome: false,
          annualIncomeMinor: 20000000,
        ),
      );
      expect(joint.federalTaxableMinor, 16780000);
      expect(joint.federalIncomeTaxMinor, 2634000);
      expect(joint.stateTaxableMinor, 18820000);
      expect(joint.stateIncomeTaxMinor, 1013772);
    },
  );

  test('2025 uses revised deductions and its own tax schedules', () {
    final result = calculate(
      const TaxProfile(
        year: 2025,
        useRecordedIncome: false,
        annualIncomeMinor: 10000000,
      ),
    );
    expect(result.federalDeductionMinor, 1575000);
    expect(result.stateDeductionMinor, 570600);
    expect(result.federalIncomeTaxMinor, 1344900);
    expect(result.stateIncomeTaxMinor, 520798);
    expect(
      federalStandardDeductionMinor(2025, TaxFilingStatus.marriedJoint),
      3150000,
    );
    expect(
      federalStandardDeductionMinor(2025, TaxFilingStatus.headOfHousehold),
      2362500,
    );
    expect(
      federalStandardDeductionMinor(2026, TaxFilingStatus.headOfHousehold),
      2415000,
    );
    expect(
      californiaStandardDeductionMinor(2026, TaxFilingStatus.headOfHousehold),
      1180000,
    );
  });

  // Published IRS base taxes at every marginal boundary, in cents. These are
  // independent expected values rather than a second copy of the algorithm.
  const federalBases = <(int, TaxFilingStatus), List<(int, int)>>{
    (2026, TaxFilingStatus.single): [
      (12400, 124000),
      (50400, 580000),
      (105700, 1796600),
      (201775, 4102400),
      (256225, 5844800),
      (640600, 19297925),
    ],
    (2026, TaxFilingStatus.marriedJoint): [
      (24800, 248000),
      (100800, 1160000),
      (211400, 3593200),
      (403550, 8204800),
      (512450, 11689600),
      (768700, 20658350),
    ],
    (2026, TaxFilingStatus.headOfHousehold): [
      (17700, 177000),
      (67450, 774000),
      (105700, 1615500),
      (201750, 3920700),
      (256200, 5663100),
      (640600, 19117100),
    ],
    (2026, TaxFilingStatus.marriedSeparate): [
      (12400, 124000),
      (50400, 580000),
      (105700, 1796600),
      (201775, 4102400),
      (256225, 5844800),
      (384350, 10329175),
    ],
    (2025, TaxFilingStatus.single): [
      (11925, 119250),
      (48475, 557850),
      (103350, 1765100),
      (197300, 4019900),
      (250525, 5723100),
      (626350, 18876975),
    ],
    (2025, TaxFilingStatus.marriedJoint): [
      (23850, 238500),
      (96950, 1115700),
      (206700, 3530200),
      (394600, 8039800),
      (501050, 11446200),
      (751600, 20215450),
    ],
    (2025, TaxFilingStatus.headOfHousehold): [
      (17000, 170000),
      (64850, 744200),
      (103350, 1591200),
      (197300, 3846000),
      (250500, 5548400),
      (626350, 18703150),
    ],
    (2025, TaxFilingStatus.marriedSeparate): [
      (11925, 119250),
      (48475, 557850),
      (103350, 1765100),
      (197300, 4019900),
      (250525, 5723100),
      (375800, 10107725),
    ],
  };
  for (final entry in federalBases.entries) {
    test('IRS bases and cent-adjacent boundaries ${entry.key}', () {
      for (final (dollars, expected) in entry.value) {
        final profile = taxable(
          dollars,
          year: entry.key.$1,
          status: entry.key.$2,
        );
        expect(
          calculate(profile).federalIncomeTaxMinor,
          expected,
          reason: 'Taxable USD ${dollars}',
        );
        expect(
          calculate(profile.copyWith(annualIncomeMinor: dollars * 100 - 1))
              .federalIncomeTaxMinor,
          inInclusiveRange(expected - 1, expected),
        );
        expect(
          calculate(profile.copyWith(annualIncomeMinor: dollars * 100 + 1))
              .federalIncomeTaxMinor,
          inInclusiveRange(expected, expected + 1),
        );
      }
    });
  }

  test('official California joint-return examples for both years', () {
    expect(
      calculate(taxable(125000, status: TaxFilingStatus.marriedJoint))
          .stateIncomeTaxMinor,
      459024,
    );
    expect(
      calculate(
        taxable(125000, year: 2025, status: TaxFilingStatus.marriedJoint),
      ).stateIncomeTaxMinor,
      476810,
    );
  });

  // Published California base taxes are checked just inside each band.
  // A one-cent increase cannot round to even one cent at these rates.
  const californiaBases = <(int, TaxFilingStatus), List<(int, int)>>{
    (2026, TaxFilingStatus.single): [
      (11456, 11456),
      (27157, 42858),
      (42861, 105674),
      (59498, 205496),
      (75197, 331088),
      (384109, 3203970),
      (460927, 3995195),
      (768213, 7467527),
    ],
    (2026, TaxFilingStatus.marriedJoint): [
      (22912, 22912),
      (54314, 85716),
      (85722, 211348),
      (118996, 410992),
      (150394, 662176),
      (768218, 6407939),
      (921854, 7990390),
      (1536426, 14935054),
    ],
    (2026, TaxFilingStatus.headOfHousehold): [
      (22927, 22927),
      (54316, 85705),
      (70018, 148513),
      (86654, 248329),
      (102356, 373945),
      (522385, 4280215),
      (626864, 5356349),
      (1044771, 10078698),
    ],
    (2025, TaxFilingStatus.single): [
      (11079, 11079),
      (26264, 41449),
      (41452, 102201),
      (57542, 198741),
      (72724, 320197),
      (371479, 3098619),
      (445771, 3863827),
      (742953, 7221984),
    ],
    (2025, TaxFilingStatus.marriedJoint): [
      (22158, 22158),
      (52528, 82898),
      (82904, 204402),
      (115084, 397482),
      (145448, 640394),
      (742958, 6197237),
      (891542, 7727652),
      (1485906, 14443965),
    ],
    (2025, TaxFilingStatus.headOfHousehold): [
      (22173, 22173),
      (52530, 82887),
      (67716, 143631),
      (83805, 240165),
      (98990, 361645),
      (505208, 4139472),
      (606251, 5180215),
      (1010417, 9747291),
    ],
  };
  for (final entry in californiaBases.entries) {
    test('FTB published bases ${entry.key}', () {
      for (final (dollars, expected) in entry.value) {
        final profile = taxable(
          dollars,
          year: entry.key.$1,
          status: entry.key.$2,
        );
        expect(
          calculate(profile.copyWith(annualIncomeMinor: dollars * 100 + 1))
              .stateIncomeTaxMinor,
          expected,
          reason: 'Taxable USD ${dollars} plus one cent',
        );
        expect(
          calculate(profile).stateIncomeTaxMinor,
          inInclusiveRange(expected - 1, expected + 1),
        );
      }
    });
  }

  test('surviving spouse uses joint ordinary brackets, separately uses single CA brackets', () {
    for (final year in [2025, 2026]) {
      final joint = calculate(
        taxable(900000, year: year, status: TaxFilingStatus.marriedJoint),
      );
      final survivor = calculate(
        taxable(
          900000,
          year: year,
          status: TaxFilingStatus.qualifyingSurvivingSpouse,
        ),
      );
      expect(survivor.federalIncomeTaxMinor, joint.federalIncomeTaxMinor);
      expect(survivor.stateIncomeTaxMinor, joint.stateIncomeTaxMinor);
      final single = calculate(taxable(900000, year: year));
      final separate = calculate(
        taxable(900000, year: year, status: TaxFilingStatus.marriedSeparate),
      );
      expect(separate.stateIncomeTaxMinor, single.stateIncomeTaxMinor);
      expect(
        separate.federalIncomeTaxMinor,
        greaterThan(single.federalIncomeTaxMinor),
      );
    }
  });

  test(
    'custom total deductions replace rather than stack standard deductions',
    () {
      final profile = taxable(50000).copyWith(
        federalDeductionsMinor: 1000000,
        stateDeductionsMinor: 2000000,
      );
      final result = calculate(profile);
      expect(result.federalTaxableMinor, 4000000);
      expect(result.stateTaxableMinor, 3000000);
      expect(result.federalIncomeTaxMinor, 455200);
      final standard = calculate(
        profile.copyWith(
          useFederalStandardDeduction: true,
          useStateStandardDeduction: true,
        ),
      );
      expect(standard.federalTaxableMinor, 3390000);
      expect(standard.stateTaxableMinor, 4410000);
    },
  );

  test('zero and excessive deductions do not create negative tax or refundable credits', () {
    final result = calculate(
      taxable(100).copyWith(
        federalDeductionsMinor: 20000,
        stateDeductionsMinor: 20000,
        federalCreditsMinor: 10000,
        stateCreditsMinor: 10000,
      ),
    );
    expect(result.federalTaxMinor, 0);
    expect(result.stateTaxMinor, 0);
    expect(result.federalBalanceMinor, 0);
    expect(calculate(taxable(0)).totalTaxMinor, 0);
  });

  test('recorded reversals reduce income without silently annualizing or double counting manual income', () {
    final profile = taxable(999999)
        .copyWith(useRecordedIncome: true, additionalIncomeMinor: 20000);
    final result = calculate(profile, recorded: -10000);
    expect(result.incomeMinor, 10000);
    expect(result.federalIncomeTaxMinor, 1000);
    expect(result.notes.any((n) => n.contains('reversals')), isTrue);
    expect(calculate(profile, recorded: -30000).incomeMinor, 0);
    final manual = calculate(
      profile.copyWith(useRecordedIncome: false, annualIncomeMinor: 50000),
      recorded: maxTaxInputMinor + 1,
    );
    expect(manual.incomeMinor, 50000);
  });

  test('withholding and payments reconcile separately for each authority', () {
    final result = calculate(
      const TaxProfile(
        year: 2026,
        useRecordedIncome: false,
        annualIncomeMinor: 10000000,
        federalPaidMinor: 2000000,
      ),
    );
    expect(result.federalBalanceMinor, -683000);
    expect(result.stateBalanceMinor, 506886);
    expect(result.totalTaxMinor, 1823886);
    final refunded = calculate(
      taxable(0).copyWith(federalPaidMinor: 12345, statePaidMinor: 6789),
    );
    expect(refunded.federalBalanceMinor, -12345);
    expect(refunded.stateBalanceMinor, -6789);
  });

  test('unsupported state remains unknown until a manual annual estimate is entered', () {
    final profile = taxable(50000).copyWith(
      stateCode: 'NY',
      stateCreditsMinor: 99999,
      statePaidMinor: 40000,
    );
    final unknown = calculate(profile);
    expect(unknown.stateAutomatic, isFalse);
    expect(unknown.stateTaxMinor, isNull);
    expect(unknown.stateIncomeTaxMinor, isNull);
    expect(unknown.stateBalanceMinor, isNull);
    expect(unknown.totalTaxMinor, isNull);
    final manual = calculate(profile.copyWith(manualStateTaxMinor: 30000));
    expect(manual.stateTaxMinor, 30000);
    expect(manual.stateBalanceMinor, -10000);
    expect(manual.totalTaxMinor, manual.federalTaxMinor + 30000);
    expect(
      calculate(profile.copyWith(manualStateTaxMinor: 0)).stateTaxMinor,
      0,
    );
  });

  test(
    'verified zero ordinary income-tax states are bounded to supported years',
    () {
      for (final state in [
        'AK',
        'FL',
        'NV',
        'NH',
        'SD',
        'TN',
        'TX',
        'WA',
        'WY',
      ]) {
        for (final year in [2025, 2026]) {
          final result = calculate(
            taxable(100000, year: year).copyWith(stateCode: state),
          );
          expect(result.stateAutomatic, isTrue);
          expect(result.stateTaxMinor, 0);
          expect(result.totalTaxMinor, result.federalTaxMinor);
        }
      }
      expect(
        calculate(taxable(100000).copyWith(stateCode: 'WA')).notes
            .any((n) => n.contains('capital gains')),
        isTrue,
      );
      expect(
        () => calculate(taxable(100000, year: 2028).copyWith(stateCode: 'WA')),
        throwsFormatException,
      );
    },
  );

  test(
    'California surcharge begins above one million for every filing status',
    () {
      for (final status in TaxFilingStatus.values) {
        final exact = calculate(taxable(1000000, status: status));
        final over = calculate(taxable(1000100, status: status));
        expect(exact.stateTaxMinor, exact.stateIncomeTaxMinor);
        expect(over.stateTaxMinor! - over.stateIncomeTaxMinor!, 100);
        final credits = calculate(
          taxable(
            2000000,
            status: status,
          ).copyWith(stateCreditsMinor: 10000000000),
        );
        expect(credits.stateIncomeTaxMinor, 0);
        expect(credits.stateTaxMinor, 1000000);
      }
    },
  );

  test('SE profit is included once, with exact net earnings, taxes and half deduction', () {
    final result = calculate(
      const TaxProfile(
        year: 2026,
        useRecordedIncome: false,
        annualIncomeMinor: 10000000,
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: false,
        selfEmploymentProfitMinor: 10000000,
      ),
    );
    expect(result.incomeMinor, 10000000);
    expect(result.selfEmploymentTaxMinor, 1412955);
    expect(result.selfEmploymentDeductionMinor, 706478);
    expect(result.federalTaxableMinor, 7683522);
    expect(result.stateTaxableMinor, 8703522);
    expect(result.federalIncomeTaxMinor, 1161575);
    expect(result.federalTaxMinor, 2574530);
    expect(result.stateIncomeTaxMinor, 441183);
  });

  test(
    'SE 400-dollar threshold applies after the 92.35-percent adjustment',
    () {
      final profile = taxable(1000).copyWith(
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: false,
      );
      expect(
        calculate(profile.copyWith(selfEmploymentProfitMinor: 40000))
            .selfEmploymentTaxMinor,
        0,
      );
      expect(
        calculate(profile.copyWith(selfEmploymentProfitMinor: 43312))
            .selfEmploymentTaxMinor,
        0,
      );
      final above = calculate(
        profile.copyWith(selfEmploymentProfitMinor: 43314),
      );
      expect(above.selfEmploymentTaxMinor, 6120);
      expect(above.selfEmploymentDeductionMinor, 3060);
    },
  );

  test('SE Social Security capacity is reduced by that worker wages', () {
    final profile = taxable(284500).copyWith(
      includeSelfEmployment: true,
      useIncomeForSelfEmployment: false,
      selfEmploymentProfitMinor: 10000000,
      socialSecurityWagesMinor: 18450000,
      medicareWagesMinor: 18450000,
    );
    final result = calculate(profile);
    expect(result.selfEmploymentTaxMinor, 267815);
    expect(result.selfEmploymentDeductionMinor, 133908);
    expect(result.additionalMedicareTaxMinor, 69165);
    final pastCap = calculate(
      profile.copyWith(socialSecurityWagesMinor: 20000000),
    );
    expect(pastCap.selfEmploymentTaxMinor, 267815);
    expect(
      calculate(
        taxable(200000, year: 2025).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          selfEmploymentProfitMinor: 20000000,
        ),
      ).selfEmploymentTaxMinor,
      2719270,
    );
    expect(
      calculate(
        taxable(200000).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          selfEmploymentProfitMinor: 20000000,
        ),
      ).selfEmploymentTaxMinor,
      2823430,
    );
  });

  test('joint spouse caps and half deductions are calculated separately', () {
    final both = calculate(
      taxable(400000, status: TaxFilingStatus.marriedJoint).copyWith(
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: false,
        selfEmploymentProfitMinor: 20000000,
        spouseSelfEmploymentProfitMinor: 20000000,
      ),
    );
    expect(both.selfEmploymentTaxMinor, 5646860);
    expect(both.selfEmploymentDeductionMinor, 2823430);
    expect(both.additionalMedicareTaxMinor, 107460);
    final mixed = calculate(
      taxable(384500, status: TaxFilingStatus.marriedJoint).copyWith(
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: false,
        selfEmploymentProfitMinor: 10000000,
        spouseSelfEmploymentProfitMinor: 10000000,
        socialSecurityWagesMinor: 18450000,
        medicareWagesMinor: 18450000,
      ),
    );
    expect(mixed.selfEmploymentTaxMinor, 1680770);
    expect(mixed.selfEmploymentDeductionMinor, 840386);
    expect(mixed.additionalMedicareTaxMinor, 107280);
  });

  test('Additional Medicare status thresholds include wages even without SE profit', () {
    const thresholds = {
      TaxFilingStatus.single: 20000000,
      TaxFilingStatus.headOfHousehold: 20000000,
      TaxFilingStatus.marriedJoint: 25000000,
      TaxFilingStatus.marriedSeparate: 12500000,
      TaxFilingStatus.qualifyingSurvivingSpouse: 20000000,
    };
    for (final entry in thresholds.entries) {
      final profile = taxable(500000, status: entry.key).copyWith(
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: false,
        medicareWagesMinor: entry.value,
      );
      expect(calculate(profile).additionalMedicareTaxMinor, 0);
      expect(
        calculate(profile.copyWith(medicareWagesMinor: entry.value + 10000))
            .additionalMedicareTaxMinor,
        90,
      );
    }
  });

  test(
    'nonrefundable federal credits cannot erase SE or Additional Medicare',
    () {
      final result = calculate(
        taxable(500000).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          selfEmploymentProfitMinor: 10000000,
          medicareWagesMinor: 20000000,
          federalCreditsMinor: 10000000000,
        ),
      );
      expect(result.federalIncomeTaxMinor, 0);
      expect(result.selfEmploymentTaxMinor, 1412955);
      expect(result.additionalMedicareTaxMinor, 83115);
      expect(result.federalTaxMinor, 1496070);
    },
  );

  test('contradictory SE assumptions and unsupported years fail explicitly', () {
    expect(
      () => calculate(
        taxable(100).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          selfEmploymentProfitMinor: 10001,
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => calculate(
        taxable(1000).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          spouseSelfEmploymentProfitMinor: 10000,
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => calculate(
        taxable(1000).copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
          spouseSocialSecurityWagesMinor: 1,
        ),
      ),
      throwsFormatException,
    );
    expect(() => calculate(taxable(1000, year: 2027)), throwsFormatException);
    expect(() => calculate(taxable(1000, year: 2024)), throwsFormatException);
    expect(
      () => calculate(taxable(1000).copyWith(federalPaidMinor: -1)),
      throwsFormatException,
    );
    expect(
      () => calculate(
        const TaxProfile(year: 2026),
        recorded: maxTaxInputMinor + 1,
      ),
      throwsFormatException,
    );
    // Disabled inputs can remain saved without changing the ordinary estimate.
    expect(
      calculate(
        taxable(100).copyWith(
          selfEmploymentProfitMinor: 999999,
          spouseSelfEmploymentProfitMinor: 999999,
        ),
      ).selfEmploymentTaxMinor,
      0,
    );
  });

  test('automatic SE uses recorded income and refreshes without reentry', () {
    const profile = TaxProfile(year: 2026, includeSelfEmployment: true);
    final first = calculate(profile, recorded: 10000000);
    expect(first.incomeMinor, 10000000);
    expect(first.selfEmploymentProfitMinor, 10000000);
    expect(first.selfEmploymentExpensesMinor, 0);
    expect(first.selfEmploymentTaxMinor, 1412955);
    expect(first.selfEmploymentDeductionMinor, 706478);
    expect(first.federalTaxableMinor, 7683522);
    expect(first.stateTaxableMinor, 8703522);
    final refreshed = calculate(profile, recorded: 12000000);
    expect(refreshed.incomeMinor, 12000000);
    expect(refreshed.selfEmploymentProfitMinor, 12000000);
    expect(refreshed.selfEmploymentTaxMinor, 1695546);
    expect(refreshed.selfEmploymentDeductionMinor, 847773);
    expect(profile.selfEmploymentProfitMinor, 0);
  });

  test('automatic business expenses reduce both tax bases exactly once', () {
    const profile = TaxProfile(
      year: 2026,
      includeSelfEmployment: true,
      additionalIncomeMinor: 1000000,
      selfEmploymentExpensesMinor: 2000000,
    );
    final result = calculate(profile, recorded: 11000000);
    expect(result.incomeMinor, 10000000);
    expect(result.selfEmploymentProfitMinor, 10000000);
    expect(result.selfEmploymentExpensesMinor, 2000000);
    expect(result.selfEmploymentTaxMinor, 1412955);
    expect(result.federalTaxableMinor, 7683522);
    expect(result.stateTaxableMinor, 8703522);
    expect(result.federalIncomeTaxMinor, 1161575);
    expect(result.stateIncomeTaxMinor, 441183);
    final personal = calculate(
      profile.copyWith(
        useFederalStandardDeduction: false,
        useStateStandardDeduction: false,
        federalDeductionsMinor: 200000,
        stateDeductionsMinor: 300000,
      ),
      recorded: 11000000,
    );
    expect(personal.federalTaxableMinor, 9093522);
    expect(personal.stateTaxableMinor, 8993522);
    expect(personal.selfEmploymentTaxMinor, 1412955);
  });

  test(
    'automatic mode manual income replaces recorded and additional income',
    () {
      final result = calculate(
        const TaxProfile(
          year: 2026,
          includeSelfEmployment: true,
          useRecordedIncome: false,
          annualIncomeMinor: 12000000,
          additionalIncomeMinor: 9999999,
          selfEmploymentExpensesMinor: 2000000,
        ),
        recorded: maxTaxInputMinor + 1,
      );
      expect(result.incomeMinor, 10000000);
      expect(result.selfEmploymentProfitMinor, 10000000);
      expect(result.selfEmploymentTaxMinor, 1412955);
    },
  );

  test('automatic mode ignores saved manual profit spouse and wage inputs', () {
    for (final status in [
      TaxFilingStatus.single,
      TaxFilingStatus.marriedJoint,
    ]) {
      final result = calculate(
        TaxProfile(
          year: 2026,
          filingStatus: status,
          includeSelfEmployment: true,
          selfEmploymentProfitMinor: 99999999,
          spouseSelfEmploymentProfitMinor: 99999999,
          socialSecurityWagesMinor: 18450000,
          spouseSocialSecurityWagesMinor: 18450000,
          medicareWagesMinor: 99999999,
        ),
        recorded: 10000000,
      );
      expect(result.selfEmploymentProfitMinor, 10000000);
      expect(result.selfEmploymentTaxMinor, 1412955);
      expect(result.additionalMedicareTaxMinor, 0);
    }
  });

  test('automatic SE honors reversals threshold and excess expense limits', () {
    const profile = TaxProfile(year: 2026, includeSelfEmployment: true);
    final reversed = calculate(profile, recorded: -10000);
    expect(reversed.incomeMinor, 0);
    expect(reversed.selfEmploymentProfitMinor, 0);
    expect(reversed.totalTaxMinor, 0);
    final threshold = profile.copyWith(selfEmploymentExpensesMinor: 10000);
    expect(calculate(threshold, recorded: 53312).selfEmploymentTaxMinor, 0);
    expect(calculate(threshold, recorded: 53313).selfEmploymentTaxMinor, 6120);
    final loss = calculate(
      profile.copyWith(selfEmploymentExpensesMinor: 20000),
      recorded: 10000,
    );
    expect(loss.selfEmploymentExpensesMinor, 20000);
    expect(loss.incomeMinor, 0);
    expect(loss.selfEmploymentTaxMinor, 0);
    expect(loss.totalTaxMinor, 0);
    expect(loss.notes.any((n) => n.contains('business-loss')), isTrue);
  });

  test('automatic SE applies wage cap and Additional Medicare itself', () {
    final result = calculate(
      const TaxProfile(year: 2026, includeSelfEmployment: true),
      recorded: 30000000,
    );
    // 277,050 net earnings: 184,500 * 12.4% + 277,050 * 2.9%.
    expect(result.selfEmploymentTaxMinor, 3091245);
    expect(result.selfEmploymentDeductionMinor, 1545623);
    // (277,050 - 200,000) * 0.9%.
    expect(result.additionalMedicareTaxMinor, 69345);
  });

  test(
    'disabled and manual modes ignore saved automatic business expenses',
    () {
      const profile = TaxProfile(
        year: 2026,
        selfEmploymentExpensesMinor: 2000000,
        selfEmploymentProfitMinor: 10000000,
      );
      final disabled = calculate(profile, recorded: 10000000);
      expect(disabled.incomeMinor, 10000000);
      expect(disabled.selfEmploymentExpensesMinor, 0);
      expect(disabled.selfEmploymentProfitMinor, 0);
      final manual = calculate(
        profile.copyWith(
          includeSelfEmployment: true,
          useIncomeForSelfEmployment: false,
        ),
        recorded: 10000000,
      );
      expect(manual.incomeMinor, 10000000);
      expect(manual.selfEmploymentExpensesMinor, 0);
      expect(manual.selfEmploymentProfitMinor, 10000000);
      expect(manual.selfEmploymentTaxMinor, 1412955);
    },
  );

  test('large supported inputs retain exact integer cents', () {
    final result = calculate(
      const TaxProfile(
        year: 2026,
        useRecordedIncome: true,
        additionalIncomeMinor: maxTaxInputMinor,
      ),
      recorded: maxTaxInputMinor,
    );
    expect(result.incomeMinor, 200000000000);
    expect(result.federalIncomeTaxMinor, 73995000025);
    expect(result.totalTaxMinor, isA<int>());
    expect(() => result.notes.add('mutation'), throwsUnsupportedError);
  });
}
