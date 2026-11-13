/// Active catalog amounts inherit shop currency. Legacy labels only quarantine unresolved amounts.
const catalogPricingProtocol = 'shop-default-v1';
String inheritedCatalogCurrency(String? value, String base) =>
    value == null || value.isEmpty ? base : value.trim().toUpperCase();
bool catalogCurrencyCompatible(Map<String, dynamic> product, String base) {
  final currency = product['currency'];
  if (currency != null && currency != '' && currency != base) return false;
  final variants = product['variations'];
  if (variants == null) return true;
  return variants is List &&
      variants.every(
        (v) =>
            v is Map &&
            (v['currency'] == null ||
                v['currency'] == '' ||
                v['currency'] == base),
      );
}

Map<String, dynamic> inheritedCatalogFields(Map<String, dynamic> source) {
  final result = Map<String, dynamic>.from(source)..remove('currency');
  if (result['variations'] is List) {
    result['variations'] =
        (result['variations'] as List)
            .map(
              (v) =>
                  v is Map
                      ? (Map<String, dynamic>.from(v)..remove('currency'))
                      : v,
            )
            .toList();
  }
  return result;
}

({String content, String? currency}) catalogCsvInput(
  String content,
  String? expectedCurrency,
) {
  content = content.replaceFirst(RegExp(r'^\uFEFF'), '');
  final match = RegExp(
    r'^# cave-catalog-v1 currency=([A-Z]{3})\r?\n',
  ).firstMatch(content);
  final currency = match?.group(1);
  if (currency != null && currency != expectedCurrency) {
    throw const FormatException('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
  }
  return (
    content: match == null ? content : content.substring(match.end),
    currency: currency,
  );
}

bool catalogCsvNeedsConfirmation(String content) =>
    !content
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .startsWith('# cave-catalog-v1 currency=');
void assertCatalogCsvColumns(Iterable<String> headers) {
  if (headers.any(
    (key) => const [
      'currency',
      'currency_code',
      'currency code',
      'العملة',
    ].contains(key),
  )) {
    throw const FormatException('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
  }
}

String taggedCatalogCsv(String content, String base) =>
    '\uFEFF# cave-catalog-v1 currency=$base\n${content.replaceFirst(RegExp(r'^\uFEFF'), '')}';
double? parseCatalogNumber(String text, {bool decimalComma = false}) {
  const ar = '٠١٢٣٤٥٦٧٨٩', fa = '۰۱۲۳۴۵۶۷۸۹';
  text =
      text
          .replaceAllMapped(RegExp('[٠-٩]'), (m) => '${ar.indexOf(m[0]!)}')
          .replaceAllMapped(RegExp('[۰-۹]'), (m) => '${fa.indexOf(m[0]!)}')
          .replaceAll('٫', '.')
          .replaceAll('٬', ',')
          .trim();
  if (decimalComma && RegExp(r'^-?\d+,\d+$').hasMatch(text)) {
    text = text.replaceAll(',', '.');
  }
  if (text.contains(',') &&
      !RegExp(r'^-?\d{1,3}(,\d{3})*(\.\d+)?$').hasMatch(text)) {
    return null;
  }
  text = text.replaceAll(',', '');
  return RegExp(r'^-?\d+(\.\d+)?$').hasMatch(text)
      ? double.tryParse(text)
      : null;
}
