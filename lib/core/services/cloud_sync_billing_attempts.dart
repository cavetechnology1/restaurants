part of 'legacy_shops_protocol.dart';

/// The displayed quote is an immutable precondition, never pricing authority.
class BillingQuote {
  BillingQuote.from({
    required num amount,
    required this.currency,
    DiscountCode? discount,
    String? planId,
  }) {
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
        !amount.isFinite ||
        amount < 0) {
      throw ArgumentError('Invalid billing quote');
    }
    final p = precision(currency);
    originalAmount = p.round(amount.toDouble());
    var reduction = 0.0;
    if (discount != null &&
        discount.invalidReason(planId: planId) == null &&
        originalAmount >= discount.minAmount) {
      reduction =
          discount.type == 'percentage'
              ? p.percentage(originalAmount, discount.value.toDouble())
              : discount.value.toDouble();
      if (discount.type == 'percentage' && discount.maxDiscountAmount != null) {
        reduction = reduction.clamp(0, discount.maxDiscountAmount!.toDouble());
      }
    }
    discountAmount = p.round(reduction.clamp(0, originalAmount));
    total = p.value(p.units(originalAmount) - p.units(discountAmount));
  }
  final String currency;
  late final double originalAmount, discountAmount, total;
  static MoneyPrecision precision(String code) => MoneyPrecision(
    const ['LBP', 'SYP', 'JPY', 'KRW', 'VND', 'CLP'].contains(code)
        ? 0
        : const ['JOD', 'KWD', 'BHD', 'OMR', 'TND', 'IQD'].contains(code)
        ? 3
        : 2,
  );
  Map<String, dynamic> get preconditions => {
    'expectedAmount': total,
    'expectedCurrency': currency,
    'expectedOriginalAmount': originalAmount,
    'expectedDiscountAmount': discountAmount,
  };
}

extension CloudBillingAttempts on LegacyShopsProtocol {
  Future<void> _billingActor(String actor, String shop) async {
    if (await cachedCloudActorForIntent() != actor ||
        await getLinkedShopId() != shop) {
      throw StateError('ACCOUNT_CHANGED');
    }
  }

  Future<void> _billingCapability(String actor, String shop) async {
    await _billingActor(actor, shop);
    final capacity = await _callFunction('getShopCapacity', {'shopId': shop});
    await _billingActor(actor, shop);
    final protocols = capacity['supportedBillingProtocols'];
    if (protocols is! List || !protocols.contains('idempotent-billing-v1')) {
      throw StateError('BILLING_UPGRADE_REQUIRED');
    }
  }

  Future<Map<String, dynamic>> _submitBilling(
    String function,
    String key,
    String requestId,
    Map<String, dynamic> payload,
  ) async {
    final actor = payload['expectedActorUid'] as String;
    final shop = payload['shopId'] as String;
    await _billingActor(actor, shop);
    var firstSubmission = false;
    await _db.db.transaction((tx) async {
      final rows = await tx.query(
        'app_settings',
        where: 'key=?',
        whereArgs: [key],
      );
      if (rows.isEmpty) throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
      final saved = Map<String, dynamic>.from(
        jsonDecode(rows.single['value'] as String) as Map,
      );
      if (saved['requestId'] != requestId) {
        throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
      }
      firstSubmission = saved['submitted'] != true;
      saved['submitted'] = true;
      await tx.update(
        'app_settings',
        {'value': jsonEncode(saved)},
        where: 'key=?',
        whereArgs: [key],
      );
    });
    await _billingActor(actor, shop);
    try {
      final result = await _callFunction(function, {
        ...payload,
        'requestId': requestId,
      });
      await _billingActor(actor, shop);
      return result;
    } on CloudCallableException catch (error) {
      await _billingActor(actor, shop);
      if (firstSubmission &&
          (error.message == 'CASH_QUOTE_RECONCILIATION_REQUIRED' ||
              error.message == 'PAYMENT_QUOTE_RECONCILIATION_REQUIRED') &&
          error.details['noEffects'] == true &&
          error.details['requestNotCreated'] == true) {
        await _retireBillingAttempt(key, requestId);
      }
      rethrow;
    }
  }

  Future<void> _retireBillingAttempt(String key, String requestId) async {
    await _db.db.transaction((tx) async {
      final rows = await tx.query(
        'app_settings',
        where: 'key=?',
        whereArgs: [key],
      );
      if (rows.isNotEmpty &&
          (jsonDecode(rows.single['value'] as String) as Map)['requestId'] ==
              requestId) {
        await tx.delete('app_settings', where: 'key=?', whereArgs: [key]);
      }
    });
  }

  Future<({String key, String requestId, Map<String, dynamic> payload})>
  _billingAttempt(
    String kind,
    Map<String, dynamic> intent, {
    Map<String, dynamic>? request,
    String? preferredRequestId,
  }) async {
    final actor = await cachedCloudActorForIntent();
    if (actor == null) throw Exception('Please sign in first.');
    final shop = intent['shopId'];
    if (shop is! String || shop.isEmpty) {
      throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }
    await _billingCapability(actor, shop);
    final suppliedActor = (request ?? intent)['expectedActorUid'];
    if (suppliedActor != null && suppliedActor != actor) {
      throw StateError('ACCOUNT_CHANGED');
    }
    final payload = {...(request ?? intent), 'expectedActorUid': actor};
    final code = payload['expectedCurrency'];
    if (code is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(code)) {
      throw StateError('BILLING_QUOTE_REQUIRED');
    }
    for (final name in [
      'expectedAmount',
      'expectedOriginalAmount',
      'expectedDiscountAmount',
    ]) {
      final n = payload[name];
      if (n is! num ||
          !n.isFinite ||
          n < 0 ||
          BillingQuote.precision(code).round(n.toDouble()) != n) {
        throw StateError('BILLING_QUOTE_REQUIRED');
      }
    }
    dynamic ordered(dynamic value) {
      if (value is List) return value.map(ordered).toList();
      if (value is Map) {
        final keys = value.keys.map((k) => '$k').toList()..sort();
        return {for (final key in keys) key: ordered(value[key])};
      }
      return value;
    }

    final fingerprint = const Uuid().v5(
      '6ba7b811-9dad-11d1-80b4-00c04fd430c8',
      '$kind:${jsonEncode(ordered(intent))}',
    );
    final key = 'billing_attempt_$fingerprint';
    await _billingActor(actor, shop);
    final attempt = await _db.db.transaction((tx) async {
      final rows = await tx.query(
        'app_settings',
        where: 'key=?',
        whereArgs: [key],
      );
      if (rows.isNotEmpty) {
        final saved = jsonDecode(rows.single['value'] as String) as Map;
        if (saved['actorUid'] != actor) throw StateError('ACCOUNT_CHANGED');
        final id = saved['requestId'], body = saved['payload'];
        if (saved['kind'] != kind ||
            saved['shopId'] != shop ||
            id is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{8,100}$').hasMatch(id) ||
            body is! Map ||
            body['expectedActorUid'] != actor ||
            body['shopId'] != shop ||
            body['expectedAmount'] == null ||
            body['expectedOriginalAmount'] == null ||
            body['expectedDiscountAmount'] == null) {
          throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
        }
        return (
          key: key,
          requestId: id,
          payload: Map<String, dynamic>.from(body),
        );
      }
      final unresolved = await tx.query(
        'app_settings',
        where: "key LIKE 'billing_attempt_%'",
      );
      for (final row in unresolved) {
        final saved = jsonDecode(row['value'] as String) as Map;
        if (saved['shopId'] == shop) {
          throw StateError('PAYMENT_CREATION_PENDING');
        }
      }
      final id = preferredRequestId ?? 'pos_bill_${const Uuid().v4()}';
      if (!RegExp(r'^[A-Za-z0-9_-]{8,100}$').hasMatch(id)) {
        throw StateError('INVALID_PURCHASE_REQUEST');
      }
      await tx.insert('app_settings', {
        'key': key,
        'value': jsonEncode({
          'requestId': id,
          'kind': kind,
          'shopId': shop,
          'actorUid': actor,
          'status': 'pending',
          'submitted': false,
          'payload': payload,
        }),
      });
      return (key: key, requestId: id, payload: payload);
    });
    await _billingActor(actor, shop);
    return attempt;
  }

  void _validateBillingReceipt(
    Map saved,
    String requestId,
    Map<String, dynamic> result,
  ) {
    final body = saved['payload'] as Map;
    final kind = saved['kind'];
    bool text(dynamic value) => value is String && value.isNotEmpty;
    void require(bool value) {
      if (!value) throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }

    require(
      result['requestId'] == requestId &&
          result['shopId'] == saved['shopId'] &&
          result['userId'] == saved['actorUid'] &&
          text(result['paymentId']) &&
          result['id'] == result['paymentId'],
    );
    if (saved['paymentId'] != null) {
      require(result['paymentId'] == saved['paymentId']);
    }
    if (saved['externalId'] != null) {
      require(result['externalId'] == saved['externalId']);
    }
    require(kind == 'cash-plan' || result['success'] == true);
    require(result['planId'] == (kind == 'addon' ? null : body['planId']));
    for (final pair in [
      ('amount', 'expectedAmount'),
      ('originalAmount', 'expectedOriginalAmount'),
      ('discountAmount', 'expectedDiscountAmount'),
    ]) {
      final actual = result[pair.$1], expected = body[pair.$2];
      require(
        actual is num && actual.isFinite && actual >= 0 && actual == expected,
      );
    }
    require(result['currency'] == body['expectedCurrency']);
    final discountId =
        body['discountCodeId'] ??
        (body['discountData'] is Map
            ? (body['discountData'] as Map)['discountCodeId']
            : null);
    require(
      result.containsKey('discountCodeId') &&
          result['discountCodeId'] == discountId,
    );
    final amount = body['expectedAmount'] as num;
    final method =
        kind == 'free-plan' || amount == 0
            ? 'free'
            : kind == 'addon'
            ? body['method']
            : kind == 'cash-plan'
            ? 'cash'
            : 'whish';
    require(result['method'] == method);
    final status = result['status'];
    require(
      const [
        'pending',
        'paid',
        'rejected',
        'review_required',
        'cancelled',
      ].contains(status),
    );
    if (kind == 'free-plan') require(status == 'paid' && amount == 0);
    if (method == 'free') require(status == 'paid');
    if (status == 'paid' && kind != 'addon') {
      require(text(result['subscriptionId']));
    }
    if (kind == 'addon') {
      require(result['cycle'] == body['cycle']);
      final wanted = body['items'], lines = result['addonItems'];
      require(wanted is List && lines is List && wanted.length == lines.length);
      final seen = <String>{};
      for (final line in lines as List) {
        require(
          line is Map &&
              text(line['addonId']) &&
              seen.add(line['addonId'] as String),
        );
        final matches =
            (wanted as List)
                .where((item) => item['addonId'] == line['addonId'])
                .toList();
        require(
          matches.length == 1 &&
              line['units'] == matches.single['units'] &&
              line['renew'] == (matches.single['renew'] == true) &&
              line['cycle'] == body['cycle'],
        );
      }
    }
    if (method == 'whish' && status == 'pending') {
      final url = result['collectUrl'];
      final uri = url is String ? Uri.tryParse(url) : null;
      require(
        uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            text(result['externalId']),
      );
    }
  }

  Future<void> _billingAnswer(
    String key,
    String requestId,
    Map<String, dynamic> result,
  ) async {
    final rows = await _db.db.query(
      'app_settings',
      where: 'key=?',
      whereArgs: [key],
    );
    if (rows.isEmpty) throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    final saved = Map<String, dynamic>.from(
      jsonDecode(rows.single['value'] as String) as Map,
    );
    if (saved['requestId'] != requestId) {
      throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }
    await _billingActor(saved['actorUid'] as String, saved['shopId'] as String);
    _validateBillingReceipt(saved, requestId, result);
    await _db.db.transaction((tx) async {
      if (const ['paid', 'rejected', 'cancelled'].contains(result['status'])) {
        final deleted = await tx.delete(
          'app_settings',
          where: 'key=? AND value=?',
          whereArgs: [key, rows.single['value']],
        );
        if (deleted != 1) throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
      } else {
        saved.addAll({
          'status': result['status'],
          'paymentId': result['paymentId'],
          if (result['externalId'] != null) 'externalId': result['externalId'],
        });
        final changed = await tx.update(
          'app_settings',
          {'value': jsonEncode(saved)},
          where: 'key=? AND value=?',
          whereArgs: [key, rows.single['value']],
        );
        if (changed != 1) throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
      }
    });
    await _billingActor(saved['actorUid'] as String, saved['shopId'] as String);
  }

  Future<void> _finishBillingExternal(String externalId) async {
    final rows = await _db.db.query(
      'app_settings',
      where: "key LIKE 'billing_attempt_%'",
    );
    for (final row in rows) {
      final saved = jsonDecode(row['value'] as String) as Map;
      if (saved['externalId'] != externalId &&
          saved['paymentId'] != externalId) {
        continue;
      }
      final actor = saved['actorUid'] as String,
          shop = saved['shopId'] as String;
      await _billingCapability(actor, shop);
      final function = switch (saved['kind']) {
        'addon' => 'createAddonOrder',
        'shop-plan' => 'createWhishPayment',
        'cash-plan' => 'createSubscriptionCashRequest',
        'free-plan' => 'activateFreePlan',
        _ => throw StateError('PAYMENT_RECONCILIATION_REQUIRED'),
      };
      final id = saved['requestId'] as String;
      final result = await _submitBilling(
        function,
        row['key'] as String,
        id,
        Map<String, dynamic>.from(saved['payload'] as Map),
      );
      await _billingAnswer(row['key'] as String, id, result);
      if (result['status'] != 'paid' &&
          result['status'] != 'cancelled' &&
          result['status'] != 'rejected') {
        throw StateError('PAYMENT_CREATION_PENDING');
      }
    }
  }
}
