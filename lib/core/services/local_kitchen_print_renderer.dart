import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../utils/script_runs.dart';
import 'local_print_document.dart';

/// Version-1 canonical ticket renderer. Reads only immutable queued JSON and
/// bundled fonts, never current cart, profile, settings, network or database.
/// Input is durable; PDF byte identity across renderer/app versions is NOT
/// promised. Unsupported schema versions fail closed; no lossy fallback font.
Future<LocalPrintDocument> renderLocalKitchenDocument(String payload) async {
  if (utf8.encode(payload).length > 131072) {
    throw ArgumentError('Ticket too large');
  }
  final data = jsonDecode(payload);
  if (data is! Map<String, dynamic> ||
      data['version'] != 1 ||
      data['type'] != 'local_kitchen_ticket') {
    throw ArgumentError('Unsupported canonical kitchen ticket');
  }
  String text(dynamic value, int max, {bool empty = false}) {
    if (value is! String ||
        (!empty && value.trim().isEmpty) ||
        value.length > max ||
        value.contains('\u0000')) {
      throw ArgumentError('Invalid ticket text');
    }
    return value;
  }

  int positive(dynamic value) {
    if (value is! int || value < 1 || value > 9007199254740991) {
      throw ArgumentError('Invalid ticket quantity or identity');
    }
    return value;
  }

  final ticket = text(data['ticketId'], 160),
      table = text(data['table'], 200),
      note = text(data['note'], 2000, empty: true);
  text(data['billId'], 160);
  text(data['createdAt'], 100);
  positive(data['actorId']);
  positive(data['revision']);
  final raw = data['lines'];
  if (raw is! List || raw.isEmpty || raw.length > 500) {
    throw ArgumentError('Invalid ticket lines');
  }
  final lines = <({String name, String note, int qty})>[];
  final ids = <String>{};
  for (final row in raw) {
    if (row is! Map<String, dynamic>) {
      throw ArgumentError('Invalid ticket line');
    }
    final id = text(row['lineId'], 160);
    if (!ids.add(id)) throw ArgumentError('Duplicate ticket line');
    positive(row['productId']);
    lines.add((
      name: text(row['name'], 500),
      note: text(row['note'], 2000, empty: true),
      qty: positive(row['quantityMicros']),
    ));
  }
  final latin = pw.Font.ttf(
    await rootBundle.load('assets/fonts/NotoSans-Regular.ttf'),
  );
  final arabic = pw.Font.ttf(
    await rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'),
  );
  pw.Widget words(String value, {double size = 11}) => pw.Wrap(
    spacing: size * .4,
    children: [
      for (final part in pdfVisualPieces(value))
        pw.Directionality(
          textDirection:
              part.arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
          child: pw.Text(
            part.text,
            style: pw.TextStyle(
              font: part.arabic ? arabic : latin,
              fontSize: size,
            ),
          ),
        ),
    ],
  );
  String quantity(int micros) {
    final whole = micros ~/ 1000000,
        fraction = (micros % 1000000)
            .toString()
            .padLeft(6, '0')
            .replaceFirst(RegExp(r'0+$'), '');
    return fraction.isEmpty ? '$whole' : '$whole.$fraction';
  }

  const width = 80 * PdfPageFormat.mm, height = 297 * PdfPageFormat.mm;
  final pdf = pw.Document();
  pdf.addPage(
    pw.MultiPage(
      pageFormat: const PdfPageFormat(width, height, marginAll: 10),
      maxPages: 100,
      build:
          (_) => [
            words('Kitchen / المطبخ', size: 15),
            words(table),
            words('Ticket: $ticket', size: 8),
            pw.Divider(),
            for (final line in lines) ...[
              words('${quantity(line.qty)} × ${line.name}'),
              if (line.note.isNotEmpty) words(line.note, size: 9),
              pw.SizedBox(height: 5),
            ],
            if (note.isNotEmpty) ...[pw.Divider(), words(note)],
          ],
    ),
  );
  return LocalPrintDocument.fromPdf(
    title: 'Kitchen ${ticket.length > 100 ? ticket.substring(0, 100) : ticket}',
    bytes: await pdf.save(),
    widthPoints: width,
    heightPoints: height,
  );
}
