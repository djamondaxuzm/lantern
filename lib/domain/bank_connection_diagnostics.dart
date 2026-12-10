/// Sanitized support metadata from one bank connection. No financial values,
/// account identities, credentials, or arbitrary provider text are retained.
class BankConnectionDiagnostics {
  BankConnectionDiagnostics._({
    required this.connectionId,
    required this.accounts,
    required this.item,
    required this.classification,
    required this.nextAction,
  });

  final int version = 1;
  final String connectionId, classification, nextAction;
  final BankAccountDiagnostics accounts;
  final BankItemDiagnostics item;

  factory BankConnectionDiagnostics.fromJson(
    Map<String, dynamic> json, {
    required String expectedConnectionId,
    Iterable<String> forbiddenValues = const [],
  }) {
    final forbidden = forbiddenValues
        .where((value) => value.isNotEmpty)
        .toList();
    final row = _object(json, {
      'version',
      'connectionId',
      'accounts',
      'item',
      'classification',
      'nextAction',
    });
    if (row['version'] is! int || row['version'] != 1) _invalid();
    final id = _identifier(row['connectionId'], forbidden);
    if (id == null || id != expectedConnectionId) _invalid();
    final accounts = BankAccountDiagnostics._parse(row['accounts'], forbidden);
    final item = BankItemDiagnostics._parse(row['item'], forbidden);
    if (item.itemId != null && item.itemId != id) _invalid();
    final expected = _outcome(accounts, item);
    if (row['classification'] != expected.$1 ||
        row['nextAction'] != expected.$2) {
      _invalid();
    }
    return BankConnectionDiagnostics._(
      connectionId: id,
      accounts: accounts,
      item: item,
      classification: expected.$1,
      nextAction: expected.$2,
    );
  }

  /// Intentionally assembled from validated fields, never the original JSON.
  String get supportReport {
    String known(Object? value) => value?.toString() ?? 'unknown';
    String time(DateTime? value) => value?.toIso8601String() ?? 'unknown';
    final lines = [
      'Lantern bank connection diagnostic (version 1)',
      'Connection: $connectionId',
      'Result: $classification',
      'Next action: $nextAction',
      'Accounts request: ${accounts.status}',
      'Accounts request ID: ${known(accounts.requestId)}',
      'Accounts request error: ${known(accounts.errorCode)}',
      'Provider accounts: ${known(accounts.totalCount)}',
      'Provider loans: ${known(accounts.loanCount)}',
      'Importable accounts: ${known(accounts.supportedCount)}',
      'Importable loans: ${known(accounts.supportedLoanCount)}',
      for (final group in accounts.groups)
        'Account group: ${group.type}/${group.subtype}, ${group.currency}, '
            '${group.supportStatus}, count ${group.count}',
      'Item status request: ${item.status}',
      'Item request ID: ${known(item.requestId)}',
      'Item request error: ${known(item.requestErrorCode)}',
      'Item error: ${known(item.errorCode)}',
      'Item ID: ${known(item.itemId)}',
      'Institution ID: ${known(item.institutionId)}',
      'Products: ${item.products.join(', ')}',
      'Consented products: ${item.consentedProducts.join(', ')}',
      'Consented data scopes: ${item.consentedDataScopes.join(', ')}',
      'Update type: ${known(item.updateType)}',
      'Last successful Transactions update: ${time(item.lastSuccessfulTransactionsUpdate)}',
      'Last failed Transactions update: ${time(item.lastFailedTransactionsUpdate)}',
    ];
    return lines.join('\n');
  }
}

class BankAccountDiagnostics {
  BankAccountDiagnostics._({
    required this.status,
    required this.errorCode,
    required this.requestId,
    required this.totalCount,
    required this.loanCount,
    required this.supportedCount,
    required this.supportedLoanCount,
    required List<BankDiagnosticAccountGroup> groups,
  }) : groups = List.unmodifiable(groups);

  final String status;
  final String? errorCode, requestId;
  final int? totalCount, loanCount, supportedCount, supportedLoanCount;
  final List<BankDiagnosticAccountGroup> groups;

  factory BankAccountDiagnostics._parse(Object? value, List<String> forbidden) {
    final row = _object(value, {
      'status',
      'errorCode',
      'requestId',
      'totalCount',
      'loanCount',
      'supportedCount',
      'supportedLoanCount',
      'groups',
    });
    final status = _enum(row['status'], {'ok', 'error'});
    final error = _nullableEnum(row['errorCode'], _errors);
    final rawGroups = row['groups'];
    if (rawGroups is! List || rawGroups.length > 250) _invalid();
    final groups = rawGroups.map(BankDiagnosticAccountGroup._parse).toList();
    final total = _count(row['totalCount']);
    final loans = _count(row['loanCount']);
    final supported = _count(row['supportedCount']);
    final supportedLoans = _count(row['supportedLoanCount']);
    if (status == 'error') {
      if (error == null ||
          total != null ||
          loans != null ||
          supported != null ||
          supportedLoans != null ||
          groups.isNotEmpty) {
        _invalid();
      }
    } else {
      if (error != null ||
          total == null ||
          loans == null ||
          supported == null ||
          supportedLoans == null)
        _invalid();
      final keys = <String>{};
      int groupTotal = 0,
          groupLoans = 0,
          groupSupported = 0,
          groupSupportedLoans = 0;
      for (final group in groups) {
        if (!keys.add(
          '${group.type}|${group.subtype}|${group.currency}|${group.supportStatus}',
        )) {
          _invalid();
        }
        groupTotal += group.count;
        if (group.type == 'loan') groupLoans += group.count;
        if (group.supportStatus == 'SUPPORTED') {
          groupSupported += group.count;
          if (group.type == 'loan') groupSupportedLoans += group.count;
        }
      }
      if (total != groupTotal ||
          loans != groupLoans ||
          supported != groupSupported ||
          supportedLoans != groupSupportedLoans) {
        _invalid();
      }
    }
    return BankAccountDiagnostics._(
      status: status,
      errorCode: error,
      requestId: _identifier(row['requestId'], forbidden),
      totalCount: total,
      loanCount: loans,
      supportedCount: supported,
      supportedLoanCount: supportedLoans,
      groups: groups,
    );
  }
}

class BankDiagnosticAccountGroup {
  const BankDiagnosticAccountGroup._(
    this.type,
    this.subtype,
    this.currency,
    this.supportStatus,
    this.count,
  );
  final String type, subtype, currency, supportStatus;
  final int count;

  factory BankDiagnosticAccountGroup._parse(Object? value) {
    final row = _object(value, {
      'type',
      'subtype',
      'currency',
      'supportStatus',
      'count',
    });
    final type = _enum(row['type'], _types);
    final subtype = _enum(row['subtype'], _subtypes);
    final currency = row['currency'];
    if (currency is! String ||
        !(currency == 'unknown' || RegExp(r'^[A-Z]{3}$').hasMatch(currency)))
      _invalid();
    final status = _enum(row['supportStatus'], {
      'SUPPORTED',
      'UNSUPPORTED_TYPE',
      'UNSUPPORTED_CURRENCY',
      'BALANCE_UNAVAILABLE',
    });
    final count = _count(row['count']);
    if (count == null || count == 0) _invalid();
    final supportedType =
        type == 'loan' ||
        (type == 'credit' && subtype == 'credit card') ||
        (type == 'depository' && {'checking', 'savings'}.contains(subtype));
    final coherent = switch (status) {
      'SUPPORTED' ||
      'BALANCE_UNAVAILABLE' => supportedType && currency == 'USD',
      'UNSUPPORTED_CURRENCY' => supportedType && currency != 'USD',
      _ => !supportedType,
    };
    if (!coherent) _invalid();
    return BankDiagnosticAccountGroup._(type, subtype, currency, status, count);
  }
}

class BankItemDiagnostics {
  BankItemDiagnostics._({
    required this.status,
    required this.requestErrorCode,
    required this.errorCode,
    required this.requestId,
    required this.itemId,
    required this.institutionId,
    required List<String> products,
    required List<String> consentedProducts,
    required List<String> consentedDataScopes,
    required this.updateType,
    required this.lastSuccessfulTransactionsUpdate,
    required this.lastFailedTransactionsUpdate,
  }) : products = List.unmodifiable(products),
       consentedProducts = List.unmodifiable(consentedProducts),
       consentedDataScopes = List.unmodifiable(consentedDataScopes);

  final String status;
  final String? requestErrorCode,
      errorCode,
      requestId,
      itemId,
      institutionId,
      updateType;
  final List<String> products, consentedProducts, consentedDataScopes;
  final DateTime? lastSuccessfulTransactionsUpdate,
      lastFailedTransactionsUpdate;

  factory BankItemDiagnostics._parse(Object? value, List<String> forbidden) {
    final row = _object(value, {
      'status',
      'requestErrorCode',
      'errorCode',
      'requestId',
      'itemId',
      'institutionId',
      'products',
      'consentedProducts',
      'consentedDataScopes',
      'updateType',
      'lastSuccessfulTransactionsUpdate',
      'lastFailedTransactionsUpdate',
    });
    final status = _enum(row['status'], {'ok', 'error'});
    final requestError = _nullableEnum(row['requestErrorCode'], _errors);
    final error = _nullableEnum(row['errorCode'], _errors);
    final id = _identifier(row['itemId'], forbidden);
    final products = _list(row['products'], _products);
    final consentedProducts = _list(row['consentedProducts'], _products);
    final consentedScopes = _list(row['consentedDataScopes'], _scopes);
    final updateType = _nullableEnum(row['updateType'], {
      'background',
      'user_present_required',
    });
    final success = _timestamp(row['lastSuccessfulTransactionsUpdate']);
    final failed = _timestamp(row['lastFailedTransactionsUpdate']);
    if (status == 'ok') {
      if (requestError != null || id == null) _invalid();
    } else if (requestError == null ||
        error != null ||
        products.isNotEmpty ||
        consentedProducts.isNotEmpty ||
        consentedScopes.isNotEmpty ||
        updateType != null ||
        success != null ||
        failed != null) {
      _invalid();
    }
    return BankItemDiagnostics._(
      status: status,
      requestErrorCode: requestError,
      errorCode: error,
      requestId: _identifier(row['requestId'], forbidden),
      itemId: id,
      institutionId: _identifier(row['institutionId'], forbidden),
      products: products,
      consentedProducts: consentedProducts,
      consentedDataScopes: consentedScopes,
      updateType: updateType,
      lastSuccessfulTransactionsUpdate: success,
      lastFailedTransactionsUpdate: failed,
    );
  }
}

(String, String) _outcome(
  BankAccountDiagnostics accounts,
  BankItemDiagnostics item,
) {
  if (accounts.status != 'ok' || item.status != 'ok') {
    return ('DIAGNOSTICS_INCOMPLETE', 'RETRY_DIAGNOSTIC');
  }
  if (item.errorCode != null) {
    return _repairErrors.contains(item.errorCode)
        ? ('CONNECTION_NEEDS_REPAIR', 'REPAIR_CONNECTION')
        : ('CONNECTION_ERROR', 'RETRY_DIAGNOSTIC');
  }
  final failed = item.lastFailedTransactionsUpdate;
  final success = item.lastSuccessfulTransactionsUpdate;
  if (failed != null && (success == null || failed.isAfter(success))) {
    return ('CONNECTION_ERROR', 'RETRY_DIAGNOSTIC');
  }
  if (accounts.supportedLoanCount! > 0)
    return ('LOAN_AVAILABLE', 'SELECT_LOAN');
  if (accounts.loanCount! > 0)
    return ('LOAN_FILTERED', 'REVIEW_FILTERED_ACCOUNTS');
  if (accounts.totalCount == 0) return ('NO_ACCOUNTS', 'REPAIR_CONNECTION');
  return ('LOAN_NOT_RETURNED', 'CONTACT_PROVIDER');
}

Never _invalid() =>
    throw const FormatException('Invalid bank diagnostic response.');

Map<String, dynamic> _object(Object? value, Set<String> fields) {
  if (value is! Map<String, dynamic> ||
      value.length != fields.length ||
      value.keys.any((key) => !fields.contains(key)))
    _invalid();
  return value;
}

String _enum(Object? value, Set<String> allowed) {
  if (value is! String || !allowed.contains(value)) _invalid();
  return value;
}

String? _nullableEnum(Object? value, Set<String> allowed) =>
    value == null ? null : _enum(value, allowed);

String? _identifier(Object? value, List<String> forbidden) {
  if (value == null) return null;
  if (value is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value) ||
      RegExp(
        r'^(?:access|public|link|processor)-(?:sandbox|production|development)-',
        caseSensitive: false,
      ).hasMatch(value) ||
      forbidden.any(value.contains))
    _invalid();
  return value;
}

int? _count(Object? value) {
  if (value == null) return null;
  if (value is! int || value < 0 || value > 250) _invalid();
  return value;
}

List<String> _list(Object? value, Set<String> allowed) {
  if (value is! List || value.length > 64) _invalid();
  final result = value.map((entry) => _enum(entry, allowed)).toList();
  if (result.toSet().length != result.length) _invalid();
  return result;
}

DateTime? _timestamp(Object? value) {
  if (value == null) return null;
  if (value is! String ||
      value.length > 32 ||
      !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$')
          .hasMatch(value)) {
    _invalid();
  }
  final result = DateTime.tryParse(value);
  if (result == null ||
      !result.isUtc ||
      result.toIso8601String().substring(0, 19) != value.substring(0, 19))
    _invalid();
  return result;
}

const _types = {
  'depository',
  'credit',
  'loan',
  'investment',
  'brokerage',
  'payroll',
  'other',
  'unknown',
};
const _subtypes = {
  'checking',
  'savings',
  'credit card',
  'auto',
  'business',
  'commercial',
  'commercial line of credit',
  'construction',
  'consumer',
  'home equity',
  'home equity loan',
  'loan',
  'mortgage',
  'overdraft',
  'line of credit',
  'student',
  'other',
  'cash management',
  'hsa',
  'cd',
  'money market',
  'paypal',
  'prepaid',
  'ebt',
  'limited purpose checking',
  'brokerage',
  '401a',
  '401k',
  '403B',
  '457b',
  '529',
  'ira',
  'roth',
  'roth 401k',
  'pension',
  'retirement',
  'trust',
  'unknown',
};
const _products = {
  'assets',
  'auth',
  'balance',
  'balance_plus',
  'identity',
  'identity_match',
  'investments',
  'investments_auth',
  'liabilities',
  'transactions',
  'signal',
  'statements',
  'transfer',
  'income',
  'income_verification',
  'recurring_transactions',
  'transactions_refresh',
  'payment_initiation',
  'employment',
  'layer',
  'protect_linked_bank',
  'protect_transactions',
  'cra_base_report',
  'cra_income_insights',
  'cra_cashflow_insights',
  'cra_lend_score',
  'cra_partner_insights',
  'cra_network_insights',
  'cra_home_lending_voa',
};
const _scopes = {
  'account_balance_info',
  'contact_info',
  'account_routing_number',
  'transactions',
  'credit_loan_info',
  'investments',
  'payroll_info',
  'income_verification_paystubs_info',
  'income_verification_w2s_info',
  'income_verification_bank_statements',
  'income_verification_employment_info',
  'bank_statements',
  'risk_info',
  'network_insights_lite',
  'fraud_info',
};
const _errors = {
  'ITEM_LOGIN_REQUIRED',
  'PENDING_EXPIRATION',
  'INVALID_CREDENTIALS',
  'INVALID_ACCESS_TOKEN',
  'ITEM_NOT_FOUND',
  'ACCESS_NOT_GRANTED',
  'USER_PERMISSION_REVOKED',
  'ITEM_LOCKED',
  'ITEM_NOT_SUPPORTED',
  'INSTITUTION_DOWN',
  'INSTITUTION_NOT_RESPONDING',
  'INSTITUTION_NOT_AVAILABLE',
  'INSTITUTION_NO_LONGER_SUPPORTED',
  'RATE_LIMIT_EXCEEDED',
  'PRODUCT_NOT_READY',
  'PRODUCTS_NOT_SUPPORTED',
  'ADDITIONAL_CONSENT_REQUIRED',
  'NO_ACCOUNTS',
  'NO_LIABILITY_ACCOUNTS',
  'NO_AUTH_ACCOUNTS',
  'INTERNAL_SERVER_ERROR',
  'API_ERROR',
  'INVALID_BANK_DATA',
  'PROVIDER_ERROR',
  'PROVIDER_UNAVAILABLE',
};
const _repairErrors = {
  'ITEM_LOGIN_REQUIRED',
  'PENDING_EXPIRATION',
  'INVALID_ACCESS_TOKEN',
  'ITEM_NOT_FOUND',
  'ACCESS_NOT_GRANTED',
  'USER_PERMISSION_REVOKED',
  'ADDITIONAL_CONSENT_REQUIRED',
};
