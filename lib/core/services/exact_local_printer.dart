import 'isolated_beta_runtime.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'local_print_document.dart';
import 'local_print_queue.dart';
import 'local_kitchen_print_renderer.dart';

typedef LocalPrinterDiscovery = Future<List<Printer>> Function();
typedef LocalPrinterCapabilities = Future<PrintingInfo> Function();
typedef ExactPrinterOutput =
    Future<bool> Function(Printer printer, LocalPrintDocument document);

/// A refused beta physical route, not an attempted/unknown printer job.
class IsolatedBetaPrinterRefused implements Exception {
  const IsolatedBetaPrinterRefused();
  @override
  String toString() =>
      'Isolated Beta: no physical printer submission is enabled.';
}

class LocalPrinterDevice {
  const LocalPrinterDevice(this.id, this.label);
  final String id, label;
}

/// Exact OS printer-queue identity, not a display name or physical serial.
/// Source-only until explicitly connected to reviewed job issuance/UI.
/// Never falls back to another printer, thermal heuristic, OS dialog or file.
class ExactLocalPrinter {
  ExactLocalPrinter({
    required this.discover,
    required this.capabilities,
    required this.output,
    required this.authorize,
    Future<LocalPrintDocument> Function(String)? render,
  }) : render = render ?? _decode;
  static Future<LocalPrintDocument> _decode(String payload) async =>
      LocalPrintDocument.decode(payload);
  final Future<LocalPrintDocument> Function(String) render;
  final LocalPrinterDiscovery discover;
  final LocalPrinterCapabilities capabilities;
  final ExactPrinterOutput output;
  final bool Function() authorize;

  /// Constructing this adapter makes no plugin call. Application composition
  /// must explicitly invoke catalog/submit; neither is registered by default.
  factory ExactLocalPrinter.plugin({required bool Function() authorize}) {
    // Do not even request capabilities/catalog in the isolated acceptance lane.
    // A local file must never masquerade as a durable physical submission.
    if (IsolatedBetaRuntime.enabled) {
      throw const IsolatedBetaPrinterRefused();
    }
    return ExactLocalPrinter(
      discover: Printing.listPrinters,
      capabilities: Printing.info,
      authorize: authorize,
      render: renderLocalKitchenDocument,
      output:
          (printer, document) async => await Printing.directPrintPdf(
            printer: printer,
            onLayout: (_) async => document.bytes,
            name: document.title,
            format: PdfPageFormat(document.widthPoints, document.heightPoints),
            dynamicLayout: false,
            usePrinterSettings: false,
          ),
    );
  }

  void _authorized() {
    if (!authorize()) throw StateError('Printer session changed');
  }

  Future<List<Printer>> _devices() async {
    _authorized();
    final info = await capabilities();
    _authorized();
    if (!info.directPrint || !info.canListPrinters || !info.canPrint) {
      throw StateError('Exact direct printing is unavailable');
    }
    final devices = await discover();
    _authorized();
    if (devices.length > 500) throw StateError('Printer catalog exceeds bound');
    final ids = <String>{};
    for (final device in devices) {
      if (device.url.trim().isEmpty ||
          device.url.length > 512 ||
          device.url.contains('\u0000') ||
          device.name.length > 512 ||
          !ids.add(device.url)) {
        throw StateError('Printer catalog has invalid or ambiguous identities');
      }
    }
    return List.unmodifiable(devices);
  }

  Future<List<LocalPrinterDevice>> catalog() async {
    final devices = await _devices();
    return List.unmodifiable([
      for (final device in devices)
        if (device.isAvailable) LocalPrinterDevice(device.url, device.name),
    ]);
  }

  /// Queue calls this only AFTER reserving a durable attempt. A false return,
  /// exception or lost response remains unknown; do not retry automatically.
  Future<void> submit(LocalPrintEnvelope envelope) async {
    _authorized();
    if (envelope.authorizeOutput == null) {
      throw StateError('Missing trusted output authorization');
    }
    final document = await render(envelope.payload);
    _authorized();
    final devices = await _devices();
    final matching =
        devices.where((p) => p.url == envelope.destination).toList();
    if (matching.length != 1 || !matching.single.isAvailable) {
      throw StateError('Selected printer unavailable; no fallback');
    }
    await envelope.authorizeOutput!();
    _authorized();
    final submitted = await output(matching.single, document);
    if (!submitted) {
      throw StateError('Printer output unconfirmed; review required');
    }
    // true is merely submission acknowledgment, never proof of paper.
  }
}
