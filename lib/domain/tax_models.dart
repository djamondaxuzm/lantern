// Annual tax inputs are saved only inside the encrypted finance database.
// Monetary values are integer USD cents, never binary floating point.
const maxTaxInputMinor = 100000000000;
const supportedTaxYears = [2026, 2025];

enum TaxFilingStatus {
  single,
  marriedJoint,
  marriedSeparate,
  headOfHousehold,
  qualifyingSurvivingSpouse,
}

String taxFilingStatusLabel(TaxFilingStatus status) => switch (status) {
  TaxFilingStatus.single => 'Single',
  TaxFilingStatus.marriedJoint => 'Married filing jointly',
  TaxFilingStatus.marriedSeparate => 'Married filing separately',
  TaxFilingStatus.headOfHousehold => 'Head of household',
  TaxFilingStatus.qualifyingSurvivingSpouse => 'Qualifying surviving spouse',
};

const taxStates = <String, String>{
  'AL': 'Alabama',
  'AK': 'Alaska',
  'AZ': 'Arizona',
  'AR': 'Arkansas',
  'CA': 'California',
  'CO': 'Colorado',
  'CT': 'Connecticut',
  'DE': 'Delaware',
  'DC': 'District of Columbia',
  'FL': 'Florida',
  'GA': 'Georgia',
  'HI': 'Hawaii',
  'ID': 'Idaho',
  'IL': 'Illinois',
  'IN': 'Indiana',
  'IA': 'Iowa',
  'KS': 'Kansas',
  'KY': 'Kentucky',
  'LA': 'Louisiana',
  'ME': 'Maine',
  'MD': 'Maryland',
  'MA': 'Massachusetts',
  'MI': 'Michigan',
  'MN': 'Minnesota',
  'MS': 'Mississippi',
  'MO': 'Missouri',
  'MT': 'Montana',
  'NE': 'Nebraska',
  'NV': 'Nevada',
  'NH': 'New Hampshire',
  'NJ': 'New Jersey',
  'NM': 'New Mexico',
  'NY': 'New York',
  'NC': 'North Carolina',
  'ND': 'North Dakota',
  'OH': 'Ohio',
  'OK': 'Oklahoma',
  'OR': 'Oregon',
  'PA': 'Pennsylvania',
  'RI': 'Rhode Island',
  'SC': 'South Carolina',
  'SD': 'South Dakota',
  'TN': 'Tennessee',
  'TX': 'Texas',
  'UT': 'Utah',
  'VT': 'Vermont',
  'VA': 'Virginia',
  'WA': 'Washington',
  'WV': 'West Virginia',
  'WI': 'Wisconsin',
  'WY': 'Wyoming',
};

const _unchangedTaxValue = Object();

class TaxProfile {
  const TaxProfile({
    required this.year,
    this.stateCode = 'CA',
    this.filingStatus = TaxFilingStatus.single,
    this.useRecordedIncome = true,
    this.annualIncomeMinor = 0,
    this.additionalIncomeMinor = 0,
    this.useFederalStandardDeduction = true,
    this.useStateStandardDeduction = true,
    this.federalDeductionsMinor = 0,
    this.stateDeductionsMinor = 0,
    this.federalPaidMinor = 0,
    this.statePaidMinor = 0,
    this.federalCreditsMinor = 0,
    this.stateCreditsMinor = 0,
    this.manualStateTaxMinor,
    this.includeSelfEmployment = false,
    this.useIncomeForSelfEmployment = true,
    this.selfEmploymentExpensesMinor = 0,
    this.selfEmploymentProfitMinor = 0,
    this.spouseSelfEmploymentProfitMinor = 0,
    this.socialSecurityWagesMinor = 0,
    this.spouseSocialSecurityWagesMinor = 0,
    this.medicareWagesMinor = 0,
  });

  final int year;
  final String stateCode;
  final TaxFilingStatus filingStatus;
  final bool useRecordedIncome;
  final int annualIncomeMinor;
  final int additionalIncomeMinor;
  final bool useFederalStandardDeduction;
  final bool useStateStandardDeduction;
  final int federalDeductionsMinor;
  final int stateDeductionsMinor;
  final int federalPaidMinor;
  final int statePaidMinor;
  final int federalCreditsMinor;
  final int stateCreditsMinor;
  final int? manualStateTaxMinor;
  final bool includeSelfEmployment;

  /// Automatic mode treats selected income as this person's business receipts.
  /// Mixed wages or a spouse's business require manual allocation.
  final bool useIncomeForSelfEmployment;
  final int selfEmploymentExpensesMinor;
  final int selfEmploymentProfitMinor;
  final int spouseSelfEmploymentProfitMinor;
  final int socialSecurityWagesMinor;
  final int spouseSocialSecurityWagesMinor;
  final int medicareWagesMinor;

  TaxProfile copyWith({
    int? year,
    String? stateCode,
    TaxFilingStatus? filingStatus,
    bool? useRecordedIncome,
    int? annualIncomeMinor,
    int? additionalIncomeMinor,
    bool? useFederalStandardDeduction,
    bool? useStateStandardDeduction,
    int? federalDeductionsMinor,
    int? stateDeductionsMinor,
    int? federalPaidMinor,
    int? statePaidMinor,
    int? federalCreditsMinor,
    int? stateCreditsMinor,
    Object? manualStateTaxMinor = _unchangedTaxValue,
    bool? includeSelfEmployment,
    bool? useIncomeForSelfEmployment,
    int? selfEmploymentExpensesMinor,
    int? selfEmploymentProfitMinor,
    int? spouseSelfEmploymentProfitMinor,
    int? socialSecurityWagesMinor,
    int? spouseSocialSecurityWagesMinor,
    int? medicareWagesMinor,
  }) => TaxProfile(
    year: year ?? this.year,
    stateCode: stateCode ?? this.stateCode,
    filingStatus: filingStatus ?? this.filingStatus,
    useRecordedIncome: useRecordedIncome ?? this.useRecordedIncome,
    annualIncomeMinor: annualIncomeMinor ?? this.annualIncomeMinor,
    additionalIncomeMinor: additionalIncomeMinor ?? this.additionalIncomeMinor,
    useFederalStandardDeduction:
        useFederalStandardDeduction ?? this.useFederalStandardDeduction,
    useStateStandardDeduction:
        useStateStandardDeduction ?? this.useStateStandardDeduction,
    federalDeductionsMinor:
        federalDeductionsMinor ?? this.federalDeductionsMinor,
    stateDeductionsMinor: stateDeductionsMinor ?? this.stateDeductionsMinor,
    federalPaidMinor: federalPaidMinor ?? this.federalPaidMinor,
    statePaidMinor: statePaidMinor ?? this.statePaidMinor,
    federalCreditsMinor: federalCreditsMinor ?? this.federalCreditsMinor,
    stateCreditsMinor: stateCreditsMinor ?? this.stateCreditsMinor,
    manualStateTaxMinor: identical(manualStateTaxMinor, _unchangedTaxValue)
        ? this.manualStateTaxMinor
        : manualStateTaxMinor as int?,
    includeSelfEmployment: includeSelfEmployment ?? this.includeSelfEmployment,
    useIncomeForSelfEmployment:
        useIncomeForSelfEmployment ?? this.useIncomeForSelfEmployment,
    selfEmploymentExpensesMinor:
        selfEmploymentExpensesMinor ?? this.selfEmploymentExpensesMinor,
    selfEmploymentProfitMinor:
        selfEmploymentProfitMinor ?? this.selfEmploymentProfitMinor,
    spouseSelfEmploymentProfitMinor:
        spouseSelfEmploymentProfitMinor ?? this.spouseSelfEmploymentProfitMinor,
    socialSecurityWagesMinor:
        socialSecurityWagesMinor ?? this.socialSecurityWagesMinor,
    spouseSocialSecurityWagesMinor:
        spouseSocialSecurityWagesMinor ?? this.spouseSocialSecurityWagesMinor,
    medicareWagesMinor: medicareWagesMinor ?? this.medicareWagesMinor,
  );

  Map<String, Object?> toJson() => {
    'version': 2,
    'year': year,
    'stateCode': stateCode,
    'filingStatus': filingStatus.name,
    'useRecordedIncome': useRecordedIncome,
    'annualIncomeMinor': annualIncomeMinor,
    'additionalIncomeMinor': additionalIncomeMinor,
    'useFederalStandardDeduction': useFederalStandardDeduction,
    'useStateStandardDeduction': useStateStandardDeduction,
    'federalDeductionsMinor': federalDeductionsMinor,
    'stateDeductionsMinor': stateDeductionsMinor,
    'federalPaidMinor': federalPaidMinor,
    'statePaidMinor': statePaidMinor,
    'federalCreditsMinor': federalCreditsMinor,
    'stateCreditsMinor': stateCreditsMinor,
    'manualStateTaxMinor': manualStateTaxMinor,
    'includeSelfEmployment': includeSelfEmployment,
    'useIncomeForSelfEmployment': useIncomeForSelfEmployment,
    'selfEmploymentExpensesMinor': selfEmploymentExpensesMinor,
    'selfEmploymentProfitMinor': selfEmploymentProfitMinor,
    'spouseSelfEmploymentProfitMinor': spouseSelfEmploymentProfitMinor,
    'socialSecurityWagesMinor': socialSecurityWagesMinor,
    'spouseSocialSecurityWagesMinor': spouseSocialSecurityWagesMinor,
    'medicareWagesMinor': medicareWagesMinor,
  };

  factory TaxProfile.fromJson(Map<String, Object?> json) {
    const legacyKeys = {
      'version',
      'year',
      'stateCode',
      'filingStatus',
      'useRecordedIncome',
      'annualIncomeMinor',
      'additionalIncomeMinor',
      'useFederalStandardDeduction',
      'useStateStandardDeduction',
      'federalDeductionsMinor',
      'stateDeductionsMinor',
      'federalPaidMinor',
      'statePaidMinor',
      'federalCreditsMinor',
      'stateCreditsMinor',
      'manualStateTaxMinor',
      'includeSelfEmployment',
      'selfEmploymentProfitMinor',
      'spouseSelfEmploymentProfitMinor',
      'socialSecurityWagesMinor',
      'spouseSocialSecurityWagesMinor',
      'medicareWagesMinor',
    };
    final version = json['version'];
    final keys = {
      ...legacyKeys,
      if (version == 2) ...{
        'useIncomeForSelfEmployment',
        'selfEmploymentExpensesMinor',
      },
    };
    if (json.length != keys.length ||
        !keys.every(json.containsKey) ||
        (version != 1 && version != 2) ||
        version is! int) {
      throw const FormatException('This saved tax profile is not supported.');
    }
    int amount(String key) {
      final value = json[key];
      if (value is! int)
        throw const FormatException('Invalid saved tax amount.');
      return value;
    }

    bool flag(String key) {
      final value = json[key];
      if (value is! bool)
        throw const FormatException('Invalid saved tax option.');
      return value;
    }

    final state = json['stateCode'];
    final rawStatus = json['filingStatus'];
    final manual = json['manualStateTaxMinor'];
    if (state is! String ||
        rawStatus is! String ||
        (manual != null && manual is! int)) {
      throw const FormatException('Invalid saved tax profile.');
    }
    final statuses = TaxFilingStatus.values.where((s) => s.name == rawStatus);
    if (statuses.length != 1) {
      throw const FormatException('Invalid saved filing status.');
    }
    final profile = TaxProfile(
      year: amount('year'),
      stateCode: state,
      filingStatus: statuses.single,
      useRecordedIncome: flag('useRecordedIncome'),
      annualIncomeMinor: amount('annualIncomeMinor'),
      additionalIncomeMinor: amount('additionalIncomeMinor'),
      useFederalStandardDeduction: flag('useFederalStandardDeduction'),
      useStateStandardDeduction: flag('useStateStandardDeduction'),
      federalDeductionsMinor: amount('federalDeductionsMinor'),
      stateDeductionsMinor: amount('stateDeductionsMinor'),
      federalPaidMinor: amount('federalPaidMinor'),
      statePaidMinor: amount('statePaidMinor'),
      federalCreditsMinor: amount('federalCreditsMinor'),
      stateCreditsMinor: amount('stateCreditsMinor'),
      manualStateTaxMinor: manual as int?,
      includeSelfEmployment: flag('includeSelfEmployment'),
      // Preserve existing enabled estimates, including a saved zero. Profiles
      // with SE disabled adopt automatic mode when enabled later.
      useIncomeForSelfEmployment: version == 1
          ? !flag('includeSelfEmployment')
          : flag('useIncomeForSelfEmployment'),
      selfEmploymentExpensesMinor: version == 1
          ? 0
          : amount('selfEmploymentExpensesMinor'),
      selfEmploymentProfitMinor: amount('selfEmploymentProfitMinor'),
      spouseSelfEmploymentProfitMinor: amount(
        'spouseSelfEmploymentProfitMinor',
      ),
      socialSecurityWagesMinor: amount('socialSecurityWagesMinor'),
      spouseSocialSecurityWagesMinor: amount('spouseSocialSecurityWagesMinor'),
      medicareWagesMinor: amount('medicareWagesMinor'),
    );
    validateTaxProfile(profile);
    return profile;
  }
}

void validateTaxProfile(TaxProfile profile) {
  if (profile.year < 1900 ||
      profile.year > 9998 ||
      !taxStates.containsKey(profile.stateCode)) {
    throw const FormatException('Choose a valid tax year and U.S. state.');
  }
  final amounts = [
    profile.annualIncomeMinor,
    profile.additionalIncomeMinor,
    profile.federalDeductionsMinor,
    profile.stateDeductionsMinor,
    profile.federalPaidMinor,
    profile.statePaidMinor,
    profile.federalCreditsMinor,
    profile.stateCreditsMinor,
    profile.selfEmploymentProfitMinor,
    profile.selfEmploymentExpensesMinor,
    profile.spouseSelfEmploymentProfitMinor,
    profile.socialSecurityWagesMinor,
    profile.spouseSocialSecurityWagesMinor,
    profile.medicareWagesMinor,
    if (profile.manualStateTaxMinor != null) profile.manualStateTaxMinor!,
  ];
  if (amounts.any((value) => value < 0 || value > maxTaxInputMinor)) {
    throw const FormatException(
      'Tax amounts must be between zero and 1 billion USD.',
    );
  }
}

class TaxIncomeCategory {
  const TaxIncomeCategory({
    required this.category,
    required this.incomeMinor,
    required this.entryCount,
  });
  final String category;
  final int incomeMinor, entryCount;
}

class TaxIncomeSummary {
  const TaxIncomeSummary({
    required this.year,
    required this.incomeMinor,
    required this.entryCount,
    required this.pendingIncomeMinor,
    required this.pendingCount,
    required this.reviewCount,
    required this.categories,
  });
  final int year,
      incomeMinor,
      entryCount,
      pendingIncomeMinor,
      pendingCount,
      reviewCount;
  final List<TaxIncomeCategory> categories;
}
