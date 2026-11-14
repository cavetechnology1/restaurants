import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:pdf/pdf.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class NoArtifacts extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw StateError('fake unavailable disk');
}

class FakePrinter extends Fake
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  FakePrinter({this.fail = false, this.onResolve});
  final bool fail;
  final void Function()? onResolve;
  int direct = 0, dialog = 0;
  @override
  Future<List<Printer>> listPrinters() async {
    onResolve?.call();
    return [const Printer(url: 'fake:only', name: 'Fake Thermal')];
  }

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
  ) async {
    if (printer == null) {
      dialog++;
    } else {
      direct++;
    }
    if (fail) {
      throw StateError('ambiguous synthetic failure');
    }
    return false;
  }
}

const sale = OrderEntity(
  id: 1,
  receiptNumber: 'FAKE',
  userId: 1,
  subtotal: 4,
  discountAmount: 0,
  taxAmount: 0,
  totalAmount: 4,
  paidAmount: 4,
  dueAmount: 0,
  currencyCode: 'USD',
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: 'completed',
  createdAt: '2026-01-01',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PrintingPlatform oldPrinter;
  late PathProviderPlatform oldPaths;
  setUp(() {
    oldPrinter = PrintingPlatform.instance;
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = NoArtifacts();
  });
  tearDown(() {
    PrintingPlatform.instance = oldPrinter;
    PathProviderPlatform.instance = oldPaths;
  });
  Future<bool> print({bool guarded = true, bool Function()? authorize}) =>
      PrintService().printReceipt(
        sale: sale,
        items: [],
        shop: const ShopProfile(name: 'Fake', baseCurrency: 'USD'),
        receiptSettings: const ReceiptSettings(),
        preferredPrinterName: 'Fake Thermal',
        allowOsPrintFallback: !guarded,
        authorizeOutput: authorize,
      );
  for (final fail in [false, true]) {
    test(
      'ambiguous direct $fail and unavailable artifacts never emit second guarded output',
      () async {
        final fake = FakePrinter(fail: fail);
        PrintingPlatform.instance = fake;
        expect(await print(), false);
        expect(fake.direct, 1);
        expect(fake.dialog, 0);
      },
    );
  }
  test(
    'authorization changed during async printer preparation prevents physical emission',
    () async {
      bool authorized = true;
      final fake = FakePrinter(onResolve: () => authorized = false);
      PrintingPlatform.instance = fake;
      expect(await print(authorize: () => authorized), false);
      expect(fake.direct, 0);
      expect(fake.dialog, 0);
    },
  );
  test('ordinary caller never repeats uncertain direct output through OS dialog', () async {
    final fake = FakePrinter();
    PrintingPlatform.instance = fake;
    expect(await print(guarded: false), false);
    expect(fake.direct, 1);
    expect(fake.dialog, 0);
  });
}
