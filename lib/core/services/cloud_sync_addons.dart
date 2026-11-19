part of 'legacy_shops_protocol.dart';

/// What the server answers to an add-on order.
class AddonOrderResult {
  const AddonOrderResult({
    required this.status,
    this.amount = 0,
    this.collectUrl,
    this.externalId,
    this.paymentId,
  });

  /// `paid` (activated now, e.g. nothing to pay) or `pending` (waiting for Whish or an admin).
  final String status;
  final num amount;
  final String? collectUrl, externalId, paymentId;
}

/// Add-ons for the linked shop: the catalog, what the shop has running, and
/// placing an order (the server prices it and creates the payment).
extension CloudSyncAddons on LegacyShopsProtocol {
  /// The add-ons on sale, cheapest category order first.
  Future<List<AddonOption>> fetchAddonCatalog() async {
    final token = await _getValidToken();
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'addons'},
      ],
      'where': LegacyShopsProtocol._whereEquals('isActive', true),
    }, token: token);
    final list = [
      for (final d in docs)
        AddonOption.fromMap(
          (d['name'] as String).split('/').last,
          decodeFirestoreFields(d['fields'] as Map<String, dynamic>?),
        ),
    ];
    list.sort((a, b) {
      final byOrder = a.order.compareTo(b.order);
      return byOrder != 0 ? byOrder : a.name.compareTo(b.name);
    });
    return list;
  }

  /// The shop's plan-with-add-ons copy, or null when it has none or cannot be read.
  Future<EntitlementsCopy?> fetchEntitlementsCopy(String shopId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return null;
      final res = await _get(
        Uri.parse(
          '${LegacyShopsProtocol._firestoreBase}/shopEntitlements/$shopId',
        ),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (res.statusCode != 200) return null;
      final fields =
          (jsonDecode(res.body) as Map<String, dynamic>)['fields']
              as Map<String, dynamic>?;
      return EntitlementsCopy.fromMap(decodeFirestoreFields(fields));
    } catch (_) {
      return null; // unreadable: the plain plan applies
    }
  }

  /// items: [{addonId, units, renew?}]; cycle 'monthly'|'yearly'; method 'cash'|'whish'.
  Future<AddonOrderResult> createAddonOrder({
    required String shopId,
    required List<Map<String, dynamic>> items,
    required String cycle,
    required String method,
    String? discountCodeId,
    BillingQuote? quote,
  }) async {
    final canonicalItems =
        items.map((item) => Map<String, dynamic>.from(item)).toList()
          ..sort((a, b) => '${a['addonId']}'.compareTo('${b['addonId']}'));
    final intent = <String, dynamic>{
      'shopId': shopId,
      ...?quote?.preconditions,
      'items': canonicalItems,
      'cycle': cycle,
      'method': method,
      if (discountCodeId != null) 'discountCodeId': discountCodeId,
    };
    final attempt = await _billingAttempt('addon', intent);
    final result = await _submitBilling(
      'createAddonOrder',
      attempt.key,
      attempt.requestId,
      attempt.payload,
    );
    await _billingAnswer(attempt.key, attempt.requestId, result);
    if (result['status'] != 'paid' && result['status'] != 'pending') {
      throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }
    return AddonOrderResult(
      status: result['status'] as String? ?? 'pending',
      amount: result['amount'] as num? ?? 0,
      collectUrl: result['collectUrl'] as String?,
      externalId: result['externalId'] as String?,
      paymentId: result['paymentId'] as String?,
    );
  }
}

/// What the Add-ons dialog needs from the cloud; a seam so the dialog can be tested.
abstract class AddonsApi {
  Future<List<AddonOption>> catalog();
  Future<AddonOrderResult> order({
    required String shopId,
    required List<Map<String, dynamic>> items,
    required String cycle,
    required String method,
    String? discountCodeId,
    BillingQuote? quote,
  });

  /// 'paid', 'pending' or a failure status.
  Future<String> verify(String externalId);

  /// A discount code by its text; code is null when it does not exist.
  Future<({DiscountCode? code, String? error})> discount(String text);
}

class CloudAddonsApi implements AddonsApi {
  CloudAddonsApi(this._service);
  final LegacyShopsProtocol _service;

  @override
  Future<List<AddonOption>> catalog() => _service.fetchAddonCatalog();

  @override
  Future<AddonOrderResult> order({
    required String shopId,
    required List<Map<String, dynamic>> items,
    required String cycle,
    required String method,
    String? discountCodeId,
    BillingQuote? quote,
  }) => _service.createAddonOrder(
    shopId: shopId,
    items: items,
    cycle: cycle,
    method: method,
    discountCodeId: discountCodeId,
    quote: quote,
  );

  @override
  Future<String> verify(String externalId) =>
      _service.verifyShopPlanPayment(externalId);

  @override
  Future<({DiscountCode? code, String? error})> discount(String text) async {
    final r = await _service.fetchGlobalDiscountCode(text);
    return (code: r.code, error: r.error);
  }
}
