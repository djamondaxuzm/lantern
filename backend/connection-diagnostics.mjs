import {BankError, normalizedAccounts} from './plaid.mjs';

// Support metadata only. Never expose account identities, values, raw provider
// errors, or credentials through this endpoint. Unknown labels are not echoed.
const types = new Set(['depository', 'credit', 'loan', 'investment', 'brokerage', 'payroll', 'other']);
const subtypes = new Set([
  'checking', 'savings', 'credit card', 'auto', 'business', 'commercial',
  'commercial line of credit', 'construction', 'consumer', 'home equity',
  'home equity loan', 'loan', 'mortgage', 'overdraft', 'line of credit', 'student',
  'other', 'cash management', 'hsa', 'cd', 'money market', 'paypal', 'prepaid',
  'ebt', 'limited purpose checking', 'brokerage', '401a', '401k', '403B',
  '457b', '529', 'ira', 'roth', 'roth 401k', 'pension', 'retirement', 'trust',
]);
const products = new Set([
  'assets', 'auth', 'balance', 'balance_plus', 'identity', 'identity_match',
  'investments', 'investments_auth', 'liabilities', 'transactions', 'signal',
  'statements', 'transfer', 'income', 'income_verification', 'recurring_transactions',
  'transactions_refresh', 'payment_initiation', 'employment', 'layer',
  'protect_linked_bank', 'protect_transactions', 'cra_base_report',
  'cra_income_insights', 'cra_cashflow_insights', 'cra_lend_score',
  'cra_partner_insights', 'cra_network_insights', 'cra_home_lending_voa',
]);
const scopes = new Set([
  'account_balance_info', 'contact_info', 'account_routing_number', 'transactions',
  'credit_loan_info', 'investments', 'payroll_info', 'income_verification_paystubs_info',
  'income_verification_w2s_info', 'income_verification_bank_statements',
  'income_verification_employment_info', 'bank_statements', 'risk_info',
  'network_insights_lite', 'fraud_info',
]);
const errorCodes = new Set([
  'ITEM_LOGIN_REQUIRED', 'PENDING_EXPIRATION', 'INVALID_CREDENTIALS',
  'INVALID_ACCESS_TOKEN', 'ITEM_NOT_FOUND', 'ACCESS_NOT_GRANTED',
  'USER_PERMISSION_REVOKED', 'ITEM_LOCKED', 'ITEM_NOT_SUPPORTED',
  'INSTITUTION_DOWN', 'INSTITUTION_NOT_RESPONDING', 'INSTITUTION_NOT_AVAILABLE',
  'INSTITUTION_NO_LONGER_SUPPORTED', 'RATE_LIMIT_EXCEEDED', 'PRODUCT_NOT_READY',
  'PRODUCTS_NOT_SUPPORTED', 'ADDITIONAL_CONSENT_REQUIRED', 'NO_ACCOUNTS',
  'NO_LIABILITY_ACCOUNTS', 'NO_AUTH_ACCOUNTS', 'INTERNAL_SERVER_ERROR',
  'API_ERROR', 'INVALID_BANK_DATA', 'PROVIDER_ERROR', 'PROVIDER_UNAVAILABLE',
]);
const repairCodes = new Set([
  'ITEM_LOGIN_REQUIRED', 'PENDING_EXPIRATION', 'INVALID_ACCESS_TOKEN',
  'ITEM_NOT_FOUND', 'ACCESS_NOT_GRANTED', 'USER_PERMISSION_REVOKED',
  'ADDITIONAL_CONSENT_REQUIRED',
]);
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const code = value => typeof value === 'string' && errorCodes.has(value) ? value : 'PROVIDER_ERROR';
const failure = error => error instanceof BankError ? code(error.code) : 'PROVIDER_UNAVAILABLE';
const list = (value, allowed) => Array.isArray(value) && value.length <= 64
  ? [...new Set(value.filter(entry => typeof entry === 'string' && allowed.has(entry)))].sort() : [];
const invalid = () => new BankError('INVALID_BANK_DATA', 'Provider diagnostics were incomplete.');

function timestamp(value) {
  if (typeof value !== 'string' || value.length > 40 ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)) return null;
  // Date.parse accepts impossible calendar dates; reject those before parsing.
  const day = new Date(value.slice(0, 10) + 'T00:00:00Z');
  if (!Number.isFinite(day.getTime()) || day.toISOString().slice(0, 10) !== value.slice(0, 10) ||
      Number(value.slice(11, 13)) > 23 || Number(value.slice(14, 16)) > 59 ||
      Number(value.slice(17, 19)) > 59) return null;
  const time = Date.parse(value);
  return Number.isFinite(time) ? new Date(time).toISOString() : null;
}

function accountSummary(data) {
  if (!record(data) || !Array.isArray(data.accounts) || data.accounts.length > 250 ||
      data.accounts.some(account => !record(account))) throw invalid();
  // Use the actual import rules, including identifier/monetary validation.
  // Only the resulting counts escape; normalizer warnings contain names.
  const normalized = normalizedAccounts(data.accounts, 'Bank', null).accounts;
  const accepted = new Set(normalized.map(account => account.id));
  const grouped = new Map();
  for (const account of data.accounts) {
    const type = types.has(account.type) ? account.type : 'unknown';
    const subtype = subtypes.has(account.subtype) ? account.subtype : 'unknown';
    const currency = typeof account.balances?.iso_currency_code === 'string' &&
      /^[A-Z]{3}$/.test(account.balances.iso_currency_code) ? account.balances.iso_currency_code : 'unknown';
    const supportedType = account.type === 'loan' ||
      (account.type === 'credit' && account.subtype === 'credit card') ||
      (account.type === 'depository' && ['checking', 'savings'].includes(account.subtype));
    const supportStatus = accepted.has(account.account_id) ? 'SUPPORTED'
      : !supportedType ? 'UNSUPPORTED_TYPE'
      : currency !== 'USD' ? 'UNSUPPORTED_CURRENCY' : 'BALANCE_UNAVAILABLE';
    const key = JSON.stringify([type, subtype, currency, supportStatus]);
    if (!grouped.has(key)) grouped.set(key, {type, subtype, currency, supportStatus, count: 0});
    grouped.get(key).count++;
  }
  return {
    totalCount: data.accounts.length,
    loanCount: data.accounts.filter(account => account.type === 'loan').length,
    supportedCount: normalized.length,
    supportedLoanCount: normalized.filter(account => account.kind === 'liability').length,
    groups: [...grouped.values()].sort((a, b) =>
      JSON.stringify([a.type, a.subtype, a.currency, a.supportStatus]).localeCompare(
        JSON.stringify([b.type, b.subtype, b.currency, b.supportStatus]))),
  };
}

/** Read existing connection metadata. Does not create Items, add products, or save state. */
export async function diagnoseConnection(plaid, item) {
  if (!record(item) || typeof item.accessToken !== 'string' || !item.accessToken.length ||
      item.accessToken.length > 2048 || /[\x00-\x1f\x7f]/.test(item.accessToken)) {
    throw new BankError('INVALID_REQUEST', 'Invalid bank connection.', 400);
  }
  const secrets = [item.accessToken, plaid.secret, plaid.clientId]
    .filter(value => typeof value === 'string' && value.length);
  const supportId = value => typeof value === 'string' &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value) &&
    !/^(?:access|public|link|processor)-(?:sandbox|production|development)-/i.test(value) &&
    !secrets.some(secret => value.includes(secret)) ? value : null;
  const request = endpoint => Promise.resolve().then(() =>
    plaid.call(endpoint, {access_token: item.accessToken}));
  const [accountsResult, itemResult] = await Promise.allSettled([
    request('/accounts/get'), request('/item/get'),
  ]);
  const accounts = {status: 'error', errorCode: null, requestId: null,
    totalCount: null, loanCount: null, supportedCount: null, supportedLoanCount: null, groups: []};
  const metadata = {status: 'error', requestErrorCode: null, errorCode: null,
    requestId: null, itemId: null, institutionId: supportId(item.identity?.institutionId),
    products: [], consentedProducts: [], consentedDataScopes: [], updateType: null,
    lastSuccessfulTransactionsUpdate: null, lastFailedTransactionsUpdate: null};
  let accountItem = null;
  if (accountsResult.status === 'fulfilled') {
    const data = accountsResult.value;
    accounts.requestId = supportId(data?.request_id);
    accountItem = record(data?.item) ? data.item : null;
    metadata.itemId = supportId(accountItem?.item_id);
    metadata.institutionId = supportId(accountItem?.institution_id) ?? metadata.institutionId;
    try { Object.assign(accounts, accountSummary(data), {status: 'ok'}); }
    catch (error) { accounts.errorCode = failure(error); }
  } else accounts.errorCode = failure(accountsResult.reason);
  if (itemResult.status === 'fulfilled') {
    const data = itemResult.value, providerItem = data?.item;
    metadata.requestId = supportId(data?.request_id);
    try {
      if (!record(providerItem) || !supportId(providerItem.item_id) ||
          !Object.hasOwn(providerItem, 'error') ||
          !(providerItem.error === null || record(providerItem.error))) throw invalid();
      const itemId = supportId(providerItem.item_id);
      const institutionId = supportId(providerItem.institution_id);
      if ((metadata.itemId && metadata.itemId !== itemId) ||
          (institutionId && supportId(accountItem?.institution_id) &&
            institutionId !== supportId(accountItem.institution_id))) throw invalid();
      Object.assign(metadata, {
        status: 'ok', itemId, institutionId: institutionId ?? metadata.institutionId,
        errorCode: providerItem.error === null ? null : code(providerItem.error.error_code),
        products: list(providerItem.products, products),
        consentedProducts: list(providerItem.consented_products, products),
        consentedDataScopes: list(providerItem.consented_data_scopes, scopes),
        updateType: ['background', 'user_present_required'].includes(providerItem.update_type)
          ? providerItem.update_type : null,
        lastSuccessfulTransactionsUpdate: timestamp(data.status?.transactions?.last_successful_update),
        lastFailedTransactionsUpdate: timestamp(data.status?.transactions?.last_failed_update),
      });
    } catch (error) { metadata.requestErrorCode = failure(error); }
  } else metadata.requestErrorCode = failure(itemResult.reason);

  let classification, nextAction;
  if (accounts.status !== 'ok' || metadata.status !== 'ok') {
    classification = 'DIAGNOSTICS_INCOMPLETE'; nextAction = 'RETRY_DIAGNOSTIC';
  } else if (metadata.errorCode) {
    classification = repairCodes.has(metadata.errorCode) ? 'CONNECTION_NEEDS_REPAIR' : 'CONNECTION_ERROR';
    nextAction = repairCodes.has(metadata.errorCode) ? 'REPAIR_CONNECTION' : 'RETRY_DIAGNOSTIC';
  } else if (metadata.lastFailedTransactionsUpdate &&
      (!metadata.lastSuccessfulTransactionsUpdate ||
        metadata.lastFailedTransactionsUpdate > metadata.lastSuccessfulTransactionsUpdate)) {
    classification = 'CONNECTION_ERROR'; nextAction = 'RETRY_DIAGNOSTIC';
  } else if (accounts.supportedLoanCount > 0) {
    classification = 'LOAN_AVAILABLE'; nextAction = 'SELECT_LOAN';
  } else if (accounts.loanCount > 0) {
    classification = 'LOAN_FILTERED'; nextAction = 'REVIEW_FILTERED_ACCOUNTS';
  } else if (accounts.totalCount === 0) {
    classification = 'NO_ACCOUNTS'; nextAction = 'REPAIR_CONNECTION';
  } else {
    // Neither consent/product metadata nor a healthy savings account proves
    // auto-loan eligibility. This means absent from the response, not unsupported.
    classification = 'LOAN_NOT_RETURNED'; nextAction = 'CONTACT_PROVIDER';
  }
  return {version: 1, accounts, item: metadata, classification, nextAction};
}
