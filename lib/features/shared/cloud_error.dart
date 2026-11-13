import 'package:cave_restaurants/core/l10n/app_localizations.dart';

/// Turns an error from talking to Cave (a CloudSyncService message or an
/// exception) into a sentence in the owner's language. Known cases - no
/// internet, signed out, a pending payment, wrong password... - get their
/// own translated text; anything unexpected falls back to a short generic
/// message instead of a raw technical one.
String cloudErrorText(AppLocalizations t, Object? error) {
  if (error == null) return t.tr('errGeneric');
  final raw = '$error'.replaceFirst('Exception: ', '').trim();
  bool has(String s) => raw.contains(s);
  if (raw.startsWith('MISSING_CURRENCY:')) {
    return t
        .tr('syncMissingCurrency')
        .replaceAll('{codes}', raw.substring('MISSING_CURRENCY:'.length));
  }

  final key = switch (raw) {
    _ when has('RETURN_BACKEND_REQUIRED') => 'returnBackendRequired',
    _ when has('SYNC_INCOMPLETE') => 'syncIncompleteBody',
    _ when has('CLOUD_RESOURCE_LIMIT') => 'syncResourceLimit',
    _
        when has('NETWORK_UNAVAILABLE') ||
            has('SocketException') ||
            has('TimeoutException') ||
            has('Failed host lookup') ||
            has('Connection') && has('refused') =>
      'errNoInternet',
    _ when has('CLOUD_ORDER_LIMIT') => 'cloudOrderLimitWarning',
    _
        when has('PURCHASE_') &&
            (has('RECONCILIATION_REQUIRED') || has('CONFLICT')) =>
      'purchaseReconciliation',
    _
        when has('BILLING_UPGRADE_REQUIRED') ||
            has('PURCHASE_UPGRADE_REQUIRED') =>
      'billingUpgradeRequired',
    _ when has('PRODUCT_RECONCILIATION_REQUIRED') =>
      'syncProductReconciliation',
    _
        when has('PAYMENT_QUOTE_RECONCILIATION_REQUIRED') ||
            has('CASH_QUOTE_RECONCILIATION_REQUIRED') =>
      'billingQuoteChanged',
    _
        when has('PAYMENT_CREATION_UNCERTAIN') ||
            has('PAYMENT_CREATION_PENDING') ||
            has('ENTITLEMENT_REFRESH_PENDING') ||
            has('CASH_REQUEST_RECONCILIATION_REQUIRED') =>
      'paymentCreationUncertain',
    _
        when has('CURRENCY_PRECISION_RECONCILIATION_REQUIRED') ||
            has('CURRENCY_RECONCILIATION_REQUIRED') =>
      'syncCurrencyReconciliation',
    _ when has('STOCK_POLICY_RECONCILIATION_REQUIRED') =>
      'syncStockReconciliation',
    _ when has('RETURNED_SALE_IMMUTABLE') => 'returnPaymentReview',
    _
        when has('STOCK_RECONCILIATION_REQUIRED') ||
            has('BRANCH_RECONCILIATION_REQUIRED') =>
      'syncStockReconciliation',
    _
        when has('ORDER_ACTOR_RECONCILIATION_REQUIRED') ||
            has('ORDER_RECONCILIATION_REQUIRED') ||
            has('ORDER_PAYMENT_CONFLICT') ||
            has('ORDER_DELETED_RECONCILIATION_REQUIRED') =>
      'syncOrderReconciliation',
    _ when has('PENDING_PAYMENT') => 'subPendingBlocks',
    _ when has('TRIAL_USED') => 'subTrialUsed',
    _ when has('CASH_REQUEST_DENIED') => 'subCashDenied',
    _ when has('PLAN_LACKS_SYNC') => 'errPlanLacksSync',
    _ when has('PERMISSION_DENIED') || has('permission-denied') =>
      'subNotAllowed',
    _
        when has('sign in first') ||
            has('Not signed in') ||
            has('Session expired') ||
            has('sign in again') =>
      'errSignInAgain',
    _
        when has('No linked shop') ||
            has('No shop linked') ||
            raw == 'Not linked.' =>
      'errNoShop',
    _ when has('No account found') => 'errAuthNoAccount',
    _ when has('Incorrect email or password') => 'errAuthWrong',
    _ when has('email address is not valid') => 'errAuthEmail',
    _ when has('account has been disabled') => 'errAuthDisabled',
    _ when has('Too many failed attempts') => 'errAuthTooMany',
    _ when has('at least 6 characters') => 'errAuthWeak',
    _ when has('could not be uploaded') => 'errUpload',
    _ when has('Could not save the shop') => 'errSaveShop',
    _ when has('Could not save your account') => 'errSaveAccount',
    _ when has('Could not load') || has('Failed to fetch') => 'errLoad',
    _ when has('shop could not be created') => 'errCreateShop',
    _
        when has('Firestore query failed') ||
            RegExp(r'\b5\d\d\b').hasMatch(raw) ||
            has('HTTP ') =>
      'errServer',
    _ => null,
  };
  if (key != null) return t.tr(key);
  // A short, readable message from the server (e.g. a function's own
  // explanation) is still better than nothing; long technical text isn't.
  return raw.length <= 120 && !raw.contains('{') ? raw : t.tr('errGeneric');
}
