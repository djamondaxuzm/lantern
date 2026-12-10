import 'tax_models.dart';

/// Official sources checked December 9, 2026. Rules do not roll into new years.
const taxRuleSources = <String, String>{
  'Federal 2026 rates and revised 2025/2026 deductions':
      'https://www.irs.gov/irb/2025-45_IRB',
  'Federal 2025 income tax rates': 'https://www.irs.gov/irb/2024-45_IRB',
  'California 2026 income tax rates':
      'https://www.ftb.ca.gov/forms/2026/2026-540-tax-rate-schedules.pdf',
  'California 2025 income tax rates':
      'https://www.ftb.ca.gov/forms/2025/2025-540-tax-rate-schedules.pdf',
  'California standard deductions':
      'https://www.ftb.ca.gov/about-ftb/newsroom/tax-news/2026/10.html',
  'California Behavioral Health Services Tax':
      'https://www.ftb.ca.gov/forms/2026/2026-540-es-instructions.html',
  'Self-employment tax': 'https://www.irs.gov/pub/irs-pdf/f1040sse.pdf',
  'Social Security wage limits':
      'https://www.ssa.gov/cola/factsheets/2026.html',
  'Additional Medicare Tax': 'https://www.irs.gov/instructions/i8959',
  'Alaska individual income tax': 'https://treasury.dor.alaska.gov/docs/treasurydivisionlibraries/ambba/meeting-minutes/2025_05_15_ambba_packet.pdf',
  'Florida individual income tax':
      'https://floridarevenue.com/faq/Pages/FAQDetails.aspx?FAQID=1466',
  'Nevada individual income tax': 'https://tax.nv.gov/about-nevada-department-of-taxation/income-tax-in-nevada/',
  'New Hampshire tax repeal': 'https://www.revenue.nh.gov/news-and-media/repeal-nh-interest-and-dividends-tax-now-effect',
  'South Dakota individual income tax': 'https://dor.sd.gov/individuals/taxes/',
  'Tennessee tax repeal': 'https://www.tn.gov/revenue/taxes/hall-income-tax/due-date-and-tax-rates.html',
  'Texas individual income tax': 'https://www.texas.gov/business-taxes/taxes',
  'Washington income tax effective years':
      'https://dor.wa.gov/taxes-rates/income-tax',
  'Wyoming individual income tax':
      'https://sao.wyo.gov/wp-content/uploads/2026/01/2025-ACFR-12.22.25.pdf',
};

/// Ordinary income only, for 2025/2026. Washington capital gains are excluded;
/// its new ordinary income tax starts in 2028, outside this ruleset.
const zeroOrdinaryIncomeTaxStates = <String>{
  'AK',
  'FL',
  'NV',
  'NH',
  'SD',
  'TN',
  'TX',
  'WA',
  'WY',
};

class TaxEstimate {
  const TaxEstimate({
    required this.incomeMinor,
    required this.federalDeductionMinor,
    required this.stateDeductionMinor,
    required this.selfEmploymentProfitMinor,
    required this.selfEmploymentExpensesMinor,
    required this.selfEmploymentTaxMinor,
    required this.selfEmploymentDeductionMinor,
    required this.additionalMedicareTaxMinor,
    required this.federalTaxableMinor,
    required this.stateTaxableMinor,
    required this.federalIncomeTaxMinor,
    required this.federalTaxMinor,
    required this.federalBalanceMinor,
    required this.stateIncomeTaxMinor,
    required this.stateTaxMinor,
    required this.stateBalanceMinor,
    required this.totalTaxMinor,
    required this.notes,
    required this.stateAutomatic,
  });
  final int incomeMinor;

  /// Standard/custom deduction totals, excluding the separate SE deduction.
  final int federalDeductionMinor, stateDeductionMinor;

  /// Resolved profit (both spouses in manual mode) and automatic-mode expenses.
  final int selfEmploymentProfitMinor, selfEmploymentExpensesMinor;
  final int selfEmploymentTaxMinor, selfEmploymentDeductionMinor;
  final int additionalMedicareTaxMinor, federalTaxableMinor;

  /// California only. Other state modes do not calculate a taxable-income base.
  final int stateTaxableMinor;

  /// Regular income tax AFTER user-entered nonrefundable income tax credits.
  final int federalIncomeTaxMinor;
  final int? stateIncomeTaxMinor;

  /// Federal adds SE and Additional Medicare; California adds its 1% surcharge.
  final int federalTaxMinor;
  final int? stateTaxMinor, totalTaxMinor;

  /// Positive is owed; negative is potential overpayment/refund. Each
  /// taxing authority's balance remains separate.
  final int federalBalanceMinor;
  final int? stateBalanceMinor;
  final List<String> notes;
  final bool stateAutomatic;
}

int federalStandardDeductionMinor(int year, TaxFilingStatus status) {
  _validYear(year);
  final joint =
      status == TaxFilingStatus.marriedJoint ||
      status == TaxFilingStatus.qualifyingSurvivingSpouse;
  if (year == 2026) {
    return (joint
            ? 32200
            : status == TaxFilingStatus.headOfHousehold
            ? 24150
            : 16100) *
        100;
  }
  // Rev. Proc. 2025-32 replaced the earlier 2025 deductions in 2024-40.
  return (joint
          ? 31500
          : status == TaxFilingStatus.headOfHousehold
          ? 23625
          : 15750) *
      100;
}

int californiaStandardDeductionMinor(int year, TaxFilingStatus status) {
  _validYear(year);
  final single =
      status == TaxFilingStatus.single ||
      status == TaxFilingStatus.marriedSeparate;
  return (year == 2026 ? (single ? 5900 : 11800) : (single ? 5706 : 11412)) *
      100;
}

/// Integer cents and rational products, rounding each tax/deduction line half
/// up to cents. A planning estimate, not a tax-return/table-bin filing engine.
TaxEstimate calculateTaxEstimate(
  TaxProfile profile, {
  required int recordedIncomeMinor,
}) {
  validateTaxProfile(profile);
  _validYear(profile.year);
  if (profile.useRecordedIncome &&
      (recordedIncomeMinor < -maxTaxInputMinor ||
          recordedIncomeMinor > maxTaxInputMinor)) {
    throw const FormatException(
      'Recorded tax-year income exceeds the supported amount limit.',
    );
  }
  final rawIncome = _exact(
    profile.useRecordedIncome
        ? BigInt.from(recordedIncomeMinor) +
              BigInt.from(profile.additionalIncomeMinor)
        : BigInt.from(profile.annualIncomeMinor),
  );
  final automaticSelfEmployment =
      profile.includeSelfEmployment && profile.useIncomeForSelfEmployment;
  final businessExpenses = automaticSelfEmployment
      ? profile.selfEmploymentExpensesMinor
      : 0;
  final income = _positive(rawIncome - businessExpenses);
  final notes = <String>[
    'Planning estimate for calendar-year ordinary income. Investment tax rates, alternative minimum tax, local taxes, penalties, and part-year or multiple-state residency are not calculated.',
    'Only the credits you enter are included. Deduction and credit eligibility are not checked; the basic standard deduction excludes age, blindness, and dependent adjustments.',
    if (profile.useRecordedIncome) 'Recorded income is used without projecting it to year-end. Payroll deposits may exclude withholding; adjust the income total to reflect taxable gross income.',
    if (recordedIncomeMinor < 0 && profile.useRecordedIncome) 'Recorded income includes net reversals. They reduce entered income, but taxable income cannot fall below zero in this estimate.',
    if (rawIncome < 0) 'Income is below zero after reversals; this estimate does not calculate loss carryovers or refunds from losses.',
  ];
  var totalProfit = 0;
  var seTax = 0;
  var seDeduction = 0;
  var additionalMedicare = 0;
  if (profile.includeSelfEmployment) {
    final joint = profile.filingStatus == TaxFilingStatus.marriedJoint;
    if (!automaticSelfEmployment &&
        !joint &&
        (profile.spouseSelfEmploymentProfitMinor != 0 ||
            profile.spouseSocialSecurityWagesMinor != 0)) {
      throw const FormatException(
        'Spouse self-employment inputs require married filing jointly. Clear them or change filing status.',
      );
    }
    final firstProfit = automaticSelfEmployment
        ? income
        : profile.selfEmploymentProfitMinor;
    final secondProfit = automaticSelfEmployment
        ? 0
        : profile.spouseSelfEmploymentProfitMinor;
    totalProfit = _exact(BigInt.from(firstProfit) + BigInt.from(secondProfit));
    if (totalProfit > income) {
      throw const FormatException(
        'Self-employment profit must already be included in, and cannot exceed, the income total.',
      );
    }
    final first = _selfEmployment(
      firstProfit,
      automaticSelfEmployment ? 0 : profile.socialSecurityWagesMinor,
      profile.year,
    );
    final second = joint
        ? _selfEmployment(
            secondProfit,
            automaticSelfEmployment
                ? 0
                : profile.spouseSocialSecurityWagesMinor,
            profile.year,
          )
        : const _SelfEmployment(0, 0, 0);
    seTax = first.taxMinor + second.taxMinor;
    // Each spouse files a separate Schedule SE and rounds their own half.
    seDeduction = first.deductionMinor + second.deductionMinor;
    final threshold = switch (profile.filingStatus) {
      TaxFilingStatus.marriedJoint => 25000000,
      TaxFilingStatus.marriedSeparate => 12500000,
      _ => 20000000,
    };
    additionalMedicare = _rate(
      _positive(
        (automaticSelfEmployment ? 0 : profile.medicareWagesMinor) +
            first.netMinor +
            second.netMinor -
            threshold,
      ),
      90,
    );
    if (automaticSelfEmployment) {
      notes.add(
        'All selected income is treated as your own business receipts. Business expenses are subtracted once for both income tax and self-employment tax; do not enter them again in personal deduction totals. Saved manual profit and wage inputs are not used in this mode.',
      );
      if (joint) {
        notes.add(
          'Automatic mode assigns all business income to you. Use manual self-employment details for separate spouse businesses or mixed payroll and business income.',
        );
      }
      if (businessExpenses > _positive(rawIncome)) {
        notes.add(
          'Business expenses exceed the selected income. Profit is floored at zero; business-loss deductions and carryovers are not calculated.',
        );
      }
    }
    notes.add(
      'Self-employment profit is included income, not added again. Half of regular self-employment tax is deducted automatically from federal and California income; exclude that amount from custom deduction totals.',
    );
    notes.add(
      'Self-employment and Additional Medicare taxes are included. Regular employee payroll taxes, special SE exemptions, optional methods, and business-loss rules are not calculated.',
    );
  } else {
    notes.add(
      'Self-employment and payroll taxes are excluded. Enable self-employment details when they apply.',
    );
  }
  final federalDeduction = profile.useFederalStandardDeduction
      ? federalStandardDeductionMinor(profile.year, profile.filingStatus)
      : profile.federalDeductionsMinor;
  final federalTaxable = _positive(income - seDeduction - federalDeduction);
  final regularFederal = _federalTax(
    federalTaxable,
    profile.year,
    profile.filingStatus,
  );
  final federalAfterCredits = _positive(
    regularFederal - profile.federalCreditsMinor,
  );
  final federalTax = federalAfterCredits + seTax + additionalMedicare;
  if (profile.federalCreditsMinor > regularFederal) {
    notes.add(
      'Federal income tax credits are capped at regular income tax. Excess credits are not refundable here and do not reduce self-employment or Additional Medicare tax.',
    );
  }
  var stateDeduction = 0;
  var stateTaxable = 0;
  int? stateIncomeTax;
  int? stateTax;
  final stateAutomatic =
      profile.stateCode == 'CA' ||
      zeroOrdinaryIncomeTaxStates.contains(profile.stateCode);
  if (profile.stateCode == 'CA') {
    stateDeduction = profile.useStateStandardDeduction
        ? californiaStandardDeductionMinor(profile.year, profile.filingStatus)
        : profile.stateDeductionsMinor;
    stateTaxable = _positive(income - seDeduction - stateDeduction);
    final regularState = _californiaTax(
      stateTaxable,
      profile.year,
      profile.filingStatus,
    );
    stateIncomeTax = _positive(regularState - profile.stateCreditsMinor);
    stateTax = stateIncomeTax + _rate(_positive(stateTaxable - 100000000), 100);
    notes.add(
      'California uses its published rate schedule and 1% Behavioral Health Services Tax above USD 1 million of taxable income. Filing tax-table and whole-dollar rounding can differ.',
    );
    notes.add(
      'California exemption and other credits are included only in your entered state credits. Federal-only deductions should not be included in California deductions.',
    );
    if (profile.stateCreditsMinor > regularState) {
      notes.add(
        'State credits are capped at regular California income tax; they cannot reduce the 1% Behavioral Health Services Tax.',
      );
    }
  } else if (zeroOrdinaryIncomeTaxStates.contains(profile.stateCode)) {
    stateIncomeTax = 0;
    stateTax = 0;
    notes.add(
      'This state has no ordinary individual income tax for ${profile.year}. Separate business, investment, and local taxes are outside this estimate.',
    );
    if (profile.stateCode == 'WA') {
      notes.add(
        'Washington capital gains tax is excluded. Zero ordinary-income-tax rules here apply only to 2025 and 2026, not future years.',
      );
    }
  } else {
    stateIncomeTax = profile.manualStateTaxMinor;
    stateTax = profile.manualStateTaxMinor;
    notes.add(
      stateTax == null
          ? 'Automatic state rules are unavailable for ${taxStates[profile.stateCode]}. Enter annual state tax after credits to complete the combined estimate; unknown state tax is not zero.'
          : 'State tax is your manually entered annual amount after credits. State deductions and credits are not subtracted from that amount again.',
    );
  }
  return TaxEstimate(
    incomeMinor: income,
    federalDeductionMinor: federalDeduction,
    stateDeductionMinor: stateDeduction,
    selfEmploymentProfitMinor: totalProfit,
    selfEmploymentExpensesMinor: businessExpenses,
    selfEmploymentTaxMinor: seTax,
    selfEmploymentDeductionMinor: seDeduction,
    additionalMedicareTaxMinor: additionalMedicare,
    federalTaxableMinor: federalTaxable,
    stateTaxableMinor: stateTaxable,
    federalIncomeTaxMinor: federalAfterCredits,
    federalTaxMinor: federalTax,
    federalBalanceMinor: federalTax - profile.federalPaidMinor,
    stateIncomeTaxMinor: stateIncomeTax,
    stateTaxMinor: stateTax,
    stateBalanceMinor: stateTax == null
        ? null
        : stateTax - profile.statePaidMinor,
    totalTaxMinor: stateTax == null ? null : federalTax + stateTax,
    notes: List.unmodifiable(notes),
    stateAutomatic: stateAutomatic,
  );
}

class _SelfEmployment {
  const _SelfEmployment(this.netMinor, this.taxMinor, this.deductionMinor);
  final int netMinor, taxMinor, deductionMinor;
}

_SelfEmployment _selfEmployment(int profit, int socialSecurityWages, int year) {
  final net = _rate(profit, 9235);
  if (net < 40000) return const _SelfEmployment(0, 0, 0);
  final wageBase = (year == 2026 ? 184500 : 176100) * 100;
  final remaining = _positive(wageBase - socialSecurityWages);
  final socialSecurity = _rate(net < remaining ? net : remaining, 1240);
  final medicare = _rate(net, 290);
  final tax = socialSecurity + medicare;
  return _SelfEmployment(net, tax, _rate(tax, 5000));
}

int _federalTax(int taxable, int year, TaxFilingStatus status) {
  final joint =
      status == TaxFilingStatus.marriedJoint ||
      status == TaxFilingStatus.qualifyingSurvivingSpouse;
  final separate = status == TaxFilingStatus.marriedSeparate;
  final head = status == TaxFilingStatus.headOfHousehold;
  final List<int> upper;
  if (year == 2026) {
    upper = joint
        ? const [24800, 100800, 211400, 403550, 512450, 768700]
        : head
        ? const [17700, 67450, 105700, 201750, 256200, 640600]
        : [12400, 50400, 105700, 201775, 256225, separate ? 384350 : 640600];
  } else {
    upper = joint
        ? const [23850, 96950, 206700, 394600, 501050, 751600]
        : head
        ? const [17000, 64850, 103350, 197300, 250500, 626350]
        : [11925, 48475, 103350, 197300, 250525, separate ? 375800 : 626350];
  }
  const rates = [1000, 1200, 2200, 2400, 3200, 3500, 3700];
  var previous = 0;
  var numerator = BigInt.zero;
  for (var i = 0; i < rates.length; i++) {
    final end = i == upper.length ? taxable : upper[i] * 100;
    final width = (taxable < end ? taxable : end) - previous;
    if (width > 0) numerator += BigInt.from(width) * BigInt.from(rates[i]);
    if (taxable <= end) break;
    previous = end;
  }
  return _roundRatio(numerator, 10000);
}

class _CaliforniaBand {
  const _CaliforniaBand(
    this.lowerDollars,
    this.baseMinor,
    this.rateBasisPoints,
  );
  final int lowerDollars, baseMinor, rateBasisPoints;
}

// Published cumulative bases are preserved: accumulating previously rounded
// rows differs by cents in some upper California bands.
const _ca2026Single = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(11456, 11456, 200),
  _CaliforniaBand(27157, 42858, 400),
  _CaliforniaBand(42861, 105674, 600),
  _CaliforniaBand(59498, 205496, 800),
  _CaliforniaBand(75197, 331088, 930),
  _CaliforniaBand(384109, 3203970, 1030),
  _CaliforniaBand(460927, 3995195, 1130),
  _CaliforniaBand(768213, 7467527, 1230),
];
const _ca2026Joint = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(22912, 22912, 200),
  _CaliforniaBand(54314, 85716, 400),
  _CaliforniaBand(85722, 211348, 600),
  _CaliforniaBand(118996, 410992, 800),
  _CaliforniaBand(150394, 662176, 930),
  _CaliforniaBand(768218, 6407939, 1030),
  _CaliforniaBand(921854, 7990390, 1130),
  _CaliforniaBand(1536426, 14935054, 1230),
];
const _ca2026Head = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(22927, 22927, 200),
  _CaliforniaBand(54316, 85705, 400),
  _CaliforniaBand(70018, 148513, 600),
  _CaliforniaBand(86654, 248329, 800),
  _CaliforniaBand(102356, 373945, 930),
  _CaliforniaBand(522385, 4280215, 1030),
  _CaliforniaBand(626864, 5356349, 1130),
  _CaliforniaBand(1044771, 10078698, 1230),
];
const _ca2025Single = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(11079, 11079, 200),
  _CaliforniaBand(26264, 41449, 400),
  _CaliforniaBand(41452, 102201, 600),
  _CaliforniaBand(57542, 198741, 800),
  _CaliforniaBand(72724, 320197, 930),
  _CaliforniaBand(371479, 3098619, 1030),
  _CaliforniaBand(445771, 3863827, 1130),
  _CaliforniaBand(742953, 7221984, 1230),
];
const _ca2025Joint = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(22158, 22158, 200),
  _CaliforniaBand(52528, 82898, 400),
  _CaliforniaBand(82904, 204402, 600),
  _CaliforniaBand(115084, 397482, 800),
  _CaliforniaBand(145448, 640394, 930),
  _CaliforniaBand(742958, 6197237, 1030),
  _CaliforniaBand(891542, 7727652, 1130),
  _CaliforniaBand(1485906, 14443965, 1230),
];
const _ca2025Head = [
  _CaliforniaBand(0, 0, 100),
  _CaliforniaBand(22173, 22173, 200),
  _CaliforniaBand(52530, 82887, 400),
  _CaliforniaBand(67716, 143631, 600),
  _CaliforniaBand(83805, 240165, 800),
  _CaliforniaBand(98990, 361645, 930),
  _CaliforniaBand(505208, 4139472, 1030),
  _CaliforniaBand(606251, 5180215, 1130),
  _CaliforniaBand(1010417, 9747291, 1230),
];

int _californiaTax(int taxable, int year, TaxFilingStatus status) {
  final joint =
      status == TaxFilingStatus.marriedJoint ||
      status == TaxFilingStatus.qualifyingSurvivingSpouse;
  final head = status == TaxFilingStatus.headOfHousehold;
  final bands = year == 2026
      ? (joint
            ? _ca2026Joint
            : head
            ? _ca2026Head
            : _ca2026Single)
      : (joint
            ? _ca2025Joint
            : head
            ? _ca2025Head
            : _ca2025Single);
  for (final band in bands.reversed) {
    final lower = band.lowerDollars * 100;
    if (taxable > lower) {
      return band.baseMinor + _rate(taxable - lower, band.rateBasisPoints);
    }
  }
  return 0;
}

void _validYear(int year) {
  if (!supportedTaxYears.contains(year)) {
    throw const FormatException(
      'Tax rules are available only for 2025 and 2026.',
    );
  }
}

int _positive(int value) => value < 0 ? 0 : value;
int _rate(int minor, int basisPoints) =>
    _roundRatio(BigInt.from(minor) * BigInt.from(basisPoints), 10000);
int _roundRatio(BigInt numerator, int denominator) => _exact(
  (numerator + BigInt.from(denominator ~/ 2)) ~/ BigInt.from(denominator),
);
int _exact(BigInt value) {
  final limit = BigInt.from(9007199254740991);
  if (value < -limit || value > limit) {
    throw const FormatException(
      'Tax calculation exceeds the exact supported amount range.',
    );
  }
  return value.toInt();
}
