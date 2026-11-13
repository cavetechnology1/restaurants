import 'package:cave_restaurants/core/services/preferences_service.dart';

/// Generates unique barcode values for products systematically.
///
/// Supports two formats:
/// - EAN-13: standard 13-digit retail barcode with valid check digit
/// - Custom: prefix + zero-padded 6-digit counter (e.g. SHOP000042)
class BarcodeGeneratorService {
  BarcodeGeneratorService(this._prefs);

  final PreferencesService _prefs;

  // ── Preference keys ────────────────────────────────────────────────────────

  static const _kFormat = 'barcode_gen_format';
  static const _kPrefix = 'barcode_gen_prefix';
  static const _kCounter = 'barcode_gen_counter';

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Generates the next barcode and increments the stored counter.
  Future<String> generateNext() async {
    final format = await getFormat();
    final prefix = await getPrefix();
    final counter = await getCounter();
    final barcode = _build(format, prefix, counter);
    await _prefs.setInt(_kCounter, counter + 1);
    return barcode;
  }

  /// Previews the next barcode WITHOUT incrementing the counter.
  Future<String> previewNext({String? overrideFormat, String? overridePrefix}) async {
    final format = overrideFormat ?? await getFormat();
    final prefix = overridePrefix ?? await getPrefix();
    final counter = await getCounter();
    return _build(format, prefix, counter);
  }

  Future<String> getFormat() async =>
      (await _prefs.getString(_kFormat)) ?? 'ean13';

  Future<String> getPrefix() async =>
      (await _prefs.getString(_kPrefix)) ?? '';

  Future<int> getCounter() async =>
      (await _prefs.getInt(_kCounter)) ?? 1;

  Future<void> setFormat(String f) => _prefs.setString(_kFormat, f);

  Future<void> setPrefix(String p) => _prefs.setString(_kPrefix, p);

  Future<void> resetCounter(int start) =>
      _prefs.setInt(_kCounter, start.clamp(1, 999999999));

  /// Synchronously builds a barcode string given explicit parameters.
  /// Useful for generating preview values without any async I/O or
  /// incrementing the counter (e.g. bulk preview tables).
  String buildPreview(String format, String prefix, int counter) =>
      _build(format, prefix, counter);

  // ── Build logic ────────────────────────────────────────────────────────────

  String _build(String format, String prefix, int counter) {
    if (format == 'ean13') return _buildEan13(prefix, counter);
    return _buildCustom(prefix, counter);
  }

  /// EAN-13: numeric prefix (stripped of non-digits) + counter padded to
  /// fill 12 digits total + 1 check digit.
  ///
  /// If prefix is too long (>11 digits), it is trimmed to 7.
  String _buildEan13(String prefix, int counter) {
    // Keep only digits; cap at 7 chars to leave room for the counter
    final digitsOnly = prefix.split('').where((c) => c.compareTo('0') >= 0 && c.compareTo('9') <= 0).join();
    final numPrefix = digitsOnly.length > 7 ? digitsOnly.substring(0, 7) : digitsOnly;

    final seqLen = (12 - numPrefix.length).clamp(1, 12);
    final seq = (counter % _pow10(seqLen))
        .toString()
        .padLeft(seqLen, '0');

    // Combine and ensure exactly 12 digits
    final first12 = ('$numPrefix$seq').padLeft(12, '0').substring(0, 12);
    final check = _ean13CheckDigit(first12);
    return '$first12$check';
  }

  int _pow10(int n) {
    int result = 1;
    for (int i = 0; i < n; i++) {
      result *= 10;
    }
    return result;
  }

  /// EAN-13 check digit: alternating ×1, ×3 on digits 1–12, mod 10.
  int _ean13CheckDigit(String first12) {
    int sum = 0;
    for (int i = 0; i < 12; i++) {
      final digit = int.parse(first12[i]);
      sum += digit * (i.isEven ? 1 : 3);
    }
    return (10 - (sum % 10)) % 10;
  }

  /// Custom: `${prefix}${counter zero-padded to 6 digits}`.
  String _buildCustom(String prefix, int counter) {
    return '$prefix${counter.toString().padLeft(6, '0')}';
  }
}
