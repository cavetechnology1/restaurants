import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Immutable rendered bytes for one explicit output callback. Canonical kitchen
/// jobs store versioned JSON and render locally after attempt reservation; the
/// optional inline format instead preserves bytes in a bounded queued payload.
/// Header/digest validation is not a PDF parser or proof of trusted sale content.
class LocalPrintDocument {
  LocalPrintDocument._(
    this.title,
    this.widthPoints,
    this.heightPoints,
    Uint8List bytes,
  ) : _bytes = Uint8List.fromList(bytes);
  static const maxPdfBytes = 4 * 1024 * 1024;
  static const maxInlinePdfBytes = 90 * 1024;
  final String title;
  final double widthPoints, heightPoints;
  final Uint8List _bytes;
  Uint8List get bytes => Uint8List.fromList(_bytes);
  String get digest => sha256.convert(_bytes).toString();

  factory LocalPrintDocument.fromPdf({
    required String title,
    required Uint8List bytes,
    required double widthPoints,
    required double heightPoints,
  }) {
    if (title.trim().isEmpty ||
        title.length > 120 ||
        title.contains('\u0000') ||
        bytes.length < 8 ||
        bytes.length > maxPdfBytes ||
        ascii.decode(bytes.take(5).toList(), allowInvalid: true) != '%PDF-' ||
        !widthPoints.isFinite ||
        !heightPoints.isFinite ||
        widthPoints < 20 ||
        widthPoints > 2000 ||
        heightPoints < 20 ||
        heightPoints > 20000) {
      throw ArgumentError('Invalid bounded frozen print document');
    }
    return LocalPrintDocument._(title, widthPoints, heightPoints, bytes);
  }
  String encode() {
    if (_bytes.length > maxInlinePdfBytes) {
      throw ArgumentError(
        'PDF exceeds inline queue format; use canonical trusted input',
      );
    }
    return jsonEncode({
      'version': 1,
      'kind': 'frozen_pdf',
      'title': title,
      'widthPoints': widthPoints,
      'heightPoints': heightPoints,
      'sha256': digest,
      'pdf': base64Encode(_bytes),
    });
  }

  factory LocalPrintDocument.decode(String payload) {
    if (payload.length > 131072) throw ArgumentError('Print payload too large');
    final data = jsonDecode(payload);
    if (data is! Map<String, dynamic> ||
        data['version'] != 1 ||
        data['kind'] != 'frozen_pdf' ||
        data['title'] is! String ||
        data['pdf'] is! String ||
        data['sha256'] is! String ||
        data['widthPoints'] is! num ||
        data['heightPoints'] is! num) {
      throw ArgumentError('Unsupported frozen print document');
    }
    final document = LocalPrintDocument.fromPdf(
      title: data['title'] as String,
      bytes: base64Decode(data['pdf'] as String),
      widthPoints: (data['widthPoints'] as num).toDouble(),
      heightPoints: (data['heightPoints'] as num).toDouble(),
    );
    if (document.digest != data['sha256']) {
      throw ArgumentError('Frozen print digest mismatch');
    }
    return document;
  }
}
