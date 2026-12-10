import 'package:cashflow/domain/tax_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tax profile rejects incompatible and malformed saved values', () {
    final original = const TaxProfile(year: 2026).toJson();
    for (final changed in [
      {...original, 'version': 2},
      {...original, 'extra': 'unknown'},
      {...original}..remove('stateCode'),
      {...original, 'stateCode': 'ZZ'},
      {...original, 'filingStatus': 'unknown'},
      {...original, 'useRecordedIncome': 1},
      {...original, 'annualIncomeMinor': 1.5},
      {...original, 'federalPaidMinor': -1},
      {...original, 'federalDeductionsMinor': maxTaxInputMinor + 1},
      {...original, 'manualStateTaxMinor': '0'},
    ]) {
      expect(() => TaxProfile.fromJson(changed), throwsFormatException);
    }
    expect(original, const TaxProfile(year: 2026).toJson());
  });

  test(
    'unknown future tax year survives storage without rule substitution',
    () {
      final value = TaxProfile.fromJson(const TaxProfile(year: 2027).toJson());
      expect(value.year, 2027);
      expect(supportedTaxYears, isNot(contains(2027)));
    },
  );

  test('manual state estimate distinguishes missing from explicitly zero', () {
    const original = TaxProfile(
      year: 2026,
      stateCode: 'NY',
      manualStateTaxMinor: 800,
    );
    expect(original.copyWith().manualStateTaxMinor, 800);
    expect(original.copyWith(manualStateTaxMinor: 0).manualStateTaxMinor, 0);
    expect(
      original.copyWith(manualStateTaxMinor: null).manualStateTaxMinor,
      isNull,
    );
    expect(
      TaxProfile.fromJson(original.copyWith(manualStateTaxMinor: null).toJson())
          .manualStateTaxMinor,
      isNull,
    );
    expect(original.manualStateTaxMinor, 800);
  });

  test('profile roundtrip preserves distinct jurisdictions and spouses', () {
    const original = TaxProfile(
      year: 2026,
      filingStatus: TaxFilingStatus.marriedJoint,
      useRecordedIncome: false,
      annualIncomeMinor: 10000000,
      additionalIncomeMinor: 100,
      useFederalStandardDeduction: false,
      useStateStandardDeduction: false,
      federalDeductionsMinor: 125,
      stateDeductionsMinor: 250,
      federalPaidMinor: 301,
      statePaidMinor: 401,
      federalCreditsMinor: 501,
      stateCreditsMinor: 601,
      includeSelfEmployment: true,
      selfEmploymentProfitMinor: 5000000,
      spouseSelfEmploymentProfitMinor: 3000000,
      socialSecurityWagesMinor: 900,
      spouseSocialSecurityWagesMinor: 1000,
      medicareWagesMinor: 1900,
    );
    expect(TaxProfile.fromJson(original.toJson()).toJson(), original.toJson());
  });
}
