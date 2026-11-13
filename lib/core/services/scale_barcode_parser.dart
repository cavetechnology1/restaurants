import 'dart:math' as math;

/// How a shop's in-store scale encodes a variable-measure barcode into a
/// PLU (item lookup) code plus an encoded weight or price.
///
/// Synced down (read-only) from Firestore `shops/{shopId}.scaleBarcodeConfig`
/// - see docs/shared-data-contract.md's `scaleBarcodeConfig` subsection.
/// Scale vendors don't agree on the digit layout, so this is configurable
/// per shop rather than hardcoded.
class ScaleBarcodeConfig {
  const ScaleBarcodeConfig({
    this.enabled = false,
    this.prefixes = const ['20', '21'],
    this.totalLength = 13,
    this.pluLength = 5,
    this.valueLength = 5,
    this.valueType = 'weightGrams',
    this.valueDecimals = 0,
  });

  final bool enabled;
  final List<String> prefixes;
  final int totalLength;
  final int pluLength;
  final int valueLength;
  final String valueType; // 'weightGrams' | 'price'

  /// Implied decimal places within the value segment itself, applied
  /// *before* any weightGrams->kg conversion. Default 0: the value digits
  /// are a plain integer (whole grams for 'weightGrams', whole currency
  /// units for 'price' - correct for LBP, which has no minor unit). Only
  /// raise this if the scale's own spec says its value field carries
  /// fractional grams (rare) or the shop's currency has a minor unit and
  /// 'price' mode is in use (e.g. 2, for cents).
  final int valueDecimals;

  factory ScaleBarcodeConfig.fromJson(Map<String, dynamic> json) {
    return ScaleBarcodeConfig(
      enabled: json['enabled'] as bool? ?? false,
      prefixes:
          (json['prefixes'] as List?)?.map((e) => e.toString()).toList() ??
          const ['20', '21'],
      totalLength: (json['totalLength'] as num?)?.toInt() ?? 13,
      pluLength: (json['pluLength'] as num?)?.toInt() ?? 5,
      valueLength: (json['valueLength'] as num?)?.toInt() ?? 5,
      valueType: json['valueType'] as String? ?? 'weightGrams',
      valueDecimals: (json['valueDecimals'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'prefixes': prefixes,
    'totalLength': totalLength,
    'pluLength': pluLength,
    'valueLength': valueLength,
    'valueType': valueType,
    'valueDecimals': valueDecimals,
  };
}

/// Result of successfully decoding a scanned scale barcode.
class ScaleBarcodeResult {
  const ScaleBarcodeResult({required this.plu, this.weightKg, this.decodedPrice});

  /// The short PLU/item lookup code - matches a weight-based product's
  /// `barcode`/`sku` field.
  final String plu;

  /// Normalized to kg. Set when [ScaleBarcodeConfig.valueType] is
  /// 'weightGrams'; null when it's 'price' (a price alone can't be turned
  /// into a weight without the matched product's price-per-unit - see
  /// [ScaleBarcodeParser]'s doc comment).
  final double? weightKg;

  /// The decoded price. Set when [ScaleBarcodeConfig.valueType] is
  /// 'price'; null when it's 'weightGrams'.
  final double? decodedPrice;
}

/// Decodes a scanned scale barcode into a PLU code plus an encoded weight
/// or price, per a shop's [ScaleBarcodeConfig].
///
/// Digit layout of a scanned scale barcode (all digits, exactly
/// [ScaleBarcodeConfig.totalLength] long):
///
/// ```
/// prefix (one of ScaleBarcodeConfig.prefixes) + plu (pluLength digits)
///   + value (valueLength digits) + 1 check digit = totalLength
/// ```
///
/// The trailing check digit is consumed but never validated - different
/// scale vendors compute it differently, and callers only ever need the
/// PLU/value, not the barcode's own checksum integrity.
///
/// This is pure decoding logic with no knowledge of product data: when
/// [ScaleBarcodeConfig.valueType] is `'price'`, [ScaleBarcodeResult.decodedPrice]
/// is the total price the scale weighed out, not a weight. The caller
/// (typically `ProductService`/`pos_screen.dart`) must divide it by the
/// matched product's price-per-unit to recover the weight, since this
/// parser never sees product data.
class ScaleBarcodeParser {
  const ScaleBarcodeParser._();

  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  /// Returns null if [raw] doesn't match [config]'s expected shape (wrong
  /// length, non-digit characters, or a prefix not in [config.prefixes]).
  static ScaleBarcodeResult? parse(String raw, ScaleBarcodeConfig config) {
    if (raw.length != config.totalLength) return null;
    if (!_digitsOnly.hasMatch(raw)) return null;

    String? matchedPrefix;
    for (final prefix in config.prefixes) {
      if (prefix.isNotEmpty && raw.startsWith(prefix)) {
        matchedPrefix = prefix;
        break;
      }
    }
    if (matchedPrefix == null) return null;

    final len = raw.length;
    final pluStart = matchedPrefix.length.clamp(0, len);
    final pluEnd = (pluStart + config.pluLength).clamp(0, len);
    final valueEnd = (pluEnd + config.valueLength).clamp(0, len);

    final plu = raw.substring(pluStart, pluEnd);
    final valueDigits = raw.substring(pluEnd, valueEnd);
    if (valueDigits.isEmpty) return null;

    final rawValue = int.parse(valueDigits);
    final decimalValue = rawValue / math.pow(10, config.valueDecimals);

    if (config.valueType == 'price') {
      return ScaleBarcodeResult(plu: plu, decodedPrice: decimalValue);
    }
    // Default / 'weightGrams': the decoded value is grams, normalized to kg.
    return ScaleBarcodeResult(plu: plu, weightKg: decimalValue / 1000);
  }
}
