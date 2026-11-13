import 'catalog_pricing.dart';
import 'package:csv/csv.dart';
import 'package:csv/csv_settings_autodetection.dart';

import 'package:cave_restaurants/core/models/entities.dart';

/// CSV column contract for bulk product import/export on desktop - the
/// same header names mobile's product_csv.dart and web's csvImport.js use,
/// so a file exported from any of the three apps imports into any other.
/// Desktop has one product name (no per-language translations) and no
/// tags/images-by-URL, so it uses the subset of that shared contract that
/// applies here; unrecognized columns in an imported file (e.g. name_ar,
/// tags) are ignored rather than rejected.
const List<String> kProductCsvRequiredColumns = ['name', 'price'];

const List<String> kProductCsvOptionalColumns = [
  'cost_price',
  'discount_price',
  'stock_quantity',
  'sku',
  'barcode',
  'description',
  'category',
  'brand',
  'pricing_method',
  'unit',
  'is_available',
];

List<String> get kProductCsvTemplateColumns => [
  ...kProductCsvRequiredColumns,
  ...kProductCsvOptionalColumns,
];

const _validUnits = {'kg', 'g', 'lb'};

/// UTF-8 BOM - Excel needs it to open a UTF-8 CSV with Arabic/accented
/// text correctly instead of assuming a legacy code page.
const kCsvBom = '﻿';

String generateProductCsvTemplate() {
  final example = <String, String>{
    'name': 'Halloumi Cheese',
    'price': '9.50',
    'cost_price': '6.00',
    'discount_price': '',
    'stock_quantity': '20',
    'sku': 'CHEESE-001',
    'barcode': '00123',
    'description': 'Sold by weight - price is per kg',
    'category': 'Dairy',
    'brand': '',
    'pricing_method': 'weight',
    'unit': 'kg',
    'is_available': 'true',
  };
  return kCsvBom +
      const ListToCsvConverter().convert([
        kProductCsvTemplateColumns,
        kProductCsvTemplateColumns.map((c) => example[c] ?? '').toList(),
      ]);
}

String exportProductsToCsv(
  List<ProductEntity> products, {
  required Map<int, String> categoryNamesById,
  required Map<int, String> brandNamesById,
  required String baseCurrency,
}) {
  // Column-name -> value maps projected through the column list by name,
  // so header and data rows can never drift out of sync.
  if (products.any((p)=>p.currencyCode != baseCurrency)) throw const FormatException('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
  final columns = kProductCsvTemplateColumns;
  final rows = <List<String>>[columns];
  for (final p in products) {
    final values = <String, String>{
      'name': p.name,
      'price': _num(p.sellPrice),
      'cost_price': p.costPrice > 0 ? _num(p.costPrice) : '',
      'discount_price': p.discountPrice != null ? _num(p.discountPrice!) : '',
      'stock_quantity': _num(p.stockQty),
      'sku': p.sku,
      'barcode': p.barcode,
      'description': p.description ?? '',
      'category':
          p.categoryId != null ? categoryNamesById[p.categoryId] ?? '' : '',
      'brand': p.brandId != null ? brandNamesById[p.brandId] ?? '' : '',
      'pricing_method': p.pricingMethod,
      'unit': p.unit ?? '',
      'is_available': p.isActive ? 'true' : 'false',
    };
    rows.add(columns.map((c) => values[c] ?? '').toList());
  }
  return taggedCatalogCsv(const ListToCsvConverter().convert(rows), baseCurrency);
}

/// Whole numbers print without a trailing ".0" (12, not 12.0).
String _num(double v) => v == v.roundToDouble() ? v.toInt().toString() : '$v';

/// One validated CSV row, ready to become a create or an update. Only the
/// cells that were actually filled in are non-null, so an update overlays
/// just those fields onto the existing product instead of blanking the
/// rest (matches web's partial-update import semantics).
class ProductCsvRow {
  const ProductCsvRow({
    required this.rowNumber,
    required this.name,
    this.sellPrice,
    this.costPrice,
    this.discountPrice,
    this.stockQty,
    this.sku,
    this.barcode,
    this.description,
    this.categoryName,
    this.brandName,
    this.pricingMethod,
    this.unit,
    this.isActive,
    this.sourceCurrency,
  });

  /// 1-based row number in the file as a spreadsheet shows it (header is
  /// row 1, first product row 2) - what an error message should point at.
  final int rowNumber;
  final String? sourceCurrency;
  final String name;
  final double? sellPrice;
  final double? costPrice;
  final double? discountPrice;
  final double? stockQty;
  final String? sku;
  final String? barcode;
  final String? description;
  final String? categoryName;
  final String? brandName;
  final String? pricingMethod;
  final String? unit;
  final bool? isActive;
}

class ProductCsvParseResult {
  const ProductCsvParseResult({
    required this.rows,
    required this.errors,
    required this.missingColumns,
  });

  final List<ProductCsvRow> rows;

  /// Per-row problems ("Row 5: price must be a number") - a bad row is
  /// skipped and reported, never silently dropped or half-imported.
  final List<String> errors;

  /// Required headers absent from the file entirely - nothing is imported.
  final List<String> missingColumns;
}

/// Parses + validates CSV text. Pure - no database access - so the rules
/// are testable on their own.
ProductCsvParseResult parseProductCsv(String content, {String? expectedCurrency}) {
  final tagged = catalogCsvInput(content, expectedCurrency);
  final decimalComma = tagged.content.split(RegExp(r'\r?\n')).first.contains(';');
  content = tagged.content;
  // Excel saves "CSV UTF-8" with a leading BOM; it would otherwise stick
  // to the first header and make "name" unrecognizable.
  if (content.startsWith(kCsvBom)) content = content.substring(1);

  final table =
      const CsvToListConverter(
        shouldParseNumbers: false,
        csvSettingsDetector: FirstOccurrenceSettingsDetector(
          eols: ['\r\n', '\n'],
          fieldDelimiters: [',', ';', '\t'],
        ),
      ).convert(content).where((r) => r.isNotEmpty).toList();

  if (table.isEmpty) {
    return ProductCsvParseResult(
      rows: const [],
      errors: const [],
      missingColumns: List.of(kProductCsvRequiredColumns),
    );
  }

  final headers =
      table.first.map((h) => h.toString().trim().toLowerCase()).toList();
  assertCatalogCsvColumns(headers);
  final missing =
      kProductCsvRequiredColumns.where((c) => !headers.contains(c)).toList();
  if (missing.isNotEmpty) {
    return ProductCsvParseResult(
      rows: const [],
      errors: const [],
      missingColumns: missing,
    );
  }

  final rows = <ProductCsvRow>[];
  final errors = <String>[];

  for (var i = 1; i < table.length; i++) {
    final raw = table[i];
    if (raw.every((cell) => cell.toString().trim().isEmpty)) continue;

    final cells = <String, String>{};
    for (var col = 0; col < headers.length && col < raw.length; col++) {
      final v = raw[col].toString().trim();
      if (v.isNotEmpty) cells[headers[col]] = v;
    }

    final rowNumber = i + 1;
    final problems = <String>[];

    double? number(String column, {bool nonNegative = true}) {
      final text = cells[column];
      if (text == null) return null;
      final v = parseCatalogNumber(text, decimalComma: decimalComma);
      if (v == null) {
        problems.add('$column must be a number (got "$text")');
        return null;
      }
      if (nonNegative && v < 0) {
        problems.add('$column can\'t be negative');
        return null;
      }
      return v;
    }

    final name = cells['name'];
    if (name == null) problems.add('name is required');
    final price = number('price');
    if (cells['price'] == null) problems.add('price is required');

    final pricingText = cells['pricing_method']?.toLowerCase();
    if (pricingText != null &&
        pricingText != 'fixed' &&
        pricingText != 'weight') {
      problems.add('pricing_method must be "fixed" or "weight"');
    }
    final isWeight = pricingText == 'weight';

    final unitText = cells['unit']?.toLowerCase();
    if (unitText != null && !_validUnits.contains(unitText)) {
      problems.add('unit must be kg, g or lb');
    }

    bool? isActive;
    final activeText = cells['is_available']?.toLowerCase();
    if (activeText != null) {
      if (const {'true', '1', 'yes'}.contains(activeText)) {
        isActive = true;
      } else if (const {'false', '0', 'no'}.contains(activeText)) {
        isActive = false;
      } else {
        problems.add('is_available must be true or false');
      }
    }

    final cost = number('cost_price');
    final discount = number('discount_price');
    final stock = number('stock_quantity', nonNegative: false);

    if (price != null &&
        discount != null &&
        discount > 0 &&
        discount >= price) {
      problems.add('discount_price must be less than price');
    }

    if (problems.isNotEmpty) {
      errors.add('Row $rowNumber: ${problems.join('; ')}');
      continue;
    }

    rows.add(
      ProductCsvRow(
        rowNumber: rowNumber,
        sourceCurrency: tagged.currency ?? expectedCurrency,
        name: name!,
        sellPrice: price,
        costPrice: cost,
        discountPrice: discount,
        stockQty: stock,
        sku: cells['sku'],
        barcode: cells['barcode'],
        description: cells['description'],
        categoryName: cells['category'],
        brandName: cells['brand'],
        pricingMethod: pricingText,
        unit: isWeight ? (unitText ?? 'kg') : unitText,
        isActive: isActive,
      ),
    );
  }

  return ProductCsvParseResult(
    rows: rows,
    errors: errors,
    missingColumns: const [],
  );
}
