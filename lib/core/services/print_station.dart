import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/connectivity_service.dart';
import 'package:cave_restaurants/core/services/kitchen_tickets.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';

/// A till set as a print station (Settings > Hardware) prints new orders -
/// table QR, waiters' phones, online - in the kitchen as they arrive, by
/// kitchen station, when the shop has "Print new orders in the kitchen" on.
/// Each order is claimed first (see CloudSyncKitchen), so it prints once
/// even with several print stations.
class PrintStation {
  PrintStation._();
  static final instance = PrintStation._();

  static const kEnabled = 'print_station';

  /// When this till became a print station: older orders aren't printed.
  static const kSince = 'print_station_since';
  static const interval = Duration(seconds: 15);

  final _prefs = PreferencesService();
  CloudSyncService _cloud = CloudSyncService();
  PrintService _print = PrintService();
  Timer? _timer;
  bool _busy = false;

  static Future<bool> isEnabled() async =>
      (await PreferencesService().getString(kEnabled)) == '1';

  /// Turns this till into a print station (or back).
  static Future<void> setEnabled(bool on) async {
    final prefs = PreferencesService();
    await prefs.setString(kEnabled, on ? '1' : '0');
    if (on) await prefs.setString(kSince, DateTime.now().toIso8601String());
    on ? instance.start() : instance.stop();
  }

  void start({CloudSyncService? cloud, PrintService? print}) {
    if (!PosProductBoundary.legacyShopsEnabled) return;
    if (cloud != null) _cloud = cloud;
    if (print != null) _print = print;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => tick());
    unawaited(tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Prints what's new. Returns how many orders printed.
  Future<int> tick() async {
    if (!PosProductBoundary.legacyShopsEnabled) return 0;
    if (_busy) return 0;
    _busy = true;
    try {
      if (!await isEnabled()) return 0;
      if (!await RestaurantSettings.autoPrint()) return 0;
      // Kitchen printing is part of the Restaurant feature.
      final license = (await LicenseService().status()).license;
      if (!(license?.hasFeature('TABLE_ORDERING') ?? false)) return 0;
      if (!ConnectivityService.instance.lastKnownOnline) return 0;
      if (!await _cloud.isSyncEnabled()) return 0;
      final since =
          DateTime.tryParse(await _prefs.getString(kSince) ?? '') ??
          DateTime.now();
      final lang = await _prefs.getString('locale') ?? 'en';
      final t = AppLocalizations(Locale(lang));
      await t.load();
      final by = Platform.localHostname;
      var printed = 0;
      for (final order in await _cloud.fetchOrdersToPrint(since)) {
        if (!await _cloud.claimKitchenPrint(order, by)) continue;
        final lines = <KitchenLine>[
          for (final it in order.items)
            KitchenLine(
              it.qty,
              lang == 'ar' && it.nameAr.isNotEmpty ? it.nameAr : it.name,
              note: it.note,
              productId:
                  (await _cloud.localProductForCloudId(it.productId))?.id,
            ),
        ];
        final ok = await KitchenTickets(_print, _prefs).printAll(
          title: _title(order, t),
          lines: lines,
          note: order.note,
          rtl: lang == 'ar',
          preferredPrinterName: await _prefs.getString(
            'preferred_printer_name',
          ),
          dialogFallback: false,
        );
        if (ok) {
          printed++;
        } else {
          await _cloud.releaseKitchenPrint(order.id);
        }
      }
      return printed;
    } catch (e) {
      debugPrint('[PrintStation] $e');
      return 0;
    } finally {
      _busy = false;
    }
  }

  static String _title(KitchenOrderToPrint o, AppLocalizations t) {
    if (o.table != null && o.table!.isNotEmpty) {
      return '${t.tr('tableLabel')} ${o.table}';
    }
    final kind = t.tr(
      o.orderType == 'delivery' ? 'printStationDelivery' : 'printStationPickup',
    );
    final name = o.customerName;
    return name == null || name.isEmpty || name == 'Walk-in Customer'
        ? kind
        : '$kind · $name';
  }
}
