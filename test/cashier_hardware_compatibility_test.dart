import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/features/settings/widgets/hardware_tab.dart';
import 'ingredient_print_policy_test.dart' show FakePrinter;

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Catalog extends FakePrinter {
  @override
  Future<List<Printer>> listPrinters() async => [
    const Printer(url: 'os:receipt', name: 'Receipt name'),
    const Printer(url: 'os:kitchen', name: 'Kitchen name'),
    const Printer(url: 'os:grill', name: 'Grill name'),
  ];
}

void main() {
  late Directory dir;
  late PrintingPlatform oldPrinter;
  late PathProviderPlatform oldPaths;
  late _Catalog catalog;
  late ProviderContainer scope;
  setUp(() async {
    oldPrinter = PrintingPlatform.instance;
    oldPaths = PathProviderPlatform.instance;
    dir = await Directory.systemTemp.createTemp('restaurants_fake_hardware_');
    PathProviderPlatform.instance = _Paths(dir.path);
    catalog = _Catalog();
    PrintingPlatform.instance = catalog;
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.setString('preferred_printer_name', 'Receipt name');
    await prefs.setString('kitchen_printer_name', 'Kitchen name');
    await prefs.setString(
      'restaurant_stations',
      '[{"id":"grill","name":"Grill","categoryIds":[]}]',
    );
    await prefs.setString('station_printer_grill', 'Grill name');
    scope = ProviderContainer(
      overrides: [restaurantPlanProvider.overrideWith((ref) async => false)],
    );
    scope.read(currentUserProvider.notifier).state = const UserSession(
      id: 1,
      username: 'qa',
      displayName: 'QA',
      role: 'owner',
    );
  });
  tearDown(() async {
    scope.dispose();
    await AppDatabase.instance.close();
    PrintingPlatform.instance = oldPrinter;
    PathProviderPlatform.instance = oldPaths;
    await dir.delete(recursive: true);
  });
  Future<void> drain(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }

  testWidgets(
    'legacy kitchen and station names load/save unchanged while receipt records exact ID',
    (t) async {
      addTearDown(() => t.pumpWidget(const SizedBox()));
      await t.binding.setSurfaceSize(const Size(1000, 1800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const MaterialApp(
            localizationsDelegates: [AppLocalizations.delegate],
            supportedLocales: supportedLocales,
            home: Scaffold(body: HardwareTab()),
          ),
        ),
      );
      for (
        var i = 0;
        i < 100 &&
            find.byType(DropdownButtonFormField<String>).evaluate().length < 2;
        i++
      ) {
        await drain(t);
      }
      expect(t.takeException(), isNull);
      final fields =
          t
              .widgetList<DropdownButtonFormField<String>>(
                find.byType(DropdownButtonFormField<String>),
              )
              .toList();
      expect(
        fields.map((f) => f.initialValue),
        containsAll(['Kitchen name', 'Grill name']),
      );
      for (final field in t.widgetList<DropdownButton<String>>(
        find.byType(DropdownButton<String>),
      )) {
        expect(field.items!.map((i) => i.value), isNot(contains('os:kitchen')));
      }
      final save = find.widgetWithText(FilledButton, 'Save');
      await t.ensureVisible(save);
      await t.tap(save);
      for (var i = 0; i < 25; i++) {
        await drain(t);
      }
      final prefs = PreferencesService();
      expect(
        await t.runAsync(() => prefs.getString('kitchen_printer_name')),
        'Kitchen name',
      );
      expect(
        await t.runAsync(() => prefs.getString('station_printer_grill')),
        'Grill name',
      );
      final selection = await t.runAsync(
        () => ReceiptPrinterSelection.read(prefs),
      );
      expect(selection!.id, 'os:receipt');
      expect(selection.name, 'Receipt name');
      expect(catalog.direct, 0);
      expect(catalog.dialog, 0);
      expect(t.takeException(), isNull);
    },
  );
}
