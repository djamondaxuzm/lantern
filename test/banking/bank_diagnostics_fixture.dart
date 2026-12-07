Map<String, dynamic> bankDiagnosticsFixture({
  String connectionId = 'item-selected',
  String classification = 'LOAN_AVAILABLE',
}) {
  final accounts = <String, dynamic>{
    'status': 'ok',
    'errorCode': null,
    'requestId': 'accounts-request-123',
    'totalCount': 2,
    'loanCount': 1,
    'supportedCount': 2,
    'supportedLoanCount': 1,
    'groups': <Map<String, dynamic>>[
      {
        'type': 'depository',
        'subtype': 'savings',
        'currency': 'USD',
        'supportStatus': 'SUPPORTED',
        'count': 1,
      },
      {
        'type': 'loan',
        'subtype': 'auto',
        'currency': 'USD',
        'supportStatus': 'SUPPORTED',
        'count': 1,
      },
    ],
  };
  final item = <String, dynamic>{
    'status': 'ok',
    'requestErrorCode': null,
    'errorCode': null,
    'requestId': 'item-request-456',
    'itemId': connectionId,
    'institutionId': 'ins_synthetic',
    'products': <String>['transactions'],
    'consentedProducts': <String>['transactions'],
    'consentedDataScopes': <String>['account_balance_info', 'transactions'],
    'updateType': 'background',
    'lastSuccessfulTransactionsUpdate': '2026-12-07T05:00:00.000Z',
    'lastFailedTransactionsUpdate': '2026-12-06T05:00:00.000Z',
  };
  final action = switch (classification) {
    'LOAN_AVAILABLE' => 'SELECT_LOAN',
    'LOAN_NOT_RETURNED' => 'CONTACT_PROVIDER',
    'LOAN_FILTERED' => 'REVIEW_FILTERED_ACCOUNTS',
    'NO_ACCOUNTS' || 'CONNECTION_NEEDS_REPAIR' => 'REPAIR_CONNECTION',
    'CONNECTION_ERROR' || 'DIAGNOSTICS_INCOMPLETE' => 'RETRY_DIAGNOSTIC',
    _ => throw ArgumentError.value(classification),
  };
  switch (classification) {
    case 'LOAN_NOT_RETURNED':
      accounts['totalCount'] = 1;
      accounts['loanCount'] = 0;
      accounts['supportedCount'] = 1;
      accounts['supportedLoanCount'] = 0;
      (accounts['groups'] as List).removeLast();
    case 'LOAN_FILTERED':
      accounts['supportedCount'] = 1;
      accounts['supportedLoanCount'] = 0;
      (accounts['groups'] as List).last['supportStatus'] =
          'BALANCE_UNAVAILABLE';
    case 'NO_ACCOUNTS':
      accounts['totalCount'] = 0;
      accounts['loanCount'] = 0;
      accounts['supportedCount'] = 0;
      accounts['supportedLoanCount'] = 0;
      accounts['groups'] = <Map<String, dynamic>>[];
    case 'CONNECTION_NEEDS_REPAIR':
      item['errorCode'] = 'ITEM_LOGIN_REQUIRED';
    case 'CONNECTION_ERROR':
      item['errorCode'] = 'INSTITUTION_DOWN';
    case 'DIAGNOSTICS_INCOMPLETE':
      item['status'] = 'error';
      item['requestErrorCode'] = 'PROVIDER_UNAVAILABLE';
      item['products'] = <String>[];
      item['consentedProducts'] = <String>[];
      item['consentedDataScopes'] = <String>[];
      item['updateType'] = null;
      item['lastSuccessfulTransactionsUpdate'] = null;
      item['lastFailedTransactionsUpdate'] = null;
  }
  return {
    'version': 1,
    'connectionId': connectionId,
    'accounts': accounts,
    'item': item,
    'classification': classification,
    'nextAction': action,
  };
}
