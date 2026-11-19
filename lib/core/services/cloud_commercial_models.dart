import 'dart:convert';
import 'cloud_commercial_status.dart';
import 'cloud_plan_journey.dart';

Never commercialBad() =>
    throw const FormatException('Invalid Cloud commercial contract');
const commercialReserved = {
  '__proto__',
  'prototype',
  'constructor',
  'toString',
  'valueOf',
  'hasOwnProperty',
};
String commercialId(Object? v, {bool actor = false}) {
  if (v is! String ||
      !(actor
              ? RegExp(r'^[A-Za-z0-9:_-]{1,128}$')
              : RegExp(r'^[A-Za-z0-9_-]{1,80}$'))
          .hasMatch(v) ||
      commercialReserved.contains(v)) {
    commercialBad();
  }
  return v;
}

Map<String, Object?> commercialMap(Object? v, String keys) {
  if (v is! Map ||
      v.keys.any((k) => k is! String) ||
      (v.keys.cast<String>().toList()..sort()).join(',') != keys) {
    commercialBad();
  }
  return Map<String, Object?>.from(v);
}

int commercialInt(Object? v, [int min = 0, int max = 9007199254740991]) {
  if (v is! int || v < min || v > max) commercialBad();
  return v;
}

DateTime commercialDate(Object? v) => DateTime.fromMillisecondsSinceEpoch(
  commercialInt(v, 0, 8640000000000000),
  isUtc: true,
);
String commercialText(Object? v, [int max = 120]) {
  if (v is! String ||
      v.isEmpty ||
      v.trim() != v ||
      v.length > max ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(v)) {
    commercialBad();
  }
  return v;
}

bool commercialBool(Object? v) {
  if (v is! bool) commercialBad();
  return v;
}

bool commercialSame(Object? a, Object? b) =>
    jsonEncode(commercialCanonical(a)) == jsonEncode(commercialCanonical(b));
Object? commercialCanonical(Object? v) =>
    v is Map
        ? {
          for (final k in (v.keys.cast<String>().toList()..sort()))
            k: commercialCanonical(v[k]),
        }
        : v is List
        ? v.map(commercialCanonical).toList()
        : v;
Map<String, Object?> commercialCopy(Map<String, Object?> value) {
  Object? freeze(Object? v) =>
      v is Map
          ? Map<String, Object?>.unmodifiable(
            v.map((k, v) => MapEntry(k as String, freeze(v))),
          )
          : v is List
          ? List<Object?>.unmodifiable(v.map(freeze))
          : v;
  return freeze(jsonDecode(jsonEncode(value))) as Map<String, Object?>;
}

const commercialPaymentStates = {
  'unverified',
  'settled',
  'held',
  'refunded',
  'disputed',
};
const commercialCreations = {
  'not_started',
  'dispatch_claimed',
  'ready',
  'rejected',
  'unknown',
};
const commercialProviderStatuses = {'unknown', 'pending', 'success', 'failed'};

class CloudCommercialScope {
  CloudCommercialScope({
    required this.actor,
    required this.role,
    required this.organization,
    required this.product,
    required this.instance,
    this.targetBinding,
  }) {
    commercialId(actor, actor: true);
    commercialId(organization);
    commercialId(instance);
    if ((targetBinding != null &&
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(targetBinding!)) ||
        !{'pos', 'restaurants'}.contains(product) ||
        !{'owner', 'billing', 'viewer'}.contains(role)) {
      commercialBad();
    }
  }
  final String actor, role, organization, product, instance;
  final String? targetBinding;
  Map<String, String> toQuery() => {
    'organization': organization,
    'product': product,
    'instance': instance,
  };
  Map<String, String> toStorage() => {
    ...toQuery(),
    'actor': actor,
    if (targetBinding != null) 'targetBinding': targetBinding!,
  };
  bool matches(CloudCommercialScope other) =>
      commercialSame(toStorage(), other.toStorage());
  void check(Map<String, Object?> value) {
    if (toQuery().entries.any((e) => value[e.key] != e.value)) commercialBad();
  }
}

class CloudCommercialPrice {
  CloudCommercialPrice._(this.amount, this.currency, this.exponent);
  final int amount, exponent;
  final String currency;
  static CloudCommercialPrice parse(Object? v, {bool paid = false}) {
    final p = commercialMap(v, 'amount,currency,exponent'), c = p['currency'];
    if (c is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(c)) commercialBad();
    return CloudCommercialPrice._(
      commercialInt(p['amount'], paid ? 1 : 0),
      c,
      commercialInt(p['exponent'], 0, 6),
    );
  }
}

class CloudCommercialCursor {
  const CloudCommercialCursor(this.revision, this.offset);
  final int revision, offset;
  static CloudCommercialCursor? parse(
    Object? v,
    int revision,
    int offset,
    int count, {
    bool variable = false,
  }) {
    if (v == null) return null;
    final c = commercialMap(v, 'offset,revision'),
        next = commercialInt(c['offset'], 1, 1000);
    if (c['revision'] != revision ||
        next != offset + (variable ? count : 25) ||
        (!variable && next % 25 != 0) ||
        count == 0) {
      commercialBad();
    }
    return CloudCommercialCursor(revision, next);
  }
}

class CloudCommercialPage<T> {
  CloudCommercialPage(
    this.availability,
    this.coverage,
    List<T> values,
    this.revision,
    this.next,
  ) : items = List.unmodifiable(values);
  final String availability, coverage;
  final List<T> items;
  final int? revision;
  final CloudCommercialCursor? next;
}

Map<String, Object?> commercialControl(Object? v) {
  final c = commercialMap(v, 'cancelAt,revision,schema,state');
  final r = commercialInt(c['revision']);
  if (c['schema'] is! int ||
      c['schema'] != 2 ||
      !{'open', 'suspended', 'canceled'}.contains(c['state']) ||
      (c['state'] == 'canceled' && c['cancelAt'] != null) ||
      (r == 0 && (c['state'] != 'open' || c['cancelAt'] != null))) {
    commercialBad();
  }
  if (c['cancelAt'] != null) commercialDate(c['cancelAt']);
  return c;
}

class CloudCommercialSubscription {
  CloudCommercialSubscription._(
    this.raw,
    this.plan,
    this.price,
    this.evaluatedAt,
  );
  final Map<String, Object?> raw;
  final CloudCatalogPlan plan;
  final CloudCommercialPrice price;
  final DateTime evaluatedAt;
  String get subscription => raw['subscription'] as String;
  String get organization => raw['organization'] as String;
  String get product => raw['product'] as String;
  String get instance => raw['instance'] as String;
  int get releaseRevision => raw['releaseRevision'] as int;
  int get revision => raw['revision'] as int;
  String get state => raw['state'] as String;
  String get planId => plan.id;
  String get planName => plan.name;
  String get billing => plan.billing;
  List<String> get features => plan.features;
  Map<String, int> get limits => plan.limits;
  Map get _control => raw['control'] as Map;
  Map get _payment => raw['payment'] as Map;
  Map get _entitlement => raw['entitlement'] as Map;
  String get controlState => _control['state'] as String;
  DateTime? get cancelAt =>
      _control['cancelAt'] == null
          ? null
          : commercialDate(_control['cancelAt']);
  String get paymentState => _payment['status'] as String;
  String? get paymentOrder => _payment['order'] as String?;
  DateTime? get coverageStart =>
      _payment['start'] == null ? null : commercialDate(_payment['start']);
  DateTime? get coverageEnd =>
      _payment['end'] == null ? null : commercialDate(_payment['end']);
  DateTime? get paidUntil =>
      _entitlement['paidUntil'] == null
          ? null
          : commercialDate(_entitlement['paidUntil']);
  bool get cancellationDue => raw['cancellationDue'] as bool;
  static CloudCommercialSubscription parse(
    Object? value,
    CloudCommercialScope scope,
    DateTime now,
  ) {
    final v = commercialMap(
      value,
      'cancellationDue,capabilities,control,entitlement,fundsTransferred,instance,organization,payment,plan,product,releaseRevision,revision,state,subscription',
    );
    scope.check(v);
    final sub = commercialId(v['subscription']),
        r = commercialInt(v['revision']);
    if (v['fundsTransferred'] != false) commercialBad();
    final binding = CloudProductBinding(
      subscription: sub,
      organization: scope.organization,
      product: scope.product,
      instance: scope.instance,
    );
    final catalog = CloudPlanCatalog.parse({
      'product': scope.product,
      'name': 'Subscription',
      'revision': v['releaseRevision'],
      'capabilities': v['capabilities'],
      'plans': [v['plan']],
    }, binding);
    final plan = catalog.plans.single,
        control = commercialControl(v['control']);
    if (control['revision'] != r) commercialBad();
    final p = commercialMap(
      v['payment'],
      'availability,end,order,start,status',
    );
    if (!commercialPaymentStates.contains(p['status']) ||
        !{
          'unconfigured',
          'not_settled',
          'verified',
        }.contains(p['availability'])) {
      commercialBad();
    }
    if (p['availability'] == 'verified') {
      commercialId(p['order']);
      final start = commercialDate(p['start']), end = commercialDate(p['end']);
      if (!end.isAfter(start) || p['status'] == 'unverified') commercialBad();
    } else if (p['status'] != 'unverified' ||
        p['start'] != null ||
        p['end'] != null ||
        p['order'] != null) {
      commercialBad();
    }
    final e = commercialMap(
      v['entitlement'],
      'evaluatedAt,features,instance,limits,offlineCore,organization,paidUntil,product,proof,reason,revision,schemaVersion',
    );
    scope.check(e);
    final at = commercialDate(e['evaluatedAt']);
    if (e['schemaVersion'] is! int ||
        e['schemaVersion'] != 1 ||
        e['proof'] != 'unsigned-online-snapshot' ||
        e['offlineCore'] != true ||
        e['revision'] != r ||
        e['reason'] != v['state'] ||
        at.isAfter(now) ||
        now.difference(at) > const Duration(minutes: 5)) {
      commercialBad();
    }
    final due =
        control['cancelAt'] != null &&
        !at.isBefore(commercialDate(control['cancelAt']));
    final active =
        control['state'] == 'open' &&
        !due &&
        p['status'] == 'settled' &&
        !at.isBefore(commercialDate(p['start'])) &&
        at.isBefore(commercialDate(p['end']));
    final state =
        control['state'] == 'canceled' || due
            ? 'canceled'
            : control['state'] == 'suspended'
            ? 'suspended'
            : active
            ? 'active'
            : !{'unverified', 'settled'}.contains(p['status'])
            ? p['status']
            : p['end'] != null && !at.isBefore(commercialDate(p['end']))
            ? 'expired'
            : 'pending';
    if (v['state'] != state ||
        commercialBool(v['cancellationDue']) != due ||
        !commercialSame(e['features'], active ? plan.features : []) ||
        !commercialSame(e['limits'], active ? plan.limits : {}) ||
        e['paidUntil'] != (p['status'] == 'settled' ? p['end'] : null) ||
        (active && !commercialDate(p['end']).isAfter(now))) {
      commercialBad();
    }
    return CloudCommercialSubscription._(
      commercialCopy(v),
      plan,
      CloudCommercialPrice.parse((v['plan'] as Map)['price']),
      at,
    );
  }
}

class CloudCommercialPayment {
  CloudCommercialPayment._(this.raw, this.price);
  final Map<String, Object?> raw;
  final CloudCommercialPrice price;
  String get order => raw['order'] as String;
  String get organization => raw['organization'] as String;
  String get product => raw['product'] as String;
  String get instance => raw['instance'] as String;
  String get subscription => raw['subscription'] as String;
  Map get _plan => raw['plan'] as Map;
  Map get _provider => raw['provider'] as Map;
  String get planId => _plan['id'] as String;
  String get planName => _plan['name'] as String;
  String get billing => _plan['billing'] as String;
  String get invoice => raw['invoice'] as String;
  String? get previousOrder => raw['previousOrder'] as String?;
  DateTime get createdAt => commercialDate(raw['createdAt']);
  DateTime get checkoutExpiresAt => commercialDate(raw['checkoutExpiresAt']);
  DateTime get coverageStart => commercialDate(raw['coverageStart']);
  DateTime get coverageEnd => commercialDate(raw['coverageEnd']);
  String get paymentState => raw['paymentState'] as String;
  String get creation => _provider['creation'] as String;
  String get providerStatus => _provider['status'] as String;
  String? get providerEnvironment => _provider['environment'] as String?;
  bool get paymentVerified => _provider['paymentVerified'] as bool;
  bool get settlementQualified => _provider['settlementQualified'] as bool;
  bool get canCheckout => raw['canCheckout'] as bool;
  bool get canReconcile => raw['canReconcile'] as bool;
  Map<String, String> get target => {
    'organization': organization,
    'product': product,
    'instance': instance,
    'subscription': subscription,
    'order': order,
  };
  bool sameTerms(CloudCommercialPayment other) => [
    'order',
    'organization',
    'product',
    'instance',
    'subscription',
    'plan',
    'price',
    'invoice',
    'previousOrder',
    'createdAt',
    'checkoutExpiresAt',
    'coverageStart',
    'coverageEnd',
  ].every((k) => commercialSame(raw[k], other.raw[k]));
  static CloudCommercialPayment parse(
    Object? value,
    CloudCommercialScope scope,
  ) {
    final v = commercialMap(
      value,
      'canCheckout,canReconcile,checkoutExpiresAt,coverageEnd,coverageStart,createdAt,instance,invoice,order,organization,paymentState,plan,previousOrder,price,product,provider,subscription',
    );
    scope.check(v);
    commercialId(v['order']);
    commercialId(v['subscription']);
    if (v['previousOrder'] != null &&
        (commercialId(v['previousOrder']) == v['order'])) {
      commercialBad();
    }
    commercialText(v['invoice'], 256);
    final p = commercialMap(v['plan'], 'billing,id,name');
    commercialId(p['id']);
    commercialText(p['name']);
    if (!{'monthly', 'yearly', 'one-time'}.contains(p['billing'])) {
      commercialBad();
    }
    final price = CloudCommercialPrice.parse(v['price'], paid: true);
    if (!commercialDate(
          v['coverageEnd'],
        ).isAfter(commercialDate(v['coverageStart'])) ||
        !commercialDate(
          v['checkoutExpiresAt'],
        ).isAfter(commercialDate(v['createdAt']))) {
      commercialBad();
    }
    final provider = commercialMap(
      v['provider'],
      'creation,environment,name,paymentVerified,settlementQualified,status',
    );
    if (provider['name'] != 'whish' ||
        !{null, 'sandbox', 'production'}.contains(provider['environment']) ||
        !commercialCreations.contains(provider['creation']) ||
        !commercialProviderStatuses.contains(provider['status']) ||
        !commercialPaymentStates.contains(v['paymentState'])) {
      commercialBad();
    }
    final verified = commercialBool(provider['paymentVerified']),
        qualified = commercialBool(provider['settlementQualified']),
        checkout = commercialBool(v['canCheckout']),
        reconcile = commercialBool(v['canReconcile']);
    if ((verified && !qualified) ||
        ((v['paymentState'] != 'unverified') != verified) ||
        (checkout &&
            (verified ||
                !{'not_started', 'ready'}.contains(provider['creation']) ||
                {'success', 'failed'}.contains(provider['status']) ||
                provider['environment'] == null)) ||
        (reconcile &&
            (provider['environment'] == null ||
                provider['creation'] == 'not_started')) ||
        (scope.role == 'viewer' && (checkout || reconcile))) {
      commercialBad();
    }
    return CloudCommercialPayment._(commercialCopy(v), price);
  }
}

Uri? commercialCheckoutUrl(Object? value) {
  if (value == null) return null;
  if (value is! String ||
      value.length > 2048 ||
      RegExp(r'[\x00-\x20\x7f]').hasMatch(value)) {
    commercialBad();
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasPort ||
      uri.toString() != value ||
      !RegExp(r'^(?:[a-z0-9-]+\.)*whish\.money$').hasMatch(uri.host)) {
    commercialBad();
  }
  return uri;
}

class CloudCommercialCheckout {
  CloudCommercialCheckout._(
    this.order,
    this.checkoutUrl,
    this.creation,
    this.status,
    this.paymentVerified,
    this.settlementQualified,
    this.entitlementActivated,
  );
  final String order, creation, status;
  final Uri? checkoutUrl;
  final bool paymentVerified, settlementQualified, entitlementActivated;
  static CloudCommercialCheckout parse(Object? value, String order) {
    final v = commercialMap(
      value,
      'checkoutUrl,creation,entitlementActivated,order,paymentVerified,settlementQualified,status',
    );
    final verified = commercialBool(v['paymentVerified']),
        qualified = commercialBool(v['settlementQualified']),
        activated = commercialBool(v['entitlementActivated']);
    if (v['order'] != order ||
        !commercialCreations.contains(v['creation']) ||
        v['creation'] == 'not_started' ||
        !commercialProviderStatuses.contains(v['status']) ||
        (verified && !qualified) ||
        (activated && !verified) ||
        (v['checkoutUrl'] != null &&
            (v['creation'] != 'ready' ||
                {'success', 'failed'}.contains(v['status'])))) {
      commercialBad();
    }
    return CloudCommercialCheckout._(
      order,
      commercialCheckoutUrl(v['checkoutUrl']),
      v['creation'] as String,
      v['status'] as String,
      verified,
      qualified,
      activated,
    );
  }
}
