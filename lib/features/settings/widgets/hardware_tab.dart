import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:printing/printing.dart';
import 'package:cave_restaurants/core/services/kitchen_tickets.dart';
import 'package:cave_restaurants/core/services/print_station.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'settings_shared.dart';
import '../../restaurant/ingredient_inventory_screen.dart' show ingredientText;
import '../../../core/services/print_service.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class HardwareTab extends ConsumerStatefulWidget {
  const HardwareTab({super.key});

  @override
  ConsumerState<HardwareTab> createState() => _HardwareTabState();
}

class _HardwareTabState extends ConsumerState<HardwareTab> {
  List<Printer> _printers = [];
  String? _selectedPrinterName;
  String? _selectedPrinterId;
  bool _loadFailed = false;
  // Restaurants: where kitchen tickets print (null = the receipt printer).
  String? _kitchenPrinterName;
  // Kitchen stations (from the shop) and this computer's printer for each.
  List<KitchenStation> _stations = const [];
  final Map<String, String?> _stationPrinters = {};
  // This till prints new orders in the kitchen (and the shop allows it).
  bool _printStation = false;
  bool _shopAutoPrint = false;
  bool _loading = true;
  bool _saving = false;
  bool _testPrinting = false;
  String _testScanValue = '';
  final _scanCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadPrinters();
  }

  @override
  void dispose() {
    _scanCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrinters() async {
    setState(() => _loading = true);
    try {
      final printers = await Printing.listPrinters();
      final ids = <String>{};
      if (printers.any(
        (p) =>
            p.url.trim().isEmpty ||
            p.url.length > 512 ||
            p.url.contains('\u0000') ||
            !ids.add(p.url),
      )) {
        throw StateError('Ambiguous printer catalog');
      }
      final prefs = ref.read(preferencesServiceProvider);
      final preferred = await ReceiptPrinterSelection.read(prefs);
      final kitchen = await prefs.getString('kitchen_printer_name');
      final stations = await RestaurantSettings.stations();
      final stationPrinters = <String, String?>{
        for (final s in stations)
          s.id: await prefs.getString(KitchenTickets.stationPrinterKey(s.id)),
      };
      final printStation = await PrintStation.isEnabled();
      final shopAutoPrint = await RestaurantSettings.autoPrint();
      if (mounted) {
        setState(() {
          _printers = printers;
          _kitchenPrinterName =
              (kitchen == null || kitchen.isEmpty) ? null : kitchen;
          _stations = stations;
          _stationPrinters
            ..clear()
            ..addAll({
              for (final e in stationPrinters.entries)
                e.key: (e.value == null || e.value!.isEmpty) ? null : e.value,
            });
          _printStation = printStation;
          _shopAutoPrint = shopAutoPrint;
          _selectedPrinterName = preferred.name;
          _selectedPrinterId = preferred.id;
          if (_selectedPrinterId == null && preferred.name != null) {
            final matches =
                printers.where((p) => p.name == preferred.name).toList();
            if (matches.length == 1) _selectedPrinterId = matches.single.url;
          }
          _loadFailed = false;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
    }
  }

  String _printerType(Printer p) {
    final name = p.name.toLowerCase();
    if (name.contains('thermal') ||
        name.contains('receipt') ||
        name.contains('pos') ||
        name.contains('80mm') ||
        name.contains('58mm') ||
        name.contains('epson tm') ||
        name.contains('star tsp') ||
        name.contains('xp-')) {
      return 'thermal';
    }
    if (name.contains('label') ||
        name.contains('zebra') ||
        name.contains('brother') ||
        name.contains('dymo') ||
        name.contains('lp-') ||
        name.contains('tsc-')) {
      return 'label';
    }
    return 'standard';
  }

  Future<void> _save() async {
    if (_saving || _loading || _loadFailed) return;
    final actor = ref.read(currentUserProvider);
    if (actor == null || !['owner', 'manager'].contains(actor.role)) return;
    bool valid() => mounted && identical(actor, ref.read(currentUserProvider));
    if (_selectedPrinterId == null && _selectedPrinterName != null) {
      CaveToast.show(
        context,
        ingredientText(
          context,
          'Selected receipt printer is unavailable. Select a device or Auto explicitly.',
          'طابعة الإيصال المحددة غير متاحة. اختر جهازاً أو الوضع التلقائي صراحةً.',
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final prefs = ref.read(preferencesServiceProvider);
      if (!valid()) return;
      await prefs.setString(
        ReceiptPrinterSelection.key,
        ReceiptPrinterSelection(
          id: _selectedPrinterId,
          name: _selectedPrinterName,
        ).encode(),
      );
      ref.invalidate(receiptPrinterSelectionProvider);
      if (!valid()) return;
      await prefs.setString(
        'preferred_printer_name',
        _selectedPrinterName ?? '',
      );
      if (!valid()) return;
      await prefs.setString('kitchen_printer_name', _kitchenPrinterName ?? '');
      for (final station in _stations) {
        if (!valid()) return;
        await prefs.setString(
          KitchenTickets.stationPrinterKey(station.id),
          _stationPrinters[station.id] ?? '',
        );
      }
      final old = await PrintStation.isEnabled();
      if (!valid()) return;
      if (_printStation != old) await PrintStation.setEnabled(_printStation);
      ref.invalidate(preferredPrinterNameProvider);
      if (mounted && valid()) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('printerSaved'),
        );
      }
    } catch (_) {
      if (mounted && valid()) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Printer settings could not be fully saved. Refresh and review.',
            'تعذر حفظ إعدادات الطابعة بالكامل. حدّث وراجع الإعدادات.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testPrint() async {
    if (_testPrinting || _loading || _loadFailed) return;
    final actor = ref.read(currentUserProvider);
    if (actor == null || !['owner', 'manager'].contains(actor.role)) return;
    bool valid() => mounted && identical(actor, ref.read(currentUserProvider));
    setState(() => _testPrinting = true);
    try {
      final result = await ref
          .read(printServiceProvider)
          .printTestPageResult(
            preferredPrinterName: _selectedPrinterName,
            preferredPrinterId: _selectedPrinterId,
            authorizeOutput: valid,
          );
      if (mounted && valid()) {
        CaveToast.show(
          context,
          result.messageFor(
            Localizations.localeOf(context).languageCode == 'ar',
          ),
        );
      }
    } catch (_) {
      if (mounted && valid()) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Test page status unavailable; check the printer before any manual retry.',
            'حالة صفحة الاختبار غير متاحة؛ افحص الطابعة قبل إعادة المحاولة يدوياً.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _testPrinting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final hasThermal = _printers.any((p) => _printerType(p) == 'thermal');

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SettingsSectionCard(
            title: t.tr('printerSetup'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_loadFailed)
                  Text(
                    ingredientText(
                      context,
                      'Printer settings unavailable. Refresh before saving or testing.',
                      'إعدادات الطابعة غير متاحة. حدّث قبل الحفظ أو الاختبار.',
                    ),
                  ),
                if (_loading)
                  const Center(child: CircularProgressIndicator())
                else if (_printers.isEmpty)
                  Text(t.tr('noPrintersFound'))
                else
                  RadioGroup<String?>(
                    groupValue: _selectedPrinterId,
                    onChanged:
                        (v) => setState(() {
                          _selectedPrinterId = v;
                          _selectedPrinterName =
                              v == null
                                  ? null
                                  : _printers
                                      .singleWhere((p) => p.url == v)
                                      .name;
                        }),
                    child: Column(
                      children: [
                        RadioListTile<String?>(
                          title: Text(t.tr('autoDetect')),
                          value: null,
                          dense: true,
                        ),
                        ..._printers.map((p) {
                          final type = _printerType(p);
                          final typeLabel =
                              type == 'thermal'
                                  ? t.tr('thermalReceiptPrinter')
                                  : type == 'label'
                                  ? t.tr('labelPrinter')
                                  : t.tr('standardPrinter');
                          final typeColor =
                              type == 'thermal'
                                  ? Colors.teal
                                  : type == 'label'
                                  ? CaveStatus.info
                                  : Colors.grey;
                          return RadioListTile<String?>(
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    p.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Chip(
                                  label: Text(
                                    typeLabel,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  backgroundColor: typeColor.withValues(
                                    alpha: 0.15,
                                  ),
                                  labelStyle: TextStyle(color: typeColor),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ],
                            ),
                            value: p.url,
                            dense: true,
                          );
                        }),
                      ],
                    ),
                  ),
                if (_printers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _kitchenPrinterName ?? '',
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: t.tr('kitchenPrinter'),
                      helperText: t.tr('kitchenPrinterHint'),
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(t.tr('kitchenPrinterSame')),
                      ),
                      for (final p in _printers)
                        DropdownMenuItem(value: p.name, child: Text(p.name)),
                    ],
                    onChanged:
                        (v) => setState(
                          () =>
                              _kitchenPrinterName =
                                  (v == null || v.isEmpty) ? null : v,
                        ),
                  ),
                  // A printer per kitchen station (grill, bar...).
                  for (final s in _stations) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: _stationPrinters[s.id] ?? '',
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: t
                            .tr('stationPrinter')
                            .replaceAll('{name}', s.name),
                        border: const OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(t.tr('stationPrinterSame')),
                        ),
                        for (final p in _printers)
                          DropdownMenuItem(value: p.name, child: Text(p.name)),
                      ],
                      onChanged:
                          (v) => setState(
                            () =>
                                _stationPrinters[s.id] =
                                    (v == null || v.isEmpty) ? null : v,
                          ),
                    ),
                  ],
                  if (PosProductBoundary.legacyShopsEnabled) ...[
                    const SizedBox(height: 8),
                    Consumer(
                      builder: (context, ref, _) {
                        // Kitchen printing is part of the Restaurant feature.
                        final plan =
                            ref.watch(restaurantPlanProvider).valueOrNull ??
                            false;
                        return SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _printStation && plan,
                          title: Text(t.tr('printStation')),
                          subtitle: Text(
                            t.tr(
                              !plan
                                  ? 'restaurantLocked'
                                  : _shopAutoPrint
                                  ? 'printStationHint'
                                  : 'printStationShopOff',
                            ),
                          ),
                          onChanged:
                              plan
                                  ? (v) => setState(() => _printStation = v)
                                  : null,
                        );
                      },
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child:
                          _saving
                              ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                              : Text(t.tr('save')),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed:
                          (_testPrinting || _printers.isEmpty)
                              ? null
                              : _testPrint,
                      icon:
                          _testPrinting
                              ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                              : const Icon(Icons.print, size: 16),
                      label: Text(t.tr('testPrint')),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.refresh),
                      tooltip: t.tr('refresh'),
                      onPressed: _loading ? null : _loadPrinters,
                    ),
                  ],
                ),
              ],
            ),
          ),
          kSettingsSectionGap,

          SettingsSectionCard(
            title: t.tr('cashDrawer'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.point_of_sale,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t.tr('cashDrawerInfo'))),
                  ],
                ),
                const SizedBox(height: 12),
                if (hasThermal)
                  Row(
                    children: [
                      const Icon(
                        Icons.check_circle,
                        color: CaveStatus.success,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        t.tr('cashDrawerPrinterFound'),
                        style: const TextStyle(color: CaveStatus.success),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: CaveStatus.warning,
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        t.tr('cashDrawerNoPrinter'),
                        style: TextStyle(color: CaveStatus.warning),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          kSettingsSectionGap,

          SettingsSectionCard(
            title: t.tr('barcodeScanner'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.qr_code_scanner,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t.tr('barcodeScannerInfo'))),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _scanCtrl,
                  decoration: InputDecoration(
                    labelText: t.tr('testScan'),
                    prefixIcon: const Icon(Icons.qr_code_2),
                    suffixIcon:
                        _testScanValue.isNotEmpty
                            ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _scanCtrl.clear();
                                setState(() => _testScanValue = '');
                              },
                            )
                            : null,
                  ),
                  onChanged: (v) => setState(() => _testScanValue = v),
                ),
                if (_testScanValue.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(
                        Icons.check_circle,
                        color: CaveStatus.success,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _testScanValue,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          kSettingsSectionGap,

          const _ScaleBarcodeConfigSection(),
          kSettingsSectionGap,

          SettingsSectionCard(
            title: t.tr('cardReaderSetup'),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.credit_card,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(t.tr('cardReaderInfo'))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Read-only display of this shop's scale-barcode decode config - synced
/// down (pull-only) from the linked shop's Firestore doc, same pattern as
/// [ShopProfile.trackStock]. Desktop is a till, not where this is
/// authored; it's edited from Shop Settings on web or mobile.
class _ScaleBarcodeConfigSection extends ConsumerWidget {
  const _ScaleBarcodeConfigSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final shopProfileAsync = ref.watch(shopProfileProvider);
    final config = shopProfileAsync.valueOrNull?.scaleBarcodeConfig;

    return SettingsSectionCard(
      title: t.tr('scaleBarcodeConfigTitle'),
      subtitle: t.tr(
        PosProductBoundary.legacyShopsEnabled
            ? 'scaleBarcodeConfigDesc'
            : 'scaleBarcodeLocalConfigDesc',
      ),
      child:
          config == null
              ? Text(
                t.tr('scaleBarcodeNotConfigured'),
                style: Theme.of(context).textTheme.bodySmall,
              )
              : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        config.enabled
                            ? Icons.check_circle
                            : Icons.cancel_outlined,
                        size: 18,
                        color:
                            config.enabled ? CaveStatus.success : Colors.grey,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        config.enabled
                            ? t.tr('scaleBarcodeEnabled')
                            : t.tr('scaleBarcodeDisabled'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _configRow(
                    context,
                    t.tr('scaleBarcodePrefixes'),
                    config.prefixes.join(', '),
                  ),
                  _configRow(
                    context,
                    t.tr('scaleBarcodeTotalLength'),
                    '${config.totalLength}',
                  ),
                  _configRow(
                    context,
                    t.tr('scaleBarcodePluLength'),
                    '${config.pluLength}',
                  ),
                  _configRow(
                    context,
                    t.tr('scaleBarcodeValueLength'),
                    '${config.valueLength}',
                  ),
                  _configRow(
                    context,
                    t.tr('scaleBarcodeValueType'),
                    config.valueType == 'price'
                        ? t.tr('scaleBarcodeValueTypePrice')
                        : t.tr('scaleBarcodeValueTypeWeight'),
                  ),
                  _configRow(
                    context,
                    t.tr('scaleBarcodeValueDecimals'),
                    '${config.valueDecimals}',
                  ),
                ],
              ),
    );
  }

  Widget _configRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
