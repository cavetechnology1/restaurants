import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:pdf/pdf.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'ingredient_print_policy_test.dart' show NoArtifacts, sale;

class _Prefs extends PreferencesService {
  final values = <String, String>{};
  Completer<String?>? pending;
  bool fail = false;
  @override
  Future<String?> getString(String key) async {
    if (fail) throw StateError('Fake read failure');
    if (pending != null) return pending!.future;
    return values[key];
  }
}

class _Printer extends Fake
    with MockPlatformInterfaceMixin
    implements PrintingPlatform {
  List<Printer> devices = [
    const Printer(url: 'selected-id', name: 'Selected'),
    const Printer(url: 'thermal-id', name: 'Thermal POS'),
  ];
  bool result = false, throwOutput = false;
  void Function()? onDiscover;
  final outputs = <String?>[];
  @override
  Future<List<Printer>> listPrinters() async {
    onDiscover?.call();
    return devices;
  }

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback layout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
  ) async {
    outputs.add(printer?.url);
    if (throwOutput) throw StateError('Uncertain output');
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PrintingPlatform old;
  late PathProviderPlatform paths;
  late _Printer fake;
  setUp(() {
    old = PrintingPlatform.instance;
    paths = PathProviderPlatform.instance;
    fake = _Printer();
    PrintingPlatform.instance = fake;
    PathProviderPlatform.instance = NoArtifacts();
  });
  tearDown(() {
    PrintingPlatform.instance = old;
    PathProviderPlatform.instance = paths;
  });
  Future<ReceiptOutputResult> run({
    String? name = 'Selected',
    String? id,
    bool Function()? authorize,
  }) => PrintService().printReceiptResult(
    sale: sale,
    items: [],
    shop: const ShopProfile(name: 'Fake', baseCurrency: 'USD'),
    receiptSettings: const ReceiptSettings(),
    preferredPrinterName: name,
    preferredPrinterId: id,
    authorizeOutput: authorize,
  );
  test(
    'explicit missing selected name never thermal falls back or opens dialog',
    () async {
      final result = await run(name: 'Missing');
      expect(result.physical, ReceiptPhysicalOutcome.notAttempted);
      expect(fake.outputs, isEmpty);
    },
  );
  test('explicit duplicate or unavailable names never emit', () async {
    fake.devices = [
      const Printer(url: 'a', name: 'Selected'),
      const Printer(url: 'b', name: 'Selected'),
    ];
    expect((await run()).physical, ReceiptPhysicalOutcome.notAttempted);
    fake.devices = [
      const Printer(url: 'a', name: 'Selected', isAvailable: false),
    ];
    expect((await run()).physical, ReceiptPhysicalOutcome.notAttempted);
    expect(fake.outputs, isEmpty);
  });
  test(
    'saved stable ID selects exact queue despite renamed or duplicate labels',
    () async {
      fake.devices = [
        const Printer(url: 'selected-id', name: 'New label'),
        const Printer(url: 'other', name: 'Selected'),
      ];
      fake.result = true;
      expect(
        (await run(id: 'selected-id')).physical,
        ReceiptPhysicalOutcome.submitted,
      );
      expect(fake.outputs, ['selected-id']);
    },
  );
  for (final throwing in [false, true]) {
    test('direct false/throw $throwing never creates second output', () async {
      fake.throwOutput = throwing;
      final result = await run();
      expect(result.physical, ReceiptPhysicalOutcome.unknown);
      expect(fake.outputs, ['selected-id']);
    });
  }
  test('intentional Auto selects available thermal only', () async {
    fake.result = true;
    expect((await run(name: null)).submitted, isTrue);
    expect(fake.outputs, ['thermal-id']);
  });
  test(
    'intentional Auto no direct device may open only one OS dialog',
    () async {
      fake.devices = [];
      expect((await run(name: null)).physical, ReceiptPhysicalOutcome.unknown);
      expect(fake.outputs, [null]);
    },
  );
  test('actor changes while preparing printer prevents all output', () async {
    var valid = true;
    fake.onDiscover = () => valid = false;
    expect(
      (await run(authorize: () => valid)).physical,
      ReceiptPhysicalOutcome.notAttempted,
    );
    expect(fake.outputs, isEmpty);
  });
  test(
    'test page reports false as unknown and does not launch another path',
    () async {
      final result = await PrintService().printTestPageResult(
        preferredPrinterName: 'Selected',
      );
      expect(result.physical, ReceiptPhysicalOutcome.unknown);
      expect(fake.outputs, ['selected-id']);
    },
  );
  test(
    'preference future waits rather than converting loading into Auto',
    () async {
      final prefs = _Prefs()..pending = Completer<String?>();
      final scope = ProviderContainer(
        overrides: [preferencesServiceProvider.overrideWithValue(prefs)],
      );
      try {
        var completed = false;
        final future = scope.read(receiptPrinterSelectionProvider.future)
          ..then((_) => completed = true);
        await Future<void>.delayed(Duration.zero);
        expect(completed, isFalse);
        prefs.pending!.complete(
          const ReceiptPrinterSelection(
            id: 'selected-id',
            name: 'Selected',
          ).encode(),
        );
        final result = await future;
        expect(result.id, 'selected-id');
        expect(fake.outputs, isEmpty);
      } finally {
        scope.dispose();
      }
    },
  );
  test(
    'read failures and malformed stored selection never become Auto',
    () async {
      final prefs = _Prefs()..fail = true;
      await expectLater(ReceiptPrinterSelection.read(prefs), throwsStateError);
      prefs.fail = false;
      prefs.values[ReceiptPrinterSelection.key] = '{bad';
      await expectLater(
        ReceiptPrinterSelection.read(prefs),
        throwsFormatException,
      );
      expect(fake.outputs, isEmpty);
    },
  );
  test('legacy name and explicit Auto load without guess migration', () async {
    final prefs = _Prefs();
    prefs.values['preferred_printer_name'] = 'Legacy';
    expect((await ReceiptPrinterSelection.read(prefs)).name, 'Legacy');
    expect((await ReceiptPrinterSelection.read(prefs)).id, isNull);
    prefs.values[ReceiptPrinterSelection.key] =
        const ReceiptPrinterSelection().encode();
    expect((await ReceiptPrinterSelection.read(prefs)).name, isNull);
  });
}
