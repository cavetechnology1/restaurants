import 'support/isolated_beta_printing_fake.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

OrderEntity _sale({
  int? places = 3,
  String code = 'JOD',
  double total = 1.001,
  double paid = 1,
  double due = .001,
  double percent = 0,
}) => OrderEntity(
  id: 1,
  receiptNumber: 'SYNTHETIC-PDF',
  userId: 1,
  subtotal: total,
  discountAmount: 0,
  taxAmount: 0,
  totalAmount: total,
  paidAmount: paid,
  dueAmount: due,
  currencyCode: code,
  currencyDecimalPlaces: places,
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: 'due',
  serviceChargePercent: percent,
  createdAt: '2026-11-18T12:00:00Z',
);
OrderItemEntity _item({
  String name = 'Original synthetic item',
  double price = 1.001,
  double qty = 1,
}) => OrderItemEntity(
  id: 1,
  orderId: 1,
  productId: 1,
  productName: name,
  qty: qty,
  unitPrice: price,
  discount: 0,
  lineTotal: price,
);
const _shop = ShopProfile(name: 'Synthetic', baseCurrency: 'USD');
const _settings = ReceiptSettings(logoPosition: 'none');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'beta-only receipt notice does not change canonical unknown-reason messages',
    () {
      const result = ReceiptOutputResult(
        ReceiptPhysicalOutcome.notAttempted,
        reason: 'Isolated beta local output only',
      );
      if (IsolatedBetaRuntime.enabled) {
        expect(
          result.message,
          'Isolated beta: local files could not be saved; no printer submission.',
        );
        expect(result.messageFor(true), contains('لم تُرسل مهمة إلى طابعة'));
      } else {
        expect(
          result.message,
          'No printer submission. Check the selected printer.',
        );
        expect(
          result.messageFor(true),
          'لم ترسل مهمة للطابعة. تحقق من الطابعة المحددة.',
        );
      }
    },
  );
  late Directory base;
  late String root;
  late PathProviderPlatform paths;
  late PrintingNativeCanary native;
  setUp(() async {
    IsolatedBetaRuntime.resetForTesting();
    paths = PathProviderPlatform.instance;
    final raw = await Directory.systemTemp.createTemp('owned-receipt-output-');
    base = Directory(await raw.resolveSymbolicLinks());
    root =
        '${base.path}/Library/Application Support/${IsolatedBetaRuntime.appId}';
    await Directory(root).create(recursive: true);
    PathProviderPlatform.instance = _Paths(root);
    await IsolatedBetaRuntime.prepare(
      identityProbe:
          () async => {
            'appId': IsolatedBetaRuntime.appId,
            'appName': IsolatedBetaRuntime.appName,
            'appVersion': '1.0.0',
            'appBuild': '1',
          },
      supportCandidateProbe: () async => root,
      isMacOS: true,
    );
    native = PrintingNativeCanary()..install();
  });
  tearDown(() async {
    await native.dispose();
    IsolatedBetaRuntime.resetForTesting();
    PathProviderPlatform.instance = paths;
    await base.delete(recursive: true);
  });
  Future<void> assertLocal(PrintService service) async {
    expect(service.lastUsedFallback, isTrue);
    expect(service.lastFallbackPdfPath, startsWith('$root/receipts/'));
    expect(service.lastFallbackImagePath, startsWith('$root/receipts/'));
    expect(
      latin1.decode(await File(service.lastFallbackPdfPath!).readAsBytes()),
      startsWith('%PDF-'),
    );
    expect((await File(service.lastFallbackImagePath!).readAsBytes()).take(8), [
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
    ]);
  }

  test(
    'actual receipt repeats explicit output using real PDF and native channel controls',
    () async {
      final service = PrintService();
      for (var i = 0; i < 2; i++) {
        final result = await service.printReceiptResult(
          sale: _sale(),
          items: [_item()],
          shop: _shop,
          receiptSettings: _settings,
          preferredPrinterName: i == 0 ? 'Synthetic thermal' : null,
        );
        if (IsolatedBetaRuntime.enabled) {
          expect(result.physical, ReceiptPhysicalOutcome.notAttempted);
          expect(result.submitted, isFalse);
          expect(result.message, contains('Isolated beta'));
          expect(result.messageFor(true), contains('بيتا'));
          await assertLocal(service);
        } else {
          expect(result.submitted, isTrue);
          expect(service.lastUsedFallback, isFalse);
        }
      }
      if (IsolatedBetaRuntime.enabled) {
        expect(native.methods, everyElement('rasterPdf'));
        expect(native.methods.length, 2);
      } else {
        expect(native.methods.where((c) => c == 'printPdf').length, 2);
        expect(native.methods, contains('listPrinters'));
      }
      expect(native.pdfs.length, IsolatedBetaRuntime.enabled ? 2 : 0);
      if (!IsolatedBetaRuntime.enabled) {
        expect(native.printJobs.map((j) => j['printer']), [
          'owned://thermal',
          'owned://thermal',
        ]);
      }
      for (final bytes in native.pdfs) {
        expect(latin1.decode(bytes), startsWith('%PDF-'));
      }
    },
  );
  test(
    'guarded local save failure never becomes physical fallback in beta',
    () async {
      final sentinel = Directory('${base.path}/sentinel');
      await sentinel.create();
      await File('${sentinel.path}/keep').writeAsString('unchanged');
      await Link('$root/receipts').create(sentinel.path);
      native.devices = false;
      final service = PrintService();
      final result = await service.printReceiptResult(
        sale: _sale(),
        items: [_item()],
        shop: _shop,
        receiptSettings: _settings,
      );
      if (IsolatedBetaRuntime.enabled) {
        expect(result.submitted, isFalse);
        expect(result.hasExport, isFalse);
        expect(result.physical, ReceiptPhysicalOutcome.notAttempted);
        expect(native.methods, isEmpty);
        expect(service.lastUsedFallback, isFalse);
        expect((await sentinel.list().toList()).length, 1);
      } else {
        expect(result.hasExport, isTrue);
        expect(native.methods, contains('rasterPdf'));
      }
      expect(await File('${sentinel.path}/keep').readAsString(), 'unchanged');
    },
  );

  test(
    'actual receipt canonical dialog control and beta failed local refusal',
    () async {
      native.devices = false;
      final blocker = File('$root/receipts');
      await blocker.writeAsString('owned directory blocker');
      final service = PrintService();
      final result = await service.printReceiptResult(
        sale: _sale(),
        items: [_item()],
        shop: _shop,
        receiptSettings: _settings,
      );
      expect(result.submitted, !IsolatedBetaRuntime.enabled);
      if (IsolatedBetaRuntime.enabled) {
        expect(native.methods, isEmpty);
      } else {
        expect(native.methods, contains('printPdf'));
        expect(native.printJobs.single.containsKey('printer'), isFalse);
      }
      expect(await blocker.readAsString(), 'owned directory blocker');
      expect(service.lastUsedFallback, isFalse);
    },
  );
  test(
    'invalid recorded amount returns unchanged refusal before native output',
    () async {
      final service = PrintService();
      final result = await service.printReceiptResult(
        sale: _sale(total: double.nan),
        items: [_item()],
        shop: _shop,
        receiptSettings: _settings,
      );
      expect(result.invalidRecordedAmounts, isTrue);
      expect(result.submitted, isFalse);
      expect(native.methods, isEmpty);
      expect(service.lastUsedFallback, isFalse);
    },
  );
  test(
    'legacy kitchen local artifacts never acknowledge physical success in beta',
    () async {
      final service = PrintService();
      final result = await service.printKitchenTicket(
        title: 'Owned kitchen',
        lines: [(qty: 1.0, name: 'Synthetic item', note: null)],
        rtl: false,
        kitchenPrinterName: 'Synthetic thermal',
      );
      if (IsolatedBetaRuntime.enabled) {
        expect(result, isFalse);
        await assertLocal(service);
        expect(native.methods, ['rasterPdf']);
      } else {
        expect(result, isTrue);
        expect(native.methods, contains('printPdf'));
      }
    },
  );
  test(
    'canonical kitchen dialog control remains effective while beta stays local',
    () async {
      native.devices = false;
      final service = PrintService();
      final result = await service.printKitchenTicket(
        title: 'Owned dialog',
        lines: [(qty: 1.0, name: 'Synthetic item', note: null)],
        rtl: false,
      );
      if (IsolatedBetaRuntime.enabled) {
        expect(result, isFalse);
        await assertLocal(service);
        expect(native.methods, ['rasterPdf']);
      } else {
        expect(result, isTrue);
        expect(native.methods, contains('printPdf'));
      }
    },
  );
  test(
    'accepted session callback remains consulted on each explicit action',
    () async {
      var checks = 0;
      final service = PrintService();
      for (var i = 0; i < 2; i++) {
        final result = await service.printReceiptResult(
          sale: _sale(),
          items: [_item()],
          shop: _shop,
          receiptSettings: _settings,
          authorizeOutput: () {
            checks++;
            return true;
          },
        );
        expect(result.submitted, !IsolatedBetaRuntime.enabled);
      }
      expect(checks, 2);
    },
  );
  test('session authorization refusal prevents output', () async {
    var checks = 0;
    final service = PrintService();
    final result = await service.printReceiptResult(
      sale: _sale(),
      items: [_item()],
      shop: _shop,
      receiptSettings: _settings,
      authorizeOutput: () {
        checks++;
        return false;
      },
    );
    expect(checks, 1);
    expect(result.reason, 'Session changed');
    expect(result.hasExport, isFalse);
    expect(result.submitted, isFalse);
    expect(native.methods.where((c) => c != 'listPrinters'), isEmpty);
  });
}
