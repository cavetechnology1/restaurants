import 'dart:io';
import 'dart:math' show min;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/models/entities.dart';

// ── Enums & Config ────────────────────────────────────────────────────────────

enum BarcodeLabelSize {
  small, // 38 × 25 mm — tiny thermal label
  medium, // 57 × 32 mm — standard thermal label
  large, // 80 × 40 mm — wide thermal label
  a4Sheet, // A4 — 3×10 grid, 30 labels per page
}

enum BarcodeSymbology { code128, qrCode }

class BarcodeLabelConfig {
  const BarcodeLabelConfig({
    this.size = BarcodeLabelSize.medium,
    this.symbology = BarcodeSymbology.code128,
    this.showName = true,
    this.showPrice = true,
    this.showSku = false,
    this.showShopName = false,
    this.copies = 1,
  });

  final BarcodeLabelSize size;
  final BarcodeSymbology symbology;
  final bool showName;
  final bool showPrice;
  final bool showSku;
  final bool showShopName;
  final int copies;

  BarcodeLabelConfig copyWith({
    BarcodeLabelSize? size,
    BarcodeSymbology? symbology,
    bool? showName,
    bool? showPrice,
    bool? showSku,
    bool? showShopName,
    int? copies,
  }) => BarcodeLabelConfig(
    size: size ?? this.size,
    symbology: symbology ?? this.symbology,
    showName: showName ?? this.showName,
    showPrice: showPrice ?? this.showPrice,
    showSku: showSku ?? this.showSku,
    showShopName: showShopName ?? this.showShopName,
    copies: copies ?? this.copies,
  );
}

// ── Service ───────────────────────────────────────────────────────────────────

class BarcodeLabelService {
  // Physical label sizes (width × height)
  static const _sizes = {
    BarcodeLabelSize.small: (38.0, 25.0),
    BarcodeLabelSize.medium: (57.0, 32.0),
    BarcodeLabelSize.large: (80.0, 40.0),
  };

  // A4 sheet layout: 3 columns × 10 rows = 30 labels
  // Each label cell: 63.5 × 29.7 mm (accounts for 10mm margins)
  static const _a4LabelWidth = 63.5;
  static const _a4LabelHeight = 29.7;
  static const _a4LabelsPerRow = 3;
  static const _a4LabelsPerCol = 10;
  static const _a4LabelsPerPage = _a4LabelsPerRow * _a4LabelsPerCol;

  Future<pw.Font> _loadFont() async {
    final data = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
    return pw.Font.ttf(data);
  }

  Future<pw.Font> _loadArabicFont() async {
    final data = await rootBundle.load(
      'assets/fonts/NotoNaskhArabic-Regular.ttf',
    );
    return pw.Font.ttf(data);
  }

  /// Returns true if [text] contains any Arabic/Hebrew script characters.
  static bool _hasRtlChars(String text) {
    // Arabic block U+0600–U+06FF, Arabic Supplement U+0750–U+077F
    return text.runes.any(
      (c) =>
          (c >= 0x0600 && c <= 0x06FF) ||
          (c >= 0x0750 && c <= 0x077F) ||
          (c >= 0xFB50 && c <= 0xFDFF) ||
          (c >= 0xFE70 && c <= 0xFEFF),
    );
  }

  PdfPageFormat _pageFormat(BarcodeLabelSize size) {
    if (size == BarcodeLabelSize.a4Sheet) return PdfPageFormat.a4;
    final (w, h) = _sizes[size]!;
    return PdfPageFormat(w * PdfPageFormat.mm, h * PdfPageFormat.mm);
  }

  /// The barcode value to encode: barcode → sku → product id fallback.
  String _codeValue(ProductEntity p) {
    if (p.barcode.isNotEmpty) return p.barcode;
    if (p.sku.isNotEmpty) return p.sku;
    return '${p.id}';
  }

  pw.Widget _barcodeWidget(
    String data,
    BarcodeSymbology symbology, {
    double? width,
    double? height,
  }) {
    return pw.BarcodeWidget(
      barcode:
          symbology == BarcodeSymbology.qrCode
              ? pw.Barcode.qrCode()
              : pw.Barcode.code128(),
      data: data,
      // Only show text under linear barcodes (not QR)
      drawText: symbology != BarcodeSymbology.qrCode,
      textStyle: const pw.TextStyle(fontSize: 6),
      width: width,
      height: height,
    );
  }

  /// Builds a single label cell widget.
  pw.Widget _labelCell(
    ProductEntity product,
    BarcodeLabelConfig cfg,
    String currency,
    String shopName,
    pw.Font font,
    pw.Font arabicFont,
    double cellW,
    double cellH,
  ) {
    final code = _codeValue(product);
    const pad = 1.5;

    // Reserve vertical space for text rows
    double textH = 0;
    if (cfg.showShopName) textH += 7;
    if (cfg.showName) textH += 9;
    if (cfg.showPrice) textH += 9;
    if (cfg.showSku && product.sku.isNotEmpty) textH += 7;

    final barcodeH = ((cellH - textH - pad * 2) * PdfPageFormat.mm).clamp(
      8.0,
      120.0,
    );

    return pw.Container(
      width: cellW * PdfPageFormat.mm,
      height: cellH * PdfPageFormat.mm,
      padding: pw.EdgeInsets.all(pad * PdfPageFormat.mm),
      child: pw.Column(
        mainAxisAlignment: pw.MainAxisAlignment.center,
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          if (cfg.showShopName)
            pw.Text(
              shopName,
              style: pw.TextStyle(
                font: _hasRtlChars(shopName) ? arabicFont : font,
                fontFallback: [arabicFont, font],
                fontSize: 6,
                color: PdfColors.grey600,
              ),
              textAlign: pw.TextAlign.center,
              maxLines: 1,
              overflow: pw.TextOverflow.clip,
            ),
          if (cfg.showName)
            pw.Text(
              product.name,
              style: pw.TextStyle(
                font: _hasRtlChars(product.name) ? arabicFont : font,
                fontFallback: [arabicFont, font],
                fontSize: 7,
              ),
              textAlign: pw.TextAlign.center,
              maxLines: 1,
              overflow: pw.TextOverflow.clip,
            ),
          pw.SizedBox(height: 1 * PdfPageFormat.mm),
          _barcodeWidget(code, cfg.symbology, height: barcodeH),
          if (cfg.showPrice) ...[
            pw.SizedBox(height: 1 * PdfPageFormat.mm),
            pw.Text(
              product.isWeightBased
                  ? '${formatMoney(product.sellPrice, null, code: currency, withSymbol: false)} $currency / ${product.unit ?? 'kg'}'
                  : '${formatMoney(product.sellPrice, null, code: currency, withSymbol: false)} $currency',
              style: pw.TextStyle(
                font: font,
                fontSize: 7,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
          if (cfg.showSku && product.sku.isNotEmpty)
            pw.Text(
              product.sku,
              style: pw.TextStyle(
                font: font,
                fontSize: 6,
                color: PdfColors.grey700,
              ),
            ),
        ],
      ),
    );
  }

  /// Generates the label PDF bytes.
  Future<Uint8List> buildLabelsPdf({
    required ProductEntity product,
    required BarcodeLabelConfig config,
    required String currency,
    String shopName = '',
  }) async {
    final font = await _loadFont();
    final arabicFont = await _loadArabicFont();
    final doc = pw.Document();

    if (config.size == BarcodeLabelSize.a4Sheet) {
      // ── A4 grid layout ────────────────────────
      final pages = (config.copies / _a4LabelsPerPage).ceil();

      for (int page = 0; page < pages; page++) {
        final start = page * _a4LabelsPerPage;
        final count = min(config.copies - start, _a4LabelsPerPage);

        doc.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.symmetric(
              horizontal: 10 * PdfPageFormat.mm,
              vertical: 10 * PdfPageFormat.mm,
            ),
            build: (pw.Context ctx) {
              final labels = List.generate(count, (_) {
                return pw.Container(
                  width: _a4LabelWidth * PdfPageFormat.mm,
                  height: _a4LabelHeight * PdfPageFormat.mm,
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey400, width: 0.3),
                  ),
                  child: _labelCell(
                    product,
                    config,
                    currency,
                    shopName,
                    font,
                    arabicFont,
                    _a4LabelWidth,
                    _a4LabelHeight,
                  ),
                );
              });

              // Pad with empty cells to complete the last row
              while (labels.length % _a4LabelsPerRow != 0) {
                labels.add(
                  pw.Container(
                    width: _a4LabelWidth * PdfPageFormat.mm,
                    height: _a4LabelHeight * PdfPageFormat.mm,
                  ),
                );
              }

              return pw.Wrap(children: labels);
            },
          ),
        );
      }
    } else {
      // ── Thermal label — one per page ─────────
      final format = _pageFormat(config.size);
      final (labelW, labelH) = _sizes[config.size]!;

      for (int i = 0; i < config.copies; i++) {
        doc.addPage(
          pw.Page(
            pageFormat: format,
            margin: pw.EdgeInsets.zero,
            build:
                (pw.Context ctx) => _labelCell(
                  product,
                  config,
                  currency,
                  shopName,
                  font,
                  arabicFont,
                  labelW,
                  labelH,
                ),
          ),
        );
      }
    }

    return doc.save();
  }

  /// Prints labels directly or via the system print dialog.
  Future<bool> printLabels({
    required ProductEntity product,
    required BarcodeLabelConfig config,
    required String currency,
    String shopName = '',
    String? preferredPrinterName,
  }) async {
    try {
      final bytes = await buildLabelsPdf(
        product: product,
        config: config,
        currency: currency,
        shopName: shopName,
      );
      final format = _pageFormat(config.size);
      final name = 'Labels_${product.name}';

      if (preferredPrinterName != null && preferredPrinterName.isNotEmpty) {
        final printers = await Printing.listPrinters();
        final preferred =
            printers
                .where((p) => p.name == preferredPrinterName)
                .cast<Printer?>()
                .firstOrNull;
        if (preferred != null) {
          return await Printing.directPrintPdf(
            printer: preferred,
            onLayout: (_) async => bytes,
            name: name,
            format: format,
          );
        }
      }

      // Fall back to system print dialog
      return await Printing.layoutPdf(
        onLayout: (_) async => bytes,
        name: name,
        format: format,
      );
    } catch (_) {
      return false;
    }
  }

  /// Saves labels PDF to a temp file and returns the path.
  Future<String?> saveLabelsPdf({
    required ProductEntity product,
    required BarcodeLabelConfig config,
    required String currency,
    String shopName = '',
  }) async {
    try {
      final bytes = await buildLabelsPdf(
        product: product,
        config: config,
        currency: currency,
        shopName: shopName,
      );
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/labels_${product.id}_${DateTime.now().millisecondsSinceEpoch}.pdf';
      await File(path).writeAsBytes(bytes);
      return path;
    } catch (_) {
      return null;
    }
  }
}
