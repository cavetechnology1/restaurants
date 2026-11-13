import '../utils/money.dart';

import '../constants/feature_catalog.dart' as catalog;

/// Something a shop can switch on or scale up on top of its plan
/// (`addons/{id}`, managed by admins). A `feature` add-on grants features; a
/// `quantity` add-on adds [allowanceAmount] of one allowance per unit.
class AddonOption {
  const AddonOption({
    required this.id,
    required this.name,
    this.nameAr,
    this.description,
    this.descriptionAr,
    this.imageUrl,
    this.kind = 'feature',
    this.category = 'other',
    this.features = const [],
    this.requires = const [],
    this.availableForPlans = const [],
    this.allowanceKey,
    this.allowanceAmount = 0,
    this.minUnits = 1,
    this.maxUnits = 1,
    this.unitName,
    this.unitNameAr,
    this.price = 0,
    this.yearlyPrice,
    this.regularPrice,
    this.currency = 'USD',
    this.order = 0,
    this.isActive = true,
    this.retired = false,
  });

  final String id, name, kind, category, currency;
  final String? nameAr,
      description,
      descriptionAr,
      imageUrl,
      allowanceKey,
      unitName,
      unitNameAr;
  final List<String> features, requires, availableForPlans;
  final int allowanceAmount, minUnits, maxUnits, order;
  final num price;
  final num? yearlyPrice, regularPrice;
  final bool isActive, retired;

  bool get isFeature => kind == 'feature';

  /// From a document already decoded with decodeFirestoreFields.
  factory AddonOption.fromMap(String id, Map<String, dynamic> m) {
    List<String> strings(dynamic v) =>
        v is List ? v.whereType<String>().toList() : const [];
    num? number(dynamic v) => v is num ? v : null;
    final allowance = m['allowance'];
    return AddonOption(
      id: id,
      name: m['name'] as String? ?? '',
      nameAr: m['nameAr'] as String?,
      description: m['description'] as String?,
      descriptionAr: m['descriptionAr'] as String?,
      imageUrl: m['imageUrl'] is String ? m['imageUrl'] as String : null,
      kind: m['kind'] == 'quantity' ? 'quantity' : 'feature',
      category: m['category'] as String? ?? 'other',
      features: strings(m['features']),
      requires: strings(m['requires']),
      availableForPlans: strings(m['availableForPlans']),
      allowanceKey: allowance is Map ? allowance['key'] as String? : null,
      allowanceAmount:
          allowance is Map ? (number(allowance['amount'])?.toInt() ?? 0) : 0,
      minUnits: number(m['minUnits'])?.toInt() ?? 1,
      maxUnits: number(m['maxUnits'])?.toInt() ?? 1,
      unitName: m['unitName'] as String?,
      unitNameAr: m['unitNameAr'] as String?,
      price: number(m['price']) ?? 0,
      yearlyPrice: number(m['yearlyPrice']),
      regularPrice: number(m['regularPrice']),
      currency: m['currency'] as String? ?? 'USD',
      order: number(m['order'])?.toInt() ?? 0,
      isActive: m['isActive'] != false,
      retired: m['retired'] == true,
    );
  }

  String title(String lang) =>
      lang.startsWith('ar') && (nameAr ?? '').isNotEmpty ? nameAr! : name;

  String detail(String lang) =>
      (lang.startsWith('ar') && (descriptionAr ?? '').isNotEmpty
          ? descriptionAr
          : description) ??
      '';

  String unit(String lang, String fallback) {
    final text =
        lang.startsWith('ar') && (unitNameAr ?? '').isNotEmpty
            ? unitNameAr
            : unitName;
    return (text ?? '').isEmpty ? fallback : text!;
  }

  /// What it gives, as short labels: its features and its allowance.
  List<String> benefits(String lang) => [
    for (final key in features) catalog.featureLabel(key, lang),
    if (allowanceKey != null) allowanceName(allowanceKey!, lang),
  ];
}

/// One add-on running for a shop.
class RunningAddon {
  const RunningAddon({
    required this.addonId,
    required this.units,
    this.endDate,
  });
  final String addonId;
  final int units;
  final DateTime? endDate;
}

/// `shopEntitlements/{shopId}`: the shop's plan with its bought add-ons,
/// written by the server. Trusted only while it matches the subscription and
/// the plan's revision and has not passed [validUntil] (see [isCurrentFor]);
/// otherwise the plain plan applies, so a stale copy can never grant more.
class EntitlementsCopy {
  const EntitlementsCopy({
    this.subscriptionId,
    this.planId,
    this.planRevision = 0,
    this.validUntil,
    this.planFeatures = const [],
    this.addons = const [],
    this.dirty = false,
  });

  final String? subscriptionId, planId;
  final int planRevision;
  final DateTime? validUntil;
  final List<String> planFeatures;
  final List<RunningAddon> addons;
  final bool dirty;

  factory EntitlementsCopy.fromMap(Map<String, dynamic> m) {
    final plan = m['plan'];
    return EntitlementsCopy(
      subscriptionId: m['subscriptionId'] as String?,
      dirty: m['dirty'] == true,
      planId: m['planId'] as String?,
      planRevision: (m['planRevision'] as num?)?.toInt() ?? 0,
      validUntil:
          m['validUntil'] is DateTime ? m['validUntil'] as DateTime : null,
      planFeatures:
          plan is Map && plan['features'] is List
              ? (plan['features'] as List).whereType<String>().toList()
              : const [],
      addons: [
        for (final raw in (m['addons'] as List?) ?? const [])
          if (raw is Map && raw['addonId'] is String)
            RunningAddon(
              addonId: raw['addonId'] as String,
              units: (raw['units'] as num?)?.toInt() ?? 1,
              endDate:
                  raw['endDate'] is DateTime
                      ? raw['endDate'] as DateTime
                      : null,
            ),
      ],
    );
  }

  bool isCurrentFor({
    required String subscriptionId,
    required String planId,
    required int planRevision,
    DateTime? now,
  }) {
    final until = validUntil;
    if (until == null || dirty) return false;
    return this.subscriptionId == subscriptionId &&
        this.planId == planId &&
        this.planRevision == planRevision &&
        (now ?? DateTime.now()).isBefore(until);
  }
}

String allowanceName(String key, String lang) {
  final meta = catalog.planAllowanceMetadata[key];
  return meta is Map
      ? (meta[lang.startsWith('ar') ? 'ar' : 'en'] as String? ?? key)
      : key;
}

/// An allowance amount in the unit people read (storage is bytes, shown in GiB).
num allowanceShown(String key, num amount) {
  final meta = catalog.planAllowanceMetadata[key];
  final value = amount / (meta is Map ? (meta['unit'] as num? ?? 1) : 1);
  // Whole amounts print without a decimal point ("+500", not "+500.0").
  return value == value.roundToDouble() ? value.toInt() : value;
}

// ── Pricing: the server prices every order; this shows the total first ──

const int yearlyMonths = 10;
MoneyPrecision _addonPrecision(String code) => MoneyPrecision(
  const ['LBP', 'SYP', 'JPY', 'KRW', 'VND', 'CLP'].contains(code)
      ? 0
      : const ['JOD', 'KWD', 'BHD', 'OMR', 'TND', 'IQD'].contains(code)
      ? 3
      : 2,
);
num _addonRound(num n, String currency) =>
    _addonPrecision(currency).round(n.toDouble());

num unitPriceOf(AddonOption a, String cycle) =>
    cycle == 'yearly'
        ? (a.yearlyPrice ?? _addonRound(a.price * yearlyMonths, a.currency))
        : a.price;

num? regularUnitPriceOf(AddonOption a, String cycle) {
  final regular = a.regularPrice;
  if (regular == null || regular <= a.price) return null;
  return cycle == 'yearly'
      ? _addonRound(regular * yearlyMonths, a.currency)
      : regular;
}

int? addonDiscountPercent(AddonOption a) {
  final regular = a.regularPrice;
  if (regular == null || regular <= a.price) return null;
  return (((regular - a.price) / regular) * 100).round();
}

({int min, int max}) unitRange(AddonOption a) =>
    a.isFeature
        ? (min: 1, max: 1)
        : (
          min: a.minUnits < 1 ? 1 : a.minUnits,
          max: a.maxUnits < 1 ? 1 : a.maxUnits,
        );

class BasketLine {
  const BasketLine(this.addon, this.units, {this.renew = false});
  final AddonOption addon;
  final int units;
  final bool renew;
  num total(String cycle) => _addonRound(
    unitPriceOf(addon, cycle) * (addon.isFeature ? 1 : units),
    addon.currency,
  );
}

num basketTotal(Iterable<BasketLine> lines, String cycle) {
  final list = lines.toList();
  if (list.isEmpty) return 0;
  if (list.any((line) => line.addon.currency != list.first.addon.currency)) {
    throw StateError('MIXED_CURRENCY');
  }
  return _addonRound(
    list.fold<num>(0, (sum, line) => sum + line.total(cycle)),
    list.first.addon.currency,
  );
}

enum AddonBlockKind { unavailable, active, included, max, requires }

class AddonBlock {
  const AddonBlock(this.kind, [this.feature]);
  final AddonBlockKind kind;
  final String? feature;
}

/// What stops a shop from buying an add-on now, or null (mirrors the server).
AddonBlock? addonBlocker(
  AddonOption a, {
  required String? planId,
  required Set<String> features,
  required Map<String, int> running,
  bool legacy = false,
}) {
  if (!a.isActive || a.retired) {
    return const AddonBlock(AddonBlockKind.unavailable);
  }
  if (a.availableForPlans.isNotEmpty &&
      (planId == null || !a.availableForPlans.contains(planId))) {
    return const AddonBlock(AddonBlockKind.unavailable);
  }
  // Older plans (entitlementVersion 1) only honour product and customer limits: other extra room would change nothing.
  if (legacy &&
      !a.isFeature &&
      a.allowanceKey != 'products' &&
      a.allowanceKey != 'customers') {
    return const AddonBlock(AddonBlockKind.unavailable);
  }
  final have = running[a.id] ?? 0;
  if (a.isFeature) {
    if (have > 0) return const AddonBlock(AddonBlockKind.active);
    if (a.features.isNotEmpty && a.features.every(features.contains)) {
      return const AddonBlock(AddonBlockKind.included);
    }
  } else if (have >= a.maxUnits) {
    return const AddonBlock(AddonBlockKind.max);
  }
  for (final f in a.requires) {
    if (!features.contains(f)) return AddonBlock(AddonBlockKind.requires, f);
  }
  return null;
}

/// The server's refusal ("MAX_UNITS: ...") as a code and, for REQUIRES, the feature.
({String? code, String? feature}) addonErrorCode(String? message) {
  final text = message ?? '';
  final requires = RegExp(r'REQUIRES:([A-Z_]+)').firstMatch(text);
  if (requires != null) return (code: 'REQUIRES', feature: requires.group(1));
  const codes = [
    'INVALID_ORDER',
    'INVALID_CYCLE',
    'DUPLICATE_ADDON',
    'UNKNOWN_ADDON',
    'ADDON_UNAVAILABLE',
    'INVALID_UNITS',
    'MAX_UNITS',
    'ALREADY_ACTIVE',
    'ALREADY_INCLUDED',
    'NOTHING_TO_RENEW',
    'MIXED_CURRENCY',
    'PLAN_REQUIRED',
    'PENDING_PAYMENT',
  ];
  for (final code in codes) {
    if (text.contains(code)) return (code: code, feature: null);
  }
  if (RegExp('discount code', caseSensitive: false).hasMatch(text)) {
    return (code: 'DISCOUNT', feature: null);
  }
  return (code: null, feature: null);
}

/// One add-on a plan is made of.
class IncludedAddonRef {
  const IncludedAddonRef(this.addonId, this.units);
  final String addonId;
  final int units;
}

// ── Plans made of add-ons ──────────────────────────────────────────────

/// An artwork address, only when it is an absolute https URL without login details.
String? httpsArtwork(String? value) {
  final uri = Uri.tryParse((value ?? '').trim());
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri.toString()
      : null;
}

/// A plan's `includedAddons` as saved ([{addonId, units}]); malformed entries are skipped.
List<IncludedAddonRef> parseIncludedAddons(dynamic value) => [
  for (final raw in (value is List ? value : const []))
    if (raw is Map && raw['addonId'] is String)
      IncludedAddonRef(
        raw['addonId'] as String,
        ((raw['units'] as num?)?.toInt() ?? 1).clamp(1, 1000),
      ),
];

/// One line of "What's included".
class IncludedLine {
  const IncludedLine(this.addon, this.units);
  final AddonOption addon;
  final int units;
  num worth(String cycle) =>
      unitPriceOf(addon, cycle) * (addon.isFeature ? 1 : units);
}

/// The add-ons a plan is made of, in the plan's order; ones no longer on sale are skipped.
List<IncludedLine> includedLines(
  List<IncludedAddonRef> included,
  Map<String, AddonOption> catalog,
) => [
  for (final i in included)
    if (catalog[i.addonId] != null) IncludedLine(catalog[i.addonId]!, i.units),
];

/// What the included add-ons cost separately for a billing cycle.
num includedWorth(
  List<IncludedAddonRef> included,
  Map<String, AddonOption> catalog,
  String billingCycle,
) {
  final cycle = billingCycle == 'yearly' ? 'yearly' : 'monthly';
  final total = includedLines(
    included,
    catalog,
  ).fold<num>(0, (sum, l) => sum + l.worth(cycle));
  return (total * 100).round() / 100;
}

/// The few lines a plan shows: its curated lines in [lang], else [fallback]. A first
/// line ending in a colon ("Everything in Menu, plus:") is the caption, not a bullet.
({String? caption, List<String> items}) planBulletLines(
  List<String> en,
  List<String> ar,
  String lang, {
  int max = 4,
  List<String> fallback = const [],
}) {
  final curated = lang.startsWith('ar') && ar.isNotEmpty ? ar : en;
  final list = curated.isNotEmpty ? curated : fallback;
  final hasCaption = list.isNotEmpty && RegExp(r'[:：]$').hasMatch(list.first);
  return (
    caption: hasCaption ? list.first : null,
    items: (hasCaption ? list.skip(1) : list).take(max).toList(),
  );
}

/// A plan's room and limits as label and value, from the allowance labels
/// ("Cloud products: 1,000"), without what the plan does not include.
List<({String label, String value})> limitRowsOf(
  List<String> labels, {
  num? storageBytes,
}) {
  final local = catalog.planAllowanceMetadata['employees'];
  final rows = <({String label, String value})>[];
  for (final line in labels) {
    final at = line.lastIndexOf(': ');
    if (at < 0) continue;
    final label = line.substring(0, at);
    final value = line.substring(at + 2);
    if (value == 'Not included' || value == 'غير مشمول') continue;
    if (local is Map && (label == local['en'] || label == local['ar'])) {
      continue;
    }
    if (label.contains('(GiB)')) {
      // 300 MB or 5 GB, not "0.29 GiB".
      // The exact byte count when the plan sets one (the label rounds to two decimals).
      final gib =
          storageBytes != null
              ? storageBytes / 1073741824
              : double.tryParse(value.replaceAll(',', ''));
      if (gib != null) {
        final mb = gib * 1024;
        final shown =
            mb < 1024
                ? '${mb.round()} MB'
                : '${gib == gib.roundToDouble() ? gib.toInt() : gib} GB';
        rows.add((
          label: label.replaceAll(RegExp(r'\s*\(GiB\)'), ''),
          value: shown,
        ));
        continue;
      }
    }
    rows.add((label: label, value: value));
  }
  return rows;
}

const _categoryOrder = [
  'selling',
  'orders',
  'restaurant',
  'team',
  'capacity',
  'branding',
  'insights',
  'ai',
  'other',
];

/// The included add-ons grouped by category in a fixed order; unknown categories go under "other".
List<({String category, List<IncludedLine> lines})> groupIncluded(
  List<IncludedLine> lines,
) {
  final groups = <String, List<IncludedLine>>{};
  for (final line in lines) {
    final key =
        _categoryOrder.contains(line.addon.category)
            ? line.addon.category
            : 'other';
    groups.putIfAbsent(key, () => []).add(line);
  }
  return [
    for (final c in _categoryOrder)
      if (groups.containsKey(c)) (category: c, lines: groups[c]!),
  ];
}
