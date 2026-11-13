/// Quick add: turns a pasted list or a menu photo's text into products -
/// the same rules as the web (src/features/products/domain/quickImport.js)
/// and the mobile app. Keep them in step.
///
///   Manakish                      <- no price: a category heading
///   Zaatar manoushe - 1.5         <- name + price (shop currency)
///   منقوشة جبنة ٢٫٥$              <- Arabic digits, $ sign
///   Nescafe 150,000 ل.ل            <- explicit foreign label: review required
class QuickImportRow {
  QuickImportRow({
    required this.name,
    required this.price,
    required this.currency,
    this.category = '',
    this.include = true,
    this.sourceCurrency,
  });
  String name;
  double price;
  String currency;
  final String? sourceCurrency;
  bool get currencyConflict =>
      sourceCurrency != null && sourceCurrency != currency;
  String category;
  bool include;

  @override
  String toString() => '$name|$price|$currency|$category';
}

class QuickImport {
  static const _arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  static const _persianDigits = '۰۱۲۳۴۵۶۷۸۹';

  static String normalizeDigits(String text) {
    final out = StringBuffer();
    for (final ch in text.split('')) {
      final a = _arabicDigits.indexOf(ch);
      final p = _persianDigits.indexOf(ch);
      if (a >= 0) {
        out.write(a);
      } else if (p >= 0) {
        out.write(p);
      } else if (ch == '٫') {
        out.write('.');
      } else if (ch == '٬') {
        out.write(',');
      } else {
        out.write(ch);
      }
    }
    return out.toString();
  }

  static const _num = r'(\d{1,3}(?:[,\s]\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?)';
  static const _cur = r'(?:\$|usd|lbp|l\.?\s?l\.?|ل\.?\s?ل\.?|ليرة|دولار)';
  static final _priceAtEnd = RegExp(
    '(?:[-–—:|.]+\\s*)?(?:\\\$|usd\\s*)?$_num\\s*$_cur?\\.?\\s*\$',
    caseSensitive: false,
  );
  static final _priceAtStart = RegExp(
    '^\\s*(?:\\\$|usd\\s*)?$_num\\s*$_cur?\\s*(?:[-–—:|]+\\s*|(?=\\p{L}))',
    caseSensitive: false,
    unicode: true,
  );
  static final _lbp = RegExp(
    r'(ل\.?\s?ل\.?|ليرة|lbp|l\.?\s?l\.?(?![a-z]))',
    caseSensitive: false,
  );
  static final _usd = RegExp(r'(\$|usd|دولار)', caseSensitive: false);
  static final _letter = RegExp(r'\p{L}', unicode: true);

  static String _cleanName(String name) =>
      name
          .replaceFirst(RegExp(r'^\s*(?:[-–—•*·#]+|\d{1,2}[.)])\s*'), '')
          .replaceFirst(RegExp(r'[\s\-–—:|.]+$'), '')
          .replaceAll(RegExp(r'\s{2,}'), ' ')
          .trim();

  /// One line: a product, a category heading (`heading`), or null.
  static ({QuickImportRow? row, String? heading})? parseLine(
    String line, {
    String defaultCurrency = 'USD',
  }) {
    final text = normalizeDigits(line).trim();
    if (text.isEmpty) return null;
    RegExpMatch? match = _priceAtEnd.firstMatch(text);
    String? name;
    if (match != null && match.start > 0) {
      name = text.substring(0, match.start);
    } else {
      match = _priceAtStart.firstMatch(text);
      if (match != null) name = text.substring(match.end);
    }
    if (match == null || name == null || !_letter.hasMatch(name)) {
      final heading = _cleanName(text.replaceFirst(RegExp(r'[:：]+$'), ''));
      return heading.isNotEmpty && _letter.hasMatch(heading)
          ? (row: null, heading: heading)
          : null;
    }
    final price = double.tryParse(
      match.group(1)!.replaceAll(RegExp(r'[,\s]'), ''),
    );
    if (price == null || price <= 0) return null;
    final matched = match.group(0)!;
    final tail = text.length > 12 ? text.substring(text.length - 12) : text;
    var currency = defaultCurrency;
    if (_lbp.hasMatch(matched) || _lbp.hasMatch(tail)) {
      currency = 'LBP';
    } else if (_usd.hasMatch(matched)) {
      currency = 'USD';
    }
    final cleaned = _cleanName(name);
    if (cleaned.isEmpty) return null;
    return (
      row: QuickImportRow(
        name: cleaned,
        price: price,
        currency: defaultCurrency,
        sourceCurrency: currency == defaultCurrency ? null : currency,
        include: currency == defaultCurrency,
      ),
      heading: null,
    );
  }

  /// A whole list: products, each under the last heading seen.
  static List<QuickImportRow> parseList(
    String text, {
    String defaultCurrency = 'USD',
  }) {
    final rows = <QuickImportRow>[];
    var category = '';
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final parsed = parseLine(line, defaultCurrency: defaultCurrency);
      if (parsed == null) continue;
      if (parsed.heading != null) {
        category = parsed.heading!;
        continue;
      }
      rows.add(parsed.row!..category = category);
    }
    return rows;
  }
}
