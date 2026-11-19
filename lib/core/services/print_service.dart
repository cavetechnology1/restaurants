import 'package:cave_restaurants/core/utils/order_date_time.dart';
import 'isolated_beta_runtime.dart';
import 'dart:io';
import 'dart:convert';
import 'preferences_service.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/saved_receipt_money.dart';
import 'package:cave_restaurants/core/utils/script_runs.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum ReceiptPhysicalOutcome { notAttempted, submitted, unknown }

class ReceiptOutputResult {
  const ReceiptOutputResult(
    this.physical, {
    this.reason,
    this.pdfPath,
    this.imagePath,
    this.invalidRecordedAmounts = false,
  });
  final ReceiptPhysicalOutcome physical;
  final bool invalidRecordedAmounts;
  final String? reason, pdfPath, imagePath;
  bool get submitted => physical == ReceiptPhysicalOutcome.submitted;
  bool get hasExport => pdfPath != null || imagePath != null;
  String messageFor(bool arabic) =>
      invalidRecordedAmounts
          ? (arabic
              ? 'لا يمكن طباعة مبالغ مسجّلة غير صالحة. راجع البيع المحفوظ.'
              : 'Cannot print invalid recorded amounts. Review the saved sale.')
          : IsolatedBetaRuntime.enabled &&
              reason == 'Isolated beta local output only'
          ? (arabic
              ? (hasExport
                  ? 'نسخة بيتا المعزولة: تم حفظ ملفات محلية فقط؛ لم تُرسل مهمة إلى طابعة.'
                  : 'نسخة بيتا المعزولة: تعذر حفظ الملفات المحلية؛ لم تُرسل مهمة إلى طابعة.')
              : message)
          : !arabic
          ? message
          : switch (physical) {
            ReceiptPhysicalOutcome.submitted =>
              'أرسلت المهمة إلى الطابعة؛ خروج الورق غير مؤكد.',
            ReceiptPhysicalOutcome.unknown =>
              'نتيجة الطباعة غير معروفة. افحص الطابعة قبل إعادة الطباعة يدوياً.',
            ReceiptPhysicalOutcome.notAttempted =>
              'لم ترسل مهمة للطابعة. تحقق من الطابعة المحددة.',
          };
  String get message =>
      invalidRecordedAmounts
          ? 'Cannot print invalid recorded amounts. Review the saved sale.'
          : IsolatedBetaRuntime.enabled &&
              reason == 'Isolated beta local output only'
          ? (hasExport
              ? 'Isolated beta: local files saved only; no printer submission.'
              : 'Isolated beta: local files could not be saved; no printer submission.')
          : switch (physical) {
            ReceiptPhysicalOutcome.submitted =>
              'Submitted to printer; paper is not confirmed.',
            ReceiptPhysicalOutcome.unknown =>
              'Printer outcome unknown. Check the printer before any manual reprint.',
            ReceiptPhysicalOutcome.notAttempted =>
              'No printer submission. Check the selected printer.',
          };
}

class ReceiptPrinterSelection {
  const ReceiptPrinterSelection({this.id, this.name});
  final String? id, name;
  static const key = 'receipt_printer_selection_v1';
  static Future<ReceiptPrinterSelection> read(PreferencesService prefs) async {
    final saved = await prefs.getString(key);
    if (saved == null) {
      final name = await prefs.getString('preferred_printer_name');
      return ReceiptPrinterSelection(
        name: name == null || name.isEmpty ? null : name,
      );
    }
    final value = jsonDecode(saved);
    if (value is! Map ||
        value['version'] != 1 ||
        !['auto', 'selected'].contains(value['mode'])) {
      throw StateError('Invalid saved printer selection');
    }
    if (value['mode'] == 'auto') {
      if (value['id'] != null || value['name'] != null) {
        throw StateError('Ambiguous Auto printer selection');
      }
      return const ReceiptPrinterSelection();
    }
    final id = value['id'], name = value['name'];
    if (id is! String ||
        id.trim().isEmpty ||
        id.length > 512 ||
        id.contains('\u0000') ||
        name is! String ||
        name.length > 512) {
      throw StateError('Invalid selected printer');
    }
    return ReceiptPrinterSelection(id: id, name: name);
  }

  String encode() => jsonEncode(
    id == null && name == null
        ? {'version': 1, 'mode': 'auto'}
        : {'version': 1, 'mode': 'selected', 'id': id, 'name': name},
  );
}

class ReceiptTexts {
  final String tel;
  final String taxId;
  final String receipt;
  final String date;
  final String customer;
  final String item;
  final String qty;
  final String price;
  final String total;
  final String subtotal;
  final String discount;
  final String tax;
  final String serviceCharge;
  final String totalCaps;
  final String paid;
  final String due;
  final String tendered;
  final String change;
  final String thankYou;
  final bool isRtl;

  /// Label per stored payment method ('cash', 'card', 'whish', 'due', 'mixed').
  final Map<String, String> paymentMethods;
  final String missingCurrencyLabel;
  final String rawAmountsNotice;
  final String missingCurrencyNotice;
  final String unqualifiedTenderNotice;

  const ReceiptTexts({
    this.tel = 'Tel',
    this.taxId = 'Tax ID',
    this.receipt = 'Receipt',
    this.date = 'Date',
    this.customer = 'Customer',
    this.item = 'Item',
    this.qty = 'Qty',
    this.price = 'Price',
    this.total = 'Total',
    this.subtotal = 'Subtotal',
    this.discount = 'Discount',
    this.tax = 'Tax',
    this.serviceCharge = 'Service charge',
    this.totalCaps = 'TOTAL',
    this.paid = 'Paid',
    this.due = 'Due',
    this.tendered = 'Tendered',
    this.change = 'Change',
    this.thankYou = 'Thank you!',
    this.isRtl = false,
    this.missingCurrencyLabel = 'Currency not recorded',
    this.rawAmountsNotice =
        'Raw recorded amounts shown. Review saved currency or precision.',
    this.missingCurrencyNotice =
        'Currency not recorded. Amounts use the saved precision.',
    this.unqualifiedTenderNotice =
        'Tender amounts without saved currency precision are shown as recorded.',
    this.paymentMethods = const {
      'cash': 'CASH',
      'card': 'CARD',
      'whish': 'WHISH',
      'due': 'DUE',
      'mixed': 'CASH - MIXED CURRENCY',
    },
  });
}

class ShiftReportTexts {
  final String reportTitle;
  final String shift;
  final String cashier;
  final String openedAt;
  final String closedAt;
  final String openingCash;
  final String cashSales;
  final String cashDuePayments;
  final String expectedCash;
  final String actualCash;
  final String difference;
  final String notes;
  final String thankYou;
  final bool isRtl;

  const ShiftReportTexts({
    this.reportTitle = 'Shift Report',
    this.shift = 'Shift',
    this.cashier = 'Cashier',
    this.openedAt = 'Opened At',
    this.closedAt = 'Closed At',
    this.openingCash = 'Opening Cash',
    this.cashSales = 'Cash Sales',
    this.cashDuePayments = 'Cash Due Payments',
    this.expectedCash = 'Expected Cash',
    this.actualCash = 'Actual Cash',
    this.difference = 'Difference',
    this.notes = 'Notes',
    this.thankYou = 'Thank you!',
    this.isRtl = false,
  });
}

class StatementTexts {
  final String title;
  final String customerLabel;
  final String phoneLabel;
  final String totalOutstanding;
  final String receipt;
  final String date;
  final String total;
  final String paid;
  final String due;
  final bool isRtl;

  const StatementTexts({
    this.title = 'Customer Statement',
    this.customerLabel = 'Customer',
    this.phoneLabel = 'Phone',
    this.totalOutstanding = 'Total Outstanding',
    this.receipt = 'Receipt',
    this.date = 'Date',
    this.total = 'Total',
    this.paid = 'Paid',
    this.due = 'Due',
    this.isRtl = false,
  });
}

/// Generates and prints thermal-style receipts via the OS print dialog,
/// network ESC/POS, or PDF export.
class PrintService {
  ShopBranch? _receiptBranch(OrderEntity sale) =>
      sale.branchId == null
          ? null
          : ShopBranch(
            id: sale.branchId!,
            nameEn: sale.branchName ?? '',
            address: sale.branchAddress ?? '',
            phone: sale.branchPhone ?? '',
          );
  bool lastUsedFallback = false;
  String? lastFallbackPdfPath;
  String? lastFallbackImagePath;

  static const _brandName = 'Cave Restaurants';
  static const _brandWebsite = 'www.cave.technology';
  static const _brandEmail = 'info@cave.technology';

  // Full 80 mm roll — no internal margins so the OS/printer driver centres
  // the content on the physical paper rather than treating the page as a
  // narrower 72 mm sheet (the default roll80 width) and shifting it sideways.
  static const _receipt80Format = PdfPageFormat(
    80 * PdfPageFormat.mm,
    double.infinity,
    marginAll: 0,
  );
  static Future<(pw.Font, pw.Font, pw.Font, pw.Font)>? _fontsFuture;

  Future<(pw.Font, pw.Font, pw.Font, pw.Font)> _loadPdfFonts() {
    _fontsFuture ??= () async {
      try {
        final arabicRegularData = await rootBundle.load(
          'assets/fonts/NotoNaskhArabic-Regular.ttf',
        );
        final arabicBoldData = await rootBundle.load(
          'assets/fonts/NotoNaskhArabic-Bold.ttf',
        );
        final latinRegularData = await rootBundle.load(
          'assets/fonts/NotoSans-Regular.ttf',
        );
        final latinBoldData = await rootBundle.load(
          'assets/fonts/NotoSans-Bold.ttf',
        );

        final arabicRegular = pw.Font.ttf(arabicRegularData);
        final arabicBold = pw.Font.ttf(arabicBoldData);
        final latinRegular = pw.Font.ttf(latinRegularData);
        final latinBold = pw.Font.ttf(latinBoldData);

        return (arabicRegular, arabicBold, latinRegular, latinBold);
      } catch (_) {
        return (
          pw.Font.helvetica(),
          pw.Font.helveticaBold(),
          pw.Font.helvetica(),
          pw.Font.helveticaBold(),
        );
      }
    }();
    return _fontsFuture!;
  }

  Future<pw.MemoryImage?> _loadThermalBrandingLogo() async {
    try {
      final data = await rootBundle.load('assets/images/cave_restaurants_thermal.png');
      return pw.MemoryImage(data.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  bool _isThermalPrinter(Printer printer) {
    final name = printer.name.toLowerCase();
    return name.contains('thermal') ||
        name.contains('receipt') ||
        name.contains('pos') ||
        name.contains('80mm') ||
        name.contains('58mm') ||
        name.contains('epson tm') ||
        name.contains('star tsp') ||
        name.contains('xprinter') ||
        name.contains('xp-') ||
        name.contains('bixolon') ||
        name.contains('citizen ct') ||
        name.contains('sewoo');
  }

  Future<({String? pdfPath, String? imagePath})> _saveFallbackFiles(
    Uint8List pdfBytes,
    String receiptNumber,
  ) => saveReceiptFallbackFiles(pdfBytes, receiptNumber);

  /// The actual local fallback writer. Optional clock/raster seams permit owned
  /// synthetic tests without a printer or native raster operation.
  Future<({String? pdfPath, String? imagePath})> saveReceiptFallbackFiles(
    Uint8List pdfBytes,
    String receiptNumber, {
    int Function()? timestamp,
    Future<Uint8List> Function(Uint8List)? rasterize,
  }) async {
    try {
      // A direct early call must not reach the old eagerly-creating provider.
      IsolatedBetaRuntime.requireReady();
      final dir = await getApplicationSupportDirectory();
      final receiptsDir = Directory(p.join(dir.path, 'receipts'));
      final safeName = _sanitizeFileName(receiptNumber);
      final stamp = timestamp?.call() ?? DateTime.now().millisecondsSinceEpoch;
      final pdfPath = p.join(
        receiptsDir.path,
        'receipt_${safeName}_$stamp.pdf',
      );
      final pngPath = p.join(
        receiptsDir.path,
        'receipt_${safeName}_$stamp.png',
      );
      // Preflight both outputs before even the first directory/file write.
      // A linked PNG must not leave a newly written PDF behind.
      await IsolatedBetaRuntime.guardOwnedPath(receiptsDir.path);
      await IsolatedBetaRuntime.guardOwnedPath(pdfPath);
      await IsolatedBetaRuntime.guardOwnedPath(pngPath);
      if (!receiptsDir.existsSync()) {
        receiptsDir.createSync(recursive: true);
      }
      await IsolatedBetaRuntime.guardOwnedPath(pdfPath);
      await File(pdfPath).writeAsBytes(pdfBytes, flush: true);
      String? imagePath;
      try {
        final Uint8List pngBytes;
        if (rasterize != null) {
          pngBytes = await rasterize(pdfBytes);
        } else {
          final raster =
              await Printing.raster(pdfBytes, pages: const [0], dpi: 96).first;
          pngBytes = await raster.toPng();
        }
        await IsolatedBetaRuntime.guardOwnedPath(pngPath);
        await File(pngPath).writeAsBytes(pngBytes, flush: true);
        imagePath = pngPath;
      } catch (_) {
        imagePath = null;
      }
      return (pdfPath: pdfPath, imagePath: imagePath);
    } catch (_) {
      return (pdfPath: null, imagePath: null);
    }
  }

  String _sanitizeFileName(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final char = String.fromCharCode(rune);
      final isDigit = rune >= 48 && rune <= 57;
      final isUpper = rune >= 65 && rune <= 90;
      final isLower = rune >= 97 && rune <= 122;
      final isSafeSymbol = char == '_' || char == '-';
      if (isDigit || isUpper || isLower || isSafeSymbol) {
        buffer.write(char);
      } else {
        buffer.write('_');
      }
    }
    final normalized = buffer.toString().replaceAll('__', '_');
    if (normalized.isEmpty) return 'receipt';
    return normalized;
  }

  /// Check if printing is available on this platform.
  Future<bool> isPrintingAvailable() async {
    try {
      final printers = await Printing.listPrinters();
      return printers.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Resolve the best available printer: preferred by name → thermal auto-detect → null.
  Future<Printer?> _resolvePrinter(String? preferredPrinterName) async {
    final printers = await Printing.listPrinters();
    if (preferredPrinterName != null && preferredPrinterName.isNotEmpty) {
      final preferred =
          printers
              .where((p) => p.name == preferredPrinterName)
              .cast<Printer?>()
              .firstOrNull;
      if (preferred != null) return preferred;
    }
    return printers.where(_isThermalPrinter).cast<Printer?>().firstOrNull;
  }

  /// Print a short test page to verify the selected printer.
  Future<bool> printTestPage({String? preferredPrinterName}) async =>
      (await printTestPageResult(
        preferredPrinterName: preferredPrinterName,
      )).submitted;
  Future<ReceiptOutputResult> printTestPageResult({
    String? preferredPrinterName,
    String? preferredPrinterId,
    bool Function()? authorizeOutput,
  }) async {
    lastUsedFallback = false;
    lastFallbackPdfPath = null;
    lastFallbackImagePath = null;

    final (_, _, latinRegular, latinBold) = await _loadPdfFonts();
    final doc = pw.Document();
    final now = DateTime.now().toString().substring(0, 19);
    doc.addPage(
      pw.Page(
        pageFormat: _receipt80Format,
        build:
            (_) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Text(
                  'Cave Restaurants',
                  style: pw.TextStyle(font: latinBold, fontSize: 16),
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'Test Print',
                  style: pw.TextStyle(font: latinRegular, fontSize: 12),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  now,
                  style: pw.TextStyle(font: latinRegular, fontSize: 9),
                ),
                pw.SizedBox(height: 6),
                pw.Divider(),
                pw.Text(
                  'Printer is working correctly.',
                  style: pw.TextStyle(font: latinRegular, fontSize: 9),
                ),
              ],
            ),
      ),
    );
    final pdfBytes = await doc.save();

    return _emitReceipt(
      pdfBytes,
      'Cave-Restaurants-Test',
      preferredPrinterName: preferredPrinterName,
      preferredPrinterId: preferredPrinterId,
      authorizeOutput: authorizeOutput,
      allowOsPrintFallback: true,
      exportName: null,
    );
  }

  /// Print receipt for a completed sale.
  Future<bool> printReceipt({
    required OrderEntity sale,
    required List<OrderItemEntity> items,
    required ShopProfile shop,
    List<OrderTenderEntity> tenders = const [],
    String? customerName,
    ReceiptSettings? receiptSettings,
    ReceiptTexts? receiptTexts,
    String? preferredPrinterName,
    bool allowOsPrintFallback = true,
    bool Function()? authorizeOutput,
  }) async =>
      (await printReceiptResult(
        sale: sale,
        items: items,
        shop: shop,
        tenders: tenders,
        customerName: customerName,
        receiptSettings: receiptSettings,
        receiptTexts: receiptTexts,
        preferredPrinterName: preferredPrinterName,
        allowOsPrintFallback: allowOsPrintFallback,
        authorizeOutput: authorizeOutput,
      )).submitted;

  Future<ReceiptOutputResult> printReceiptResult({
    required OrderEntity sale,
    required List<OrderItemEntity> items,
    required ShopProfile shop,
    List<OrderTenderEntity> tenders = const [],
    String? customerName,
    ReceiptSettings? receiptSettings,
    ReceiptTexts? receiptTexts,
    String? preferredPrinterName,
    String? preferredPrinterId,
    bool allowOsPrintFallback = true,
    bool Function()? authorizeOutput,
  }) async {
    lastUsedFallback = false;
    lastFallbackPdfPath = null;
    lastFallbackImagePath = null;

    final recorded = SavedReceiptMoney(
      sale: sale,
      items: items,
      tenders: tenders,
    );
    if (!recorded.valid) {
      return const ReceiptOutputResult(
        ReceiptPhysicalOutcome.notAttempted,
        reason: 'Invalid recorded receipt amounts',
        invalidRecordedAmounts: true,
      );
    }
    final rSettings = receiptSettings ?? await ReceiptSettingsService().load();
    final fonts = await _loadPdfFonts();
    final logo = await _loadThermalBrandingLogo();
    final doc = _buildReceiptPdf(
      sale: sale,
      items: recorded.items,
      shop: shop,
      tenders: recorded.tenders,
      customerName: customerName,
      rs: rSettings,
      fonts: fonts,
      texts: receiptTexts ?? const ReceiptTexts(),
      brandingLogo: logo,
      recorded: recorded,
      branch: _receiptBranch(sale),
    );
    final pdfBytes = await doc.save();

    return _emitReceipt(
      pdfBytes,
      'Receipt-${sale.receiptNumber}',
      preferredPrinterName: preferredPrinterName,
      preferredPrinterId: preferredPrinterId,
      authorizeOutput: authorizeOutput,
      allowOsPrintFallback: allowOsPrintFallback,
      exportName: sale.receiptNumber,
    );
  }

  Future<ReceiptOutputResult> _emitReceipt(
    Uint8List bytes,
    String title, {
    String? preferredPrinterName,
    String? preferredPrinterId,
    required bool allowOsPrintFallback,
    bool Function()? authorizeOutput,
    String? exportName,
  }) async {
    if (IsolatedBetaRuntime.enabled) {
      if (authorizeOutput != null && !authorizeOutput()) {
        return const ReceiptOutputResult(
          ReceiptPhysicalOutcome.notAttempted,
          reason: 'Session changed',
        );
      }
      String? pdfPath, imagePath;
      if (exportName != null) {
        final saved = await _saveFallbackFiles(bytes, exportName);
        pdfPath = saved.pdfPath;
        imagePath = saved.imagePath;
      }
      lastFallbackPdfPath = pdfPath;
      lastFallbackImagePath = imagePath;
      lastUsedFallback = pdfPath != null || imagePath != null;
      return ReceiptOutputResult(
        ReceiptPhysicalOutcome.notAttempted,
        reason: 'Isolated beta local output only',
        pdfPath: pdfPath,
        imagePath: imagePath,
      );
    }
    var physical = ReceiptPhysicalOutcome.notAttempted;
    String? reason;
    final explicit =
        (preferredPrinterId?.isNotEmpty ?? false) ||
        (preferredPrinterName?.isNotEmpty ?? false);
    Printer? printer;
    var resolved = false;
    try {
      final devices = await Printing.listPrinters();
      final matching =
          explicit
              ? devices
                  .where(
                    (p) =>
                        preferredPrinterId?.isNotEmpty == true
                            ? p.url == preferredPrinterId
                            : p.name == preferredPrinterName,
                  )
                  .toList()
              : devices
                  .where((p) => p.isAvailable && _isThermalPrinter(p))
                  .take(1)
                  .toList();
      if (explicit && (matching.length != 1 || !matching.single.isAvailable)) {
        reason = 'Selected printer is missing, ambiguous or unavailable';
      } else {
        printer = matching.firstOrNull;
        resolved = true;
      }
    } catch (_) {
      reason = 'Printer discovery failed';
    }
    if (authorizeOutput != null && !authorizeOutput()) {
      return const ReceiptOutputResult(
        ReceiptPhysicalOutcome.notAttempted,
        reason: 'Session changed',
      );
    }
    if (printer != null) {
      physical = ReceiptPhysicalOutcome.unknown;
      try {
        final ok = await Printing.directPrintPdf(
          printer: printer,
          onLayout: (_) async => bytes,
          name: title,
          format: _receipt80Format,
        );
        if (ok) {
          return const ReceiptOutputResult(ReceiptPhysicalOutcome.submitted);
        }
      } catch (_) {}
      reason = 'Direct output was not confirmed';
    }
    if (authorizeOutput != null && !authorizeOutput()) {
      return ReceiptOutputResult(physical, reason: 'Session changed');
    }
    String? pdfPath, imagePath;
    if (exportName != null) {
      final saved = await _saveFallbackFiles(bytes, exportName);
      pdfPath = saved.pdfPath;
      imagePath = saved.imagePath;
      lastUsedFallback = pdfPath != null || imagePath != null;
      lastFallbackPdfPath = pdfPath;
      lastFallbackImagePath = imagePath;
    }
    // Intentional Auto may use one OS dialog only if no direct output occurred.
    if (physical == ReceiptPhysicalOutcome.notAttempted &&
        !explicit &&
        resolved &&
        allowOsPrintFallback &&
        pdfPath == null &&
        imagePath == null) {
      if (authorizeOutput != null && !authorizeOutput()) {
        return const ReceiptOutputResult(
          ReceiptPhysicalOutcome.notAttempted,
          reason: 'Session changed',
        );
      }
      try {
        final ok = await Printing.layoutPdf(
          onLayout: (_) async => bytes,
          name: title,
          format: _receipt80Format,
        );
        physical =
            ok
                ? ReceiptPhysicalOutcome.submitted
                : ReceiptPhysicalOutcome.unknown;
        reason = ok ? null : 'Dialog output not confirmed';
      } catch (_) {
        physical = ReceiptPhysicalOutcome.unknown;
        reason = 'Dialog output unknown';
      }
    }
    return ReceiptOutputResult(
      physical,
      reason: reason,
      pdfPath: pdfPath,
      imagePath: imagePath,
    );
  }

  /// Export receipt to bytes (for file save / share).
  Future<Uint8List> receiptPdfBytes({
    required OrderEntity sale,
    required List<OrderItemEntity> items,
    required ShopProfile shop,
    List<OrderTenderEntity> tenders = const [],
    String? customerName,
    ReceiptSettings? receiptSettings,
    ReceiptTexts? receiptTexts,
  }) async {
    final recorded = SavedReceiptMoney(
      sale: sale,
      items: items,
      tenders: tenders,
    );
    if (!recorded.valid) {
      throw ArgumentError('Invalid recorded receipt amounts');
    }
    final rSettings = receiptSettings ?? await ReceiptSettingsService().load();
    final fonts = await _loadPdfFonts();
    final logo = await _loadThermalBrandingLogo();
    final doc = _buildReceiptPdf(
      sale: sale,
      items: recorded.items,
      shop: shop,
      tenders: recorded.tenders,
      customerName: customerName,
      rs: rSettings,
      fonts: fonts,
      texts: receiptTexts ?? const ReceiptTexts(),
      brandingLogo: logo,
      recorded: recorded,
      branch: _receiptBranch(sale),
    );
    return doc.save();
  }

  /// Draws text that may mix Arabic and Latin script. The pdf package
  /// reverses any Latin letters it lays out right-to-left - that's what
  /// turned "(LBP)" into ")PBL(" and "Orange Juice" into "eciuJ egnarO"
  /// on Arabic receipts - and it only shapes Arabic correctly when laid out
  /// right-to-left, which broke Arabic shop names on English receipts. So
  /// the text is split into runs by script, each run drawn in its own
  /// direction, and the runs placed in visual order: right-to-left when the
  /// text's first strong character is Arabic, left-to-right otherwise (or
  /// always, with [forceLtr] - used for amounts, phones, receipt numbers).
  pw.Widget _scriptText({
    required String text,
    required pw.Font arabicRegular,
    required pw.Font arabicBold,
    required pw.Font latinRegular,
    required pw.Font latinBold,
    required double fontSize,
    required bool isRtl,
    bool bold = false,
    bool forceLtr = false,
    pw.TextAlign? textAlign,
  }) {
    pw.TextStyle styleFor(bool arabic) => pw.TextStyle(
      font:
          arabic
              ? (bold ? arabicBold : arabicRegular)
              : (bold ? latinBold : latinRegular),
      fontSize: fontSize,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      fontFallback:
          arabic
              ? [bold ? latinBold : latinRegular, latinRegular]
              : [bold ? arabicBold : arabicRegular, arabicRegular],
    );

    pw.Widget run(String value, bool arabic) => pw.Directionality(
      textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
      child: pw.Text(value, textAlign: textAlign, style: styleFor(arabic)),
    );

    final visual = pdfVisualPieces(text, forceLtr: forceLtr);
    if (visual.length <= 1) {
      return run(
        visual.isEmpty ? '' : visual.first.text,
        visual.isNotEmpty && visual.first.arabic,
      );
    }
    final alignment = switch (textAlign) {
      pw.TextAlign.center => pw.WrapAlignment.center,
      pw.TextAlign.right => pw.WrapAlignment.end,
      _ => pw.WrapAlignment.start,
    };
    return pw.Directionality(
      textDirection: pw.TextDirection.ltr,
      child: pw.Wrap(
        alignment: alignment,
        spacing: fontSize * 0.45,
        children: [for (final r in visual) run(r.text, r.arabic)],
      ),
    );
  }

  /// A table whose column order follows the reading direction (first
  /// column on the right for Arabic), with every cell drawn through
  /// [_scriptText] so mixed-script product names render correctly.
  /// [numeric] columns are end-aligned and always left-to-right.
  pw.Widget _directionalTable({
    required List<String> headers,
    required List<List<String>> rows,
    required List<double> flex,
    required Set<int> numeric,
    required bool isRtl,
    required double fontSize,
    required (pw.Font, pw.Font, pw.Font, pw.Font) fonts,
  }) {
    final (arabicRegular, arabicBold, latinRegular, latinBold) = fonts;
    final order = List<int>.generate(headers.length, (i) => i);
    final cols = isRtl ? order.reversed.toList() : order;
    pw.TextAlign alignFor(int col) {
      if (numeric.contains(col)) {
        return isRtl ? pw.TextAlign.left : pw.TextAlign.right;
      }
      return isRtl ? pw.TextAlign.right : pw.TextAlign.left;
    }

    pw.Widget cell(String value, int col, {bool header = false}) =>
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
          alignment: switch (alignFor(col)) {
            pw.TextAlign.left => pw.Alignment.centerLeft,
            _ => pw.Alignment.centerRight,
          },
          child: _scriptText(
            text: value,
            arabicRegular: arabicRegular,
            arabicBold: arabicBold,
            latinRegular: latinRegular,
            latinBold: latinBold,
            fontSize: fontSize,
            isRtl: isRtl,
            bold: header,
            forceLtr: numeric.contains(col) && !header,
            textAlign: alignFor(col),
          ),
        );

    return pw.Table(
      columnWidths: {
        for (var i = 0; i < cols.length; i++)
          i: pw.FlexColumnWidth(flex[cols[i]]),
      },
      border: const pw.TableBorder(
        horizontalInside: pw.BorderSide(width: 0.3, color: PdfColors.grey600),
        bottom: pw.BorderSide(width: 0.5),
        top: pw.BorderSide(width: 0.5),
      ),
      children: [
        pw.TableRow(
          children: [for (final c in cols) cell(headers[c], c, header: true)],
        ),
        for (final r in rows)
          pw.TableRow(children: [for (final c in cols) cell(r[c], c)]),
      ],
    );
  }

  Future<List<CurrencyEntity>> _loadCurrencies() async {
    try {
      return await CurrencyService().listCurrencies();
    } catch (_) {
      return const [];
    }
  }

  pw.Widget _keyValueLine({
    required String label,
    required String value,
    required pw.Font arabicRegular,
    required pw.Font arabicBold,
    required pw.Font latinRegular,
    required pw.Font latinBold,
    required double fontSize,
    required bool isRtl,
    bool valueForceLtr = false,
    bool bold = false,
  }) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Expanded(
          child: _scriptText(
            text: label,
            arabicRegular: arabicRegular,
            arabicBold: arabicBold,
            latinRegular: latinRegular,
            latinBold: latinBold,
            fontSize: fontSize,
            isRtl: isRtl,
            bold: bold,
            textAlign: isRtl ? pw.TextAlign.right : pw.TextAlign.left,
          ),
        ),
        pw.SizedBox(width: 8),
        _scriptText(
          text: value,
          arabicRegular: arabicRegular,
          arabicBold: arabicBold,
          latinRegular: latinRegular,
          latinBold: latinBold,
          fontSize: fontSize,
          isRtl: isRtl,
          bold: bold,
          forceLtr: valueForceLtr,
          textAlign: pw.TextAlign.right,
        ),
      ],
    );
  }

  pw.Document _buildReceiptPdf({
    required OrderEntity sale,
    required List<OrderItemEntity> items,
    required ShopProfile shop,
    List<OrderTenderEntity> tenders = const [],
    String? customerName,
    required ReceiptSettings rs,
    required (pw.Font, pw.Font, pw.Font, pw.Font) fonts,
    required ReceiptTexts texts,
    pw.MemoryImage? brandingLogo,
    required SavedReceiptMoney recorded,
    ShopBranch? branch,
  }) {
    final (arabicRegular, arabicBold, latinRegular, latinBold) = fonts;
    // A branch's own address/phone replace the shop's on its receipts.
    final address =
        (branch?.address.isNotEmpty ?? false) ? branch!.address : shop.address;
    final phone =
        (branch?.phone.isNotEmpty ?? false) ? branch!.phone : shop.phone;
    final doc = pw.Document();
    final fs = rs.fontSize;
    String money(
      double amount,
      String code, {
      bool symbol = true,
      bool tender = false,
    }) => recorded.format(
      amount,
      code,
      withCode: symbol,
      tender: tender,
      missingCurrencyLabel: texts.missingCurrencyLabel,
    );
    final moneyNotices = [
      if (!recorded.precision.usable) texts.rawAmountsNotice,
      if (recorded.missingCurrency && recorded.precision.usable)
        texts.missingCurrencyNotice,
      if (recorded.hasUnqualifiedTenders) texts.unqualifiedTenderNotice,
    ];
    pw.Widget line(String label, String value, {bool bold = false}) =>
        _keyValueLine(
          label: label,
          value: value,
          arabicRegular: arabicRegular,
          arabicBold: arabicBold,
          latinRegular: latinRegular,
          latinBold: latinBold,
          fontSize: fs,
          isRtl: texts.isRtl,
          valueForceLtr: true,
          bold: bold,
        );
    final thanks =
        (rs.thankYouMessage == null ||
                rs.thankYouMessage!.trim().isEmpty ||
                rs.thankYouMessage == 'Thank you!')
            ? texts.thankYou
            : rs.thankYouMessage!;

    // Use the full 80mm paper width with no internal margins so the
    // printer driver centres content on the actual roll rather than
    // treating the page as a 72mm sheet and leaving an 8mm gap on one side.
    doc.addPage(
      pw.Page(
        pageFormat: _receipt80Format,
        build: (pw.Context context) {
          return pw.Directionality(
            textDirection:
                texts.isRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            child: pw.Container(
              color: PdfColors.white,
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 4 * PdfPageFormat.mm,
                vertical: 3 * PdfPageFormat.mm,
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  _scriptText(
                    text: shop.localizedName(arabic: texts.isRtl),
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs + 7,
                    isRtl: texts.isRtl,
                    bold: true,
                    textAlign: pw.TextAlign.center,
                  ),
                  if (branch != null)
                    _scriptText(
                      text: branch.localizedName(arabic: texts.isRtl),
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs + 1,
                      isRtl: texts.isRtl,
                      bold: true,
                      textAlign: pw.TextAlign.center,
                    ),
                  if (address != null)
                    _scriptText(
                      text: address,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                      textAlign: pw.TextAlign.center,
                    ),
                  if (phone != null)
                    _keyValueLine(
                      label: texts.tel,
                      value: phone,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                      valueForceLtr: true,
                    ),
                  if (rs.showTaxId && shop.taxId != null)
                    _keyValueLine(
                      label: texts.taxId,
                      value: shop.taxId!,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                      valueForceLtr: true,
                    ),
                  pw.SizedBox(height: 8),
                  pw.Divider(),
                  _keyValueLine(
                    label: texts.receipt,
                    value: sale.receiptNumber,
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs,
                    isRtl: texts.isRtl,
                    valueForceLtr: true,
                  ),
                  _keyValueLine(
                    label: texts.date,
                    value: formatOrderDateTime(sale.createdAt),
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs,
                    isRtl: texts.isRtl,
                    valueForceLtr: true,
                  ),
                  if (rs.showCustomerInfo && customerName != null)
                    _keyValueLine(
                      label: texts.customer,
                      value: customerName,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                    ),
                  pw.Divider(),
                  _directionalTable(
                    headers: [texts.item, texts.qty, texts.price, texts.total],
                    rows: [
                      for (final i in items)
                        [
                          i.productName,
                          formatQty(i.qty),
                          money(i.unitPrice, sale.currencyCode, symbol: false),
                          money(i.lineTotal, sale.currencyCode, symbol: false),
                        ],
                    ],
                    flex: const [3.2, 1, 1.8, 1.9],
                    numeric: const {1, 2, 3},
                    isRtl: texts.isRtl,
                    fontSize: fs - 1,
                    fonts: fonts,
                  ),
                  pw.Divider(),
                  pw.SizedBox(height: 4),
                  line(texts.subtotal, money(sale.subtotal, sale.currencyCode)),
                  if (sale.discountAmount > 0)
                    line(
                      texts.discount,
                      money(-sale.discountAmount, sale.currencyCode),
                    ),
                  if (sale.taxAmount > 0)
                    line(texts.tax, money(sale.taxAmount, sale.currencyCode)),
                  if (sale.serviceCharge > 0)
                    line(
                      '${texts.serviceCharge} (${_percentText(sale.serviceChargePercent)}%)',
                      money(sale.serviceCharge, sale.currencyCode),
                    ),
                  line(
                    texts.totalCaps,
                    money(sale.totalAmount, sale.currencyCode),
                    bold: true,
                  ),
                  line(texts.paid, money(sale.paidAmount, sale.currencyCode)),
                  if (sale.dueAmount > 0)
                    line(texts.due, money(sale.dueAmount, sale.currencyCode)),
                  // Mixed-currency detail (see order_tenders' table comment
                  // in app_database.dart), each amount in its own currency.
                  for (final tender in tenders)
                    line(
                      tender.kind == 'change' ? texts.change : texts.tendered,
                      money(tender.amount, tender.currencyCode, tender: true),
                    ),
                  for (final notice in moneyNotices)
                    _scriptText(
                      text: notice,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs - 1,
                      isRtl: texts.isRtl,
                    ),
                  pw.SizedBox(height: 8),
                  _scriptText(
                    text:
                        texts.paymentMethods[sale.paymentMethod] ??
                        sale.paymentMethod.toUpperCase(),
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs,
                    isRtl: texts.isRtl,
                    bold: true,
                    textAlign: pw.TextAlign.center,
                  ),
                  pw.Divider(),
                  if (rs.customField1Label != null &&
                      rs.customField1Value != null)
                    _keyValueLine(
                      label: rs.customField1Label!,
                      value: rs.customField1Value!,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                    ),
                  if (rs.customField2Label != null &&
                      rs.customField2Value != null)
                    _keyValueLine(
                      label: rs.customField2Label!,
                      value: rs.customField2Value!,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                    ),
                  if (rs.socialMedia != null && rs.socialMedia!.isNotEmpty)
                    _scriptText(
                      text: rs.socialMedia!,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                      forceLtr: rs.socialMedia!.contains('@'),
                      textAlign: pw.TextAlign.center,
                    ),
                  if (shop.receiptFooter != null)
                    _scriptText(
                      text: shop.receiptFooter!,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs,
                      isRtl: texts.isRtl,
                      textAlign: pw.TextAlign.center,
                    ),
                  pw.SizedBox(height: 4),
                  _scriptText(
                    text: thanks,
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs + 1,
                    isRtl: texts.isRtl,
                    bold: true,
                    textAlign: pw.TextAlign.center,
                  ),
                  pw.Divider(),
                  if (brandingLogo != null)
                    pw.Image(brandingLogo, height: 30, fit: pw.BoxFit.contain),
                  if (brandingLogo != null) pw.SizedBox(height: 4),
                  _scriptText(
                    text: _brandName,
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs + 1,
                    isRtl: texts.isRtl,
                    bold: true,
                    forceLtr: true,
                    textAlign: pw.TextAlign.center,
                  ),
                  _scriptText(
                    text: _brandWebsite,
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs - 1,
                    isRtl: texts.isRtl,
                    forceLtr: true,
                    textAlign: pw.TextAlign.center,
                  ),
                  _scriptText(
                    text: _brandEmail,
                    arabicRegular: arabicRegular,
                    arabicBold: arabicBold,
                    latinRegular: latinRegular,
                    latinBold: latinBold,
                    fontSize: fs - 1,
                    isRtl: texts.isRtl,
                    forceLtr: true,
                    textAlign: pw.TextAlign.center,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    return doc;
  }

  /// Print a customer account statement.
  Future<bool> printStatement({
    required CustomerEntity customer,
    required List<OrderEntity> dueSales,
    required double totalDue,
    required ShopProfile shop,
    StatementTexts? texts,
  }) async {
    final tr = texts ?? const StatementTexts();
    final fonts = await _loadPdfFonts();
    final (arabicRegular, arabicBold, latinRegular, latinBold) = fonts;
    final currencies = await _loadCurrencies();
    String money(double v, {bool symbol = true}) => formatMoney(
      v,
      currencyByCode(currencies, shop.baseCurrency),
      code: shop.baseCurrency,
      withSymbol: symbol,
    );
    pw.Widget text(
      String value, {
      double size = 11,
      bool bold = false,
      bool ltr = false,
      pw.TextAlign? align,
    }) => _scriptText(
      text: value,
      arabicRegular: arabicRegular,
      arabicBold: arabicBold,
      latinRegular: latinRegular,
      latinBold: latinBold,
      fontSize: size,
      isRtl: tr.isRtl,
      bold: bold,
      forceLtr: ltr,
      textAlign: align ?? (tr.isRtl ? pw.TextAlign.right : pw.TextAlign.left),
    );
    pw.Widget kv(String label, String value, {bool bold = false}) =>
        _keyValueLine(
          label: label,
          value: value,
          arabicRegular: arabicRegular,
          arabicBold: arabicBold,
          latinRegular: latinRegular,
          latinBold: latinBold,
          fontSize: 11,
          isRtl: tr.isRtl,
          valueForceLtr: true,
          bold: bold,
        );

    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        build: (pw.Context ctx) {
          return pw.Directionality(
            textDirection:
                tr.isRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                text(
                  shop.localizedName(arabic: tr.isRtl),
                  size: 18,
                  bold: true,
                ),
                text(tr.title, size: 14),
                pw.SizedBox(height: 10),
                kv(tr.customerLabel, customer.name),
                if (customer.phone != null) kv(tr.phoneLabel, customer.phone!),
                pw.SizedBox(height: 6),
                _directionalTable(
                  headers: [tr.receipt, tr.date, tr.total, tr.paid, tr.due],
                  rows: [
                    for (final s in dueSales)
                      [
                        s.receiptNumber,
                        formatOrderDateTime(s.createdAt),
                        money(s.totalAmount, symbol: false),
                        money(s.paidAmount, symbol: false),
                        money(s.dueAmount, symbol: false),
                      ],
                  ],
                  flex: const [1.6, 2, 1.4, 1.4, 1.4],
                  numeric: const {0, 1, 2, 3, 4},
                  isRtl: tr.isRtl,
                  fontSize: 9,
                  fonts: fonts,
                ),
                pw.SizedBox(height: 8),
                kv(tr.totalOutstanding, money(totalDue), bold: true),
              ],
            ),
          );
        },
      ),
    );
    await Printing.layoutPdf(
      onLayout: (_) async => doc.save(),
      name: 'Statement-${customer.name}',
    );
    return true;
  }

  /// A kitchen ticket: the table, the time, and the items to prepare, in
  /// big type. Goes to the kitchen printer when one is set (Settings >
  /// Hardware), else the receipt printer. Same fallback as receipts.
  Future<bool> printKitchenTicket({
    required String title,
    required List<({double qty, String name, String? note})> lines,
    String? note,
    required bool rtl,
    String? kitchenPrinterName,
    String? preferredPrinterName,

    /// False for unattended printing (a print station): never open the
    /// print dialog when no printer can be reached.
    bool dialogFallback = true,
  }) async {
    lastUsedFallback = false;
    lastFallbackPdfPath = null;
    lastFallbackImagePath = null;
    final (arabicRegular, arabicBold, latinRegular, latinBold) =
        await _loadPdfFonts();
    pw.Widget text(
      String t,
      double size, {
      bool bold = false,
      bool center = false,
    }) => _scriptText(
      text: t,
      arabicRegular: arabicRegular,
      arabicBold: arabicBold,
      latinRegular: latinRegular,
      latinBold: latinBold,
      fontSize: size,
      isRtl: rtl,
      bold: bold,
      textAlign: center ? pw.TextAlign.center : pw.TextAlign.start,
    );
    String qty(double q) =>
        q == q.roundToDouble() ? '${q.toInt()}' : q.toStringAsFixed(3);
    final now = DateTime.now();
    final time =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: _receipt80Format,
        build:
            (ctx) => pw.Directionality(
              textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
              child: pw.Container(
                color: PdfColors.white,
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 6,
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    text(title, 20, bold: true, center: true),
                    text(time, 11, center: true),
                    pw.Divider(),
                    for (final l in lines) ...[
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(vertical: 2),
                        child: text(
                          '${qty(l.qty)} x  ${l.name}',
                          15,
                          bold: true,
                        ),
                      ),
                      if (l.note != null && l.note!.trim().isNotEmpty)
                        pw.Padding(
                          padding: const pw.EdgeInsetsDirectional.only(
                            start: 14,
                            bottom: 2,
                          ),
                          child: text('>> ${l.note!.trim()}', 12),
                        ),
                    ],
                    if (note != null && note.trim().isNotEmpty) ...[
                      pw.Divider(),
                      text(note.trim(), 12),
                    ],
                  ],
                ),
              ),
            ),
      ),
    );
    final pdfBytes = await doc.save();
    final name = 'Kitchen-${now.millisecondsSinceEpoch}';
    if (IsolatedBetaRuntime.enabled) {
      final saved = await _saveFallbackFiles(pdfBytes, name);
      lastFallbackPdfPath = saved.pdfPath;
      lastFallbackImagePath = saved.imagePath;
      lastUsedFallback = saved.pdfPath != null || saved.imagePath != null;
      // A local artifact is never acknowledgement from a kitchen printer.
      return false;
    }
    for (final printerName in [kitchenPrinterName, preferredPrinterName]) {
      if (printerName == null || printerName.isEmpty) continue;
      try {
        final printer = await _resolvePrinter(printerName);
        if (printer == null) continue;
        final printed = await Printing.directPrintPdf(
          printer: printer,
          onLayout: (_) async => pdfBytes,
          name: name,
          format: _receipt80Format,
        );
        if (printed) return true;
      } catch (_) {}
    }
    if (!dialogFallback) return false;
    try {
      return await Printing.layoutPdf(
        onLayout: (_) async => pdfBytes,
        name: name,
        format: _receipt80Format,
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> printShiftReport({
    required ShiftSessionEntity shift,
    required ShiftCloseSummary summary,
    required double actualCash,
    required ShopProfile shop,
    String? cashierName,
    ShiftReportTexts? texts,
    String? preferredPrinterName,
  }) async {
    lastUsedFallback = false;
    lastFallbackPdfPath = null;
    lastFallbackImagePath = null;

    final tr = texts ?? const ShiftReportTexts();
    final fonts = await _loadPdfFonts();
    final logo = await _loadThermalBrandingLogo();
    final (arabicRegular, arabicBold, latinRegular, latinBold) = fonts;

    final doc = pw.Document();
    final fs = 9.0;

    final difference = actualCash - summary.expectedCash;
    final currencies = await _loadCurrencies();
    String money(double v) => formatMoney(
      v,
      currencyByCode(currencies, shop.baseCurrency),
      code: shop.baseCurrency,
    );

    pw.Widget kv(
      String label,
      String value, {
      bool valueLtr = false,
      bool bold = false,
    }) {
      return _keyValueLine(
        label: label,
        value: value,
        arabicRegular: arabicRegular,
        arabicBold: arabicBold,
        latinRegular: latinRegular,
        latinBold: latinBold,
        fontSize: bold ? fs + 0.5 : fs,
        isRtl: tr.isRtl,
        valueForceLtr: valueLtr,
      );
    }

    doc.addPage(
      pw.Page(
        pageFormat: _receipt80Format,
        build:
            (ctx) => pw.Directionality(
              textDirection:
                  tr.isRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
              child: pw.Container(
                color: PdfColors.white,
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 6,
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    _scriptText(
                      text: shop.localizedName(arabic: tr.isRtl),
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs + 6,
                      isRtl: tr.isRtl,
                      bold: true,
                      textAlign: pw.TextAlign.center,
                    ),
                    pw.SizedBox(height: 4),
                    _scriptText(
                      text: tr.reportTitle,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs + 2,
                      isRtl: tr.isRtl,
                      bold: true,
                      textAlign: pw.TextAlign.center,
                    ),
                    pw.Divider(),
                    kv(tr.shift, '#${shift.id}', valueLtr: true),
                    if (cashierName != null && cashierName.trim().isNotEmpty)
                      kv(tr.cashier, cashierName),
                    kv(
                      tr.openedAt,
                      formatDateTime(shift.openedAt),
                      valueLtr: true,
                    ),
                    kv(
                      tr.closedAt,
                      formatDateTime(
                        shift.closedAt ?? DateTime.now().toIso8601String(),
                      ),
                      valueLtr: true,
                    ),
                    pw.Divider(),
                    kv(
                      tr.openingCash,
                      money(summary.openingCash),
                      valueLtr: true,
                    ),
                    kv(tr.cashSales, money(summary.cashOrders), valueLtr: true),
                    kv(
                      tr.cashDuePayments,
                      money(summary.cashDuePayments),
                      valueLtr: true,
                    ),
                    kv(
                      tr.expectedCash,
                      money(summary.expectedCash),
                      valueLtr: true,
                      bold: true,
                    ),
                    kv(
                      tr.actualCash,
                      money(actualCash),
                      valueLtr: true,
                      bold: true,
                    ),
                    kv(
                      tr.difference,
                      '${difference > 0 ? '+' : ''}${money(difference)}',
                      valueLtr: true,
                      bold: true,
                    ),
                    if (shift.notes != null &&
                        shift.notes!.trim().isNotEmpty) ...[
                      pw.Divider(),
                      kv(tr.notes, shift.notes!.trim()),
                    ],
                    pw.Divider(),
                    if (logo != null)
                      pw.Image(logo, height: 28, fit: pw.BoxFit.contain),
                    if (logo != null) pw.SizedBox(height: 4),
                    _scriptText(
                      text: _brandName,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs + 1,
                      isRtl: tr.isRtl,
                      bold: true,
                      forceLtr: true,
                      textAlign: pw.TextAlign.center,
                    ),
                    _scriptText(
                      text: _brandWebsite,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs - 1,
                      isRtl: tr.isRtl,
                      forceLtr: true,
                      textAlign: pw.TextAlign.center,
                    ),
                    _scriptText(
                      text: _brandEmail,
                      arabicRegular: arabicRegular,
                      arabicBold: arabicBold,
                      latinRegular: latinRegular,
                      latinBold: latinBold,
                      fontSize: fs - 1,
                      isRtl: tr.isRtl,
                      forceLtr: true,
                      textAlign: pw.TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
      ),
    );

    final pdfBytes = await doc.save();
    final reportName = 'Shift-${shift.id}';

    try {
      final printer = await _resolvePrinter(preferredPrinterName);
      if (printer != null) {
        try {
          final printed = await Printing.directPrintPdf(
            printer: printer,
            onLayout: (_) async => pdfBytes,
            name: reportName,
            format: _receipt80Format,
          );
          if (printed) return true;
        } catch (_) {}
      }
    } catch (_) {}

    final saved = await _saveFallbackFiles(pdfBytes, 'SHIFT-${shift.id}');
    if (saved.pdfPath != null || saved.imagePath != null) {
      lastUsedFallback = true;
      lastFallbackPdfPath = saved.pdfPath;
      lastFallbackImagePath = saved.imagePath;
      return true;
    }

    try {
      final result = await Printing.layoutPdf(
        onLayout: (_) async => pdfBytes,
        name: reportName,
        format: _receipt80Format,
      );
      return result;
    } catch (_) {
      return false;
    }
  }
}

String _percentText(double p) =>
    p == p.roundToDouble() ? '${p.toInt()}' : p.toStringAsFixed(1);
