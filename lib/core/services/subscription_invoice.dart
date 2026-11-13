import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/script_runs.dart';

/// Who the invoice is for.
class InvoiceBillTo {
  const InvoiceBillTo({required this.shopName, this.email, this.phone});
  final String shopName;
  final String? email;
  final String? phone;
}

/// A subscription payment's invoice as PDF bytes - the same content as the
/// web's SubscriptionInvoice and the mobile app's invoice: Bill To, number,
/// date, method, status, the plan line, discount and total. A4, English or
/// Arabic (right to left), with Arabic fonts bundled with the app.
Future<Uint8List> buildSubscriptionInvoicePdf({
  required ShopPayment payment,
  required InvoiceBillTo billTo,
  required String planName,
  required bool arabic,
}) async {
  Future<pw.Font> font(String name) async =>
      pw.Font.ttf(await rootBundle.load('assets/fonts/$name'));
  final fonts = _Fonts(
    await font('NotoNaskhArabic-Regular.ttf'),
    await font('NotoNaskhArabic-Bold.ttf'),
    await font('NotoSans-Regular.ttf'),
    await font('NotoSans-Bold.ttf'),
  );
  pw.MemoryImage? logo;
  try {
    logo = pw.MemoryImage(
      (await rootBundle.load(
        'assets/images/cave_logo.png',
      )).buffer.asUint8List(),
    );
  } catch (_) {}

  final doc = pw.Document(title: 'Invoice ${payment.id}', author: 'Cave Shops');
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      build:
          (_) => pw.Directionality(
            textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            child: _invoice(payment, billTo, planName, arabic, fonts, logo),
          ),
    ),
  );
  return doc.save();
}

class _Fonts {
  const _Fonts(this.arabic, this.arabicBold, this.latin, this.latinBold);
  final pw.Font arabic;
  final pw.Font arabicBold;
  final pw.Font latin;
  final pw.Font latinBold;
}

const _primary = PdfColor.fromInt(0xFF4F46E5);
const _muted = PdfColor.fromInt(0xFF64748B);
const _panel = PdfColor.fromInt(0xFFF8FAFC);
const _border = PdfColor.fromInt(0xFFE2E8F0);

/// Mixed Arabic/English text: each script run drawn in its own direction
/// (the pdf package reverses Latin text laid out right-to-left and only
/// shapes Arabic laid out right-to-left), runs placed right-to-left when
/// the text starts with Arabic, unless [ltr] (amounts, numbers, emails).
pw.Widget _text(
  String value,
  _Fonts fonts, {
  double size = 10,
  bool bold = false,
  bool ltr = false,
  PdfColor? color,
}) {
  final clean = value
      .replaceAll(RegExp('[\u2066-\u2069\u200e\u200f\u202a-\u202e]'), '')
      .replaceAll('\u00A0', ' ');
  pw.TextStyle style(bool arabic) => pw.TextStyle(
    font:
        arabic
            ? (bold ? fonts.arabicBold : fonts.arabic)
            : (bold ? fonts.latinBold : fonts.latin),
    fontFallback: [arabic ? fonts.latin : fonts.arabic],
    fontSize: size,
    color: color,
  );
  pw.Widget run(ScriptRun r) => pw.Directionality(
    textDirection: r.arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
    child: pw.Text(r.text, style: style(r.arabic)),
  );
  final visual = pdfVisualPieces(clean, forceLtr: ltr);
  if (visual.isEmpty) return pw.SizedBox();
  if (visual.length == 1) return run(visual.first);
  return pw.Directionality(
    textDirection: pw.TextDirection.ltr,
    child: pw.Wrap(
      spacing: size * 0.45,
      children: [for (final r in visual) run(r)],
    ),
  );
}

pw.Widget _invoice(
  ShopPayment payment,
  InvoiceBillTo billTo,
  String planName,
  bool ar,
  _Fonts f,
  pw.MemoryImage? logo,
) {
  String tr(String en, String arabic) => ar ? arabic : en;
  String money(double v) => formatMoney(v, null, code: payment.currency);
  final number = payment.id.toUpperCase();
  final date = payment.paidAt ?? payment.createdAt;
  final dateText =
      date == null
          ? '-'
          : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  final method = switch (payment.method) {
    'whish' => 'Whish',
    'cash' => tr('Cash', 'نقداً'),
    'free' => tr('Free', 'مجاني'),
    'admin' => tr('Assigned by Cave', 'من إدارة كهف'),
    _ => payment.method,
  };
  final (statusText, statusColor) = switch (payment.status) {
    'paid' => (tr('Paid', 'مدفوع'), PdfColors.green700),
    'pending' => (tr('Pending', 'قيد الانتظار'), PdfColors.orange700),
    'cancelled' => (tr('Cancelled', 'ملغى'), _muted),
    'refunded' => (tr('Refunded', 'مسترد'), _muted),
    _ => (tr('Failed', 'فشل'), PdfColors.red700),
  };
  final subtotal = payment.originalAmount ?? payment.amount;
  final discount = payment.discountAmount ?? 0;

  pw.Widget panel(String title, List<pw.Widget> children) => pw.Expanded(
    child: pw.Container(
      padding: const pw.EdgeInsets.all(14),
      decoration: pw.BoxDecoration(
        color: _panel,
        border: pw.Border.all(color: _border),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _text(title, f, size: 9, bold: true, color: _muted),
          pw.SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );

  pw.Widget kv(String k, pw.Widget v) => pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 4),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [_text(k, f, color: _muted), v],
    ),
  );

  pw.Widget totalRow(String k, String v, {bool strong = false}) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        _text(k, f, size: strong ? 13 : 10, bold: strong),
        _text(v, f, size: strong ? 13 : 10, bold: strong, ltr: true),
      ],
    ),
  );

  pw.Widget cell(String v, {bool head = false, bool number = false}) =>
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        alignment:
            number
                ? (ar ? pw.Alignment.centerLeft : pw.Alignment.centerRight)
                : (ar ? pw.Alignment.centerRight : pw.Alignment.centerLeft),
        child: _text(
          v,
          f,
          bold: head,
          ltr: number,
          color: head ? PdfColors.white : null,
        ),
      );
  // pw.Table doesn't follow Directionality: columns are reversed by hand so
  // the plan is first (rightmost) in Arabic.
  List<pw.Widget> row(List<pw.Widget> cells) =>
      ar ? cells.reversed.toList() : cells;
  final widths = [
    const pw.FlexColumnWidth(4),
    const pw.FlexColumnWidth(1),
    const pw.FlexColumnWidth(2),
  ];
  final ordered = ar ? widths.reversed.toList() : widths;

  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        decoration: pw.BoxDecoration(
          color: _primary,
          borderRadius: pw.BorderRadius.circular(12),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Row(
              children: [
                if (logo != null) ...[
                  pw.Container(
                    width: 40,
                    height: 40,
                    padding: const pw.EdgeInsets.all(4),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.white,
                      borderRadius: pw.BorderRadius.circular(8),
                    ),
                    child: pw.Image(logo),
                  ),
                  pw.SizedBox(width: 10),
                ],
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _text(
                      tr('Cave Shops', 'متاجر كهف'),
                      f,
                      size: 18,
                      bold: true,
                      color: PdfColors.white,
                    ),
                    _text(
                      'disabled.invalid',
                      f,
                      size: 9,
                      ltr: true,
                      color: PdfColors.white,
                    ),
                  ],
                ),
              ],
            ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                _text(
                  tr('INVOICE', 'فاتورة'),
                  f,
                  size: 16,
                  bold: true,
                  color: PdfColors.white,
                ),
                _text(
                  '#$number',
                  f,
                  size: 9,
                  ltr: true,
                  color: PdfColors.white,
                ),
              ],
            ),
          ],
        ),
      ),
      pw.SizedBox(height: 24),
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          panel(tr('BILL TO', 'إلى'), [
            _text(billTo.shopName, f, size: 13, bold: true),
            if (billTo.email?.isNotEmpty ?? false)
              _text(billTo.email!, f, ltr: true, color: _muted),
            if (billTo.phone?.isNotEmpty ?? false)
              _text(billTo.phone!, f, ltr: true, color: _muted),
          ]),
          pw.SizedBox(width: 16),
          panel(tr('INVOICE DETAILS', 'تفاصيل الفاتورة'), [
            kv(tr('Date', 'التاريخ'), _text(dateText, f, ltr: true)),
            kv(tr('Payment method', 'طريقة الدفع'), _text(method, f)),
            kv(
              tr('Status', 'الحالة'),
              _text(statusText, f, bold: true, color: statusColor),
            ),
          ]),
        ],
      ),
      pw.SizedBox(height: 24),
      pw.Table(
        border: pw.TableBorder(
          horizontalInside: const pw.BorderSide(color: _border),
          bottom: const pw.BorderSide(color: _border),
        ),
        columnWidths: {for (var i = 0; i < ordered.length; i++) i: ordered[i]},
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: _primary),
            children: row([
              cell(tr('Plan', 'الخطة'), head: true),
              cell(tr('Qty', 'الكمية'), head: true, number: true),
              cell(tr('Amount', 'المبلغ'), head: true, number: true),
            ]),
          ),
          pw.TableRow(
            children: row([
              cell(planName),
              cell('1', number: true),
              cell(money(subtotal), number: true),
            ]),
          ),
        ],
      ),
      pw.SizedBox(height: 16),
      pw.Align(
        alignment: ar ? pw.Alignment.centerLeft : pw.Alignment.centerRight,
        child: pw.SizedBox(
          width: 250,
          child: pw.Column(
            children: [
              totalRow(tr('Subtotal', 'المجموع الفرعي'), money(subtotal)),
              if (discount > 0)
                totalRow(
                  '${tr('Discount', 'خصم')}${payment.discountCode == null ? '' : ' (${payment.discountCode})'}',
                  money(-discount),
                ),
              pw.Divider(color: _border),
              totalRow(
                tr('Total', 'الإجمالي'),
                money(payment.amount),
                strong: true,
              ),
            ],
          ),
        ),
      ),
      pw.Spacer(),
      pw.Divider(color: _border),
      pw.Center(
        child: _text(
          tr('Thank you for choosing Cave Shops', 'شكراً لاختيارك متاجر كهف'),
          f,
          color: _muted,
        ),
      ),
    ],
  );
}
