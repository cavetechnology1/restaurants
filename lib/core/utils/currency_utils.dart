import 'dart:convert';
import 'package:intl/intl.dart';
import 'package:cave_restaurants/core/models/entities.dart';

CurrencyEntity? currencyByCode(List<CurrencyEntity> currencies, String code) {
  for (final currency in currencies) {
    if (currency.code == code) return currency;
  }
  return null;
}

double convertAmount({
  required double amount,
  required String fromCode,
  required String toCode,
  required List<CurrencyEntity> currencies,
}) {
  if (fromCode == toCode) return amount;
  final from = currencyByCode(currencies, fromCode);
  final to = currencyByCode(currencies, toCode);
  // A currency with a 0 rate (bad manual entry, or synced from a shop
  // that never set one) must never silently zero out or explode an
  // amount - fall back to returning it unconverted, same as an unknown
  // currency code.
  if (from == null ||
      to == null ||
      from.rateToBase == 0 ||
      to.rateToBase == 0) {
    return amount;
  }
  return (amount / from.rateToBase) * to.rateToBase;
}

/// Monetary operations must never use the display helper's unconverted
/// fallback when a currency/rate is missing or invalid.
double convertAmountStrict({
  required double amount,
  required String fromCode,
  required String toCode,
  required List<CurrencyEntity> currencies,
}) {
  if (!amount.isFinite) throw ArgumentError('Invalid monetary amount');
  if (fromCode == toCode) return amount;
  for (final code in [fromCode, toCode]) {
    final currency = currencyByCode(currencies, code);
    if (currency == null ||
        !currency.rateToBase.isFinite ||
        currency.rateToBase <= 0) {
      throw ArgumentError('Currency rate unavailable');
    }
  }
  return convertAmount(
    amount: amount,
    fromCode: fromCode,
    toCode: toCode,
    currencies: currencies,
  );
}

/// Derive offered physical currencies from one captured full snapshot. This
/// preserves the existing active-code/rate policy without re-reading metadata.
List<CurrencyEntity> activeCurrenciesFromSettings(
  List<CurrencyEntity> currencies,
  String? rawCodes,
) {
  final usable =
      currencies
          .where((c) => c.rateToBase.isFinite && c.rateToBase > 0)
          .toList();
  if (rawCodes == null || rawCodes.isEmpty) return usable;
  final Object? decoded;
  try {
    decoded = jsonDecode(rawCodes);
  } on FormatException {
    throw ArgumentError('Invalid active currency settings');
  }
  if (decoded is! List || decoded.any((code) => code is! String)) {
    throw ArgumentError('Invalid active currency settings');
  }
  final selected = decoded.cast<String>().toSet();
  return usable.where((currency) => selected.contains(currency.code)).toList();
}

/// Active catalogue prices/costs inherit shop currency. Foreign legacy labels
/// require explicit review; exchange rates apply to tenders, not catalogue repair.
ProductEntity productForBaseCurrency({
  required ProductEntity product,
  required String baseCurrency,
  required List<CurrencyEntity> currencies,
}) {
  if (product.currencyCode == baseCurrency) return product;
  throw ArgumentError('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
}

/// Formats [amount] to the number of decimal places that currency's own
/// settings specify (Settings > Currencies - e.g. 0 for a currency like LBP
/// that isn't subdivided in practice) instead of always assuming 2. A
/// currency that can't be found (deleted, or not yet loaded) falls back to
/// 2 rather than crashing - the caller decides separately whether to also
/// warn that the currency itself is unknown (see convertAmount).
String formatAmount(
  double amount, {
  CurrencyEntity? currency,
  int? decimalPlaces,
}) {
  final places = (decimalPlaces ?? currency?.decimalPlaces ?? 2).clamp(0, 4);
  return amount.toStringAsFixed(places);
}

/// Rounds [amount] to the number of decimal places that currency actually
/// supports (e.g. 0 for a currency like LBP, which isn't physically
/// subdivided in practice) - for a computed cash amount, change in
/// particular, this is the difference between a number that merely
/// *displays* rounded and one that is actually something a cashier could
/// hand over. Used at the point the amount is decided, not just formatted,
/// so what gets recorded on the sale matches what's shown and handed over.
double roundToCurrencyPlaces(double amount, CurrencyEntity? currency) {
  final places = (currency?.decimalPlaces ?? 2).clamp(0, 4);
  var factor = 1.0;
  for (var i = 0; i < places; i++) {
    factor *= 10;
  }
  return (amount * factor).round() / factor;
}

/// Built-into-the-app presets, so a currency can be added and priced with
/// the right symbol, side and decimals fully offline. Values mirror the
/// web's DEFAULT_GLOBAL_CURRENCIES, so all three apps display a given
/// currency identically. Rates are only a starting suggestion; the owner
/// sets the real rate.
const List<CurrencyEntity> kCurrencyPresets = [
  CurrencyEntity(
    code: 'USD',
    name: 'US Dollar',
    nameAr: 'دولار أمريكي',
    symbol: r'$',
    rateToBase: 1,
    decimalPlaces: 2,
    symbolPosition: 'before',
  ),
  CurrencyEntity(
    code: 'LBP',
    name: 'Lebanese Pound',
    nameAr: 'ليرة لبنانية',
    symbol: 'ل.ل',
    rateToBase: 89500,
    decimalPlaces: 0,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'EUR',
    name: 'Euro',
    nameAr: 'يورو',
    symbol: '€',
    rateToBase: 0.92,
    decimalPlaces: 2,
    symbolPosition: 'before',
  ),
  CurrencyEntity(
    code: 'GBP',
    name: 'British Pound',
    nameAr: 'جنيه إسترليني',
    symbol: '£',
    rateToBase: 0.79,
    decimalPlaces: 2,
    symbolPosition: 'before',
  ),
  CurrencyEntity(
    code: 'AED',
    name: 'UAE Dirham',
    nameAr: 'درهم إماراتي',
    symbol: 'د.إ',
    rateToBase: 3.67,
    decimalPlaces: 2,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'SAR',
    name: 'Saudi Riyal',
    nameAr: 'ريال سعودي',
    symbol: 'ر.س',
    rateToBase: 3.75,
    decimalPlaces: 2,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'TRY',
    name: 'Turkish Lira',
    nameAr: 'ليرة تركية',
    symbol: '₺',
    rateToBase: 35,
    decimalPlaces: 2,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'EGP',
    name: 'Egyptian Pound',
    nameAr: 'جنيه مصري',
    symbol: 'ج.م',
    rateToBase: 50.85,
    decimalPlaces: 2,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'JOD',
    name: 'Jordanian Dinar',
    nameAr: 'دينار أردني',
    symbol: 'د.أ',
    rateToBase: 0.71,
    decimalPlaces: 3,
    symbolPosition: 'after',
  ),
  CurrencyEntity(
    code: 'SYP',
    name: 'Syrian Pound',
    nameAr: 'ليرة سورية',
    symbol: 'ل.س',
    rateToBase: 14500,
    decimalPlaces: 0,
    symbolPosition: 'after',
  ),
];

CurrencyEntity? currencyPreset(String code) =>
    currencyByCode(kCurrencyPresets, code.toUpperCase());

final _grouped = <int, NumberFormat>{};

/// The one way money is written anywhere on desktop - screens and printouts
/// alike: the currency's own symbol, on its own side (before/after), with
/// its own decimals and thousands separators. A multi-letter symbol
/// (ل.ل, د.إ) gets a space from the number; a single glyph ($, €) doesn't -
/// the same rule the web's presets encode. An unknown currency falls back
/// to its built-in preset, then to "CODE 1,234.00".
String formatMoney(
  double amount,
  CurrencyEntity? currency, {
  String? code,
  bool withSymbol = true,
  int? decimalPlaces,
}) {
  final c = currency ?? (code == null ? null : currencyPreset(code));
  final places = (decimalPlaces ?? c?.decimalPlaces ?? 2).clamp(0, 4);
  final fmt = _grouped.putIfAbsent(
    places,
    () =>
        NumberFormat.decimalPattern('en_US')
          ..minimumFractionDigits = places
          ..maximumFractionDigits = places,
  );
  final value = amount.isFinite ? amount : 0.0;
  final number = fmt.format(value.abs());
  final symbol =
      !withSymbol
          ? ''
          : (c?.symbol.isNotEmpty ?? false)
          ? c!.symbol
          : (c?.code ?? code ?? '');
  final space = symbol.runes.length > 1 ? ' ' : '';
  final body =
      symbol.isEmpty
          ? number
          : (c?.symbolPosition ?? 'before') == 'after'
          ? '$number$space$symbol'
          : '$symbol$space$number';
  return value < 0 ? '-$body' : body;
}

/// Returns a formatted amount (e.g. "$12.50", "270,000 ل.ل") in the display
/// currency.
String displayMoney({
  required double amount,
  required String baseCode,
  required String displayCode,
  required List<CurrencyEntity> currencies,
}) {
  final converted = convertAmount(
    amount: amount,
    fromCode: baseCode,
    toCode: displayCode,
    currencies: currencies,
  );
  return formatMoney(
    converted,
    currencyByCode(currencies, displayCode),
    code: displayCode,
  );
}

/// Returns a formatted sell price string for a product in the display
/// currency. For a weight-based product, [product.sellPrice] is the price
/// per unit (see [ProductEntity.pricingMethod]), so the label is suffixed
/// with "/ unit" (e.g. "$ 4.50 / kg") rather than shown as a flat price.
String productPriceLabel({
  required ProductEntity product,
  required List<CurrencyEntity> currencies,
  required String displayCode,
}) {
  final converted = convertAmount(
    amount: product.sellPrice,
    fromCode: product.currencyCode,
    toCode: displayCode,
    currencies: currencies,
  );
  final base = formatMoney(
    converted,
    currencyByCode(currencies, displayCode),
    code: displayCode,
  );
  if (!product.isWeightBased) return base;
  return '$base / ${product.unit ?? 'kg'}';
}

/// Formats a raw quantity value (e.g. an order line's qty) for display: a
/// whole number shows with no decimals (e.g. "1"), matching pre-decimal
/// behavior for ordinary fixed-price items; a fractional value (only
/// possible for a weight-based item) shows up to 3 decimals (e.g. "0.348").
String formatQty(double qty) =>
    qty % 1 == 0 ? qty.toStringAsFixed(0) : qty.toStringAsFixed(3);

/// Formats a product's stock quantity for display: a weight-based product
/// shows 3 decimals with its unit (e.g. "0.348 kg"), since stock is now
/// decimal-capable; a fixed-price product shows a plain whole number (no
/// trailing ".0") since its qty is always a whole unit count in practice.
String productQtyLabel(ProductEntity product) {
  if (product.isWeightBased) {
    final unit = product.unit ?? 'kg';
    return '${product.stockQty.toStringAsFixed(3)} $unit';
  }
  final qty = product.stockQty;
  return qty % 1 == 0 ? qty.toStringAsFixed(0) : qty.toStringAsFixed(2);
}

/// A stored timestamp (ISO-8601) as the shop reads it: "2026-09-23 18:40".
/// Anything unparseable is shown as-is rather than hidden.
String formatDateTime(String raw) {
  final dt = DateTime.tryParse(raw);
  if (dt == null) return raw;
  return DateFormat('yyyy-MM-dd  HH:mm').format(dt);
}
