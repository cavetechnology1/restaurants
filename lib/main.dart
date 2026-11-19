import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'dart:async';
import 'core/services/isolated_beta_build_policy.dart';
import 'core/services/isolated_beta_runtime.dart';
import 'dart:io';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_protocol.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_app.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cave_restaurants/app/startup_window.dart';
import 'package:cave_restaurants/app/startup.dart';
import 'package:cave_restaurants/app/startup_locale.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/app/pos_app.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/recovery_key_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/sync_scheduler.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/license_maintenance.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:window_manager/window_manager.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_window_app.dart';
import 'package:cave_restaurants/core/services/print_station.dart';
import 'package:cave_restaurants/core/services/platform_theme.dart';

Future<void> main() async {
  IsolatedBetaBuildPolicy.verifyEntrypoint();
  CloudPaidBuildPolicy.verifyEntrypoint();
  if (const bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
      const bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION')) {
    throw StateError('Ingredient QA flags require the isolated QA entrypoint');
  }
  WidgetsFlutterBinding.ensureInitialized();
  await IsolatedBetaRuntime.prepare();

  // The customer display is a second window with its own engine that runs this
  // same main(): it draws what the till sends and nothing else (no database,
  // no cloud, no login), so it is started before any of that.
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    String? windowArguments;
    try {
      windowArguments = (await WindowController.fromCurrentEngine()).arguments;
    } catch (_) {
      // The plugin may not expose a definition for the original main engine.
      // Do not put child parsing/startup inside this fallback catch.
    }
    if (windowArguments != null &&
        await dispatchSecondaryWindowArguments(
          windowArguments,
          kitchen: runKitchenWindow,
          customer: (raw) async {
            final display = CustomerDisplayWindowArgs.tryParse(raw);
            if (display == null) return false;
            await runCustomerDisplayWindow(display);
            return true;
          },
          rejected:
              () => runApp(
                const MaterialApp(
                  home: Scaffold(
                    body: Center(
                      child: Text(
                        'Secondary window unavailable. Reopen from the main window.',
                      ),
                    ),
                  ),
                ),
              ),
        )) {
      return;
    }
  }

  final desktop =
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
  final window = desktop ? DesktopSplashWindow() : null;
  if (desktop) {
    try {
      await windowManager.ensureInitialized();
      await window!.begin().timeout(const Duration(seconds: 3));
    } catch (_) {
      /* Native presentation cannot prevent local startup. */
    }
  }
  final locale = await loadStartupLocale();
  runApp(
    PosStartup(locale: locale, window: window, initialize: _initializePos),
  );
}

Future<Widget> _initializePos() async {
  try {
    await AppDatabase.instance.init();
    await AppInfoService.initialize();

    // Ensure preferences table exists and load saved prefs
    final prefs = PreferencesService();
    await prefs.ensureTable();
    final savedPrefs = await _loadSavedPreferences(prefs);
    // Through Cave's proxy where Google is blocked (saved from last time;
    // checked again once online).
    await ApiRoute.load(prefs);

    // Complete fallible setup before starting process-wide background services.
    final printing = await PrintStation.isEnabled();
    unawaited(ProductService(CloudSyncService()).warmUpCache());
    unawaited(BackupService().ensureScheduledAutoBackup(prefs));
    unawaited(RecoveryKeyService().ensureRecoveryKey(prefs));
    SyncScheduler(CloudSyncService()).start();
    // Restaurants: this till prints new orders in the kitchen when set to.
    if (printing) PrintStation.instance.start();
    TrustedClock.instance.start();
    LicenseMaintenance().start();

    return ProviderScope(overrides: savedPrefs, child: const PosApp());
  } catch (_) {
    // Close a partially opened handle before offering a serialized retry.
    await AppDatabase.instance.close();
    rethrow;
  }
}

Future<List<Override>> _loadSavedPreferences(PreferencesService prefs) async {
  final overrides = <Override>[];

  final themeStr = await prefs.getString('theme_mode');
  if (themeStr != null) {
    // 'black' is the near-black theme: dark, plus the black flag.
    final mode = switch (themeStr) {
      'dark' || 'black' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
    overrides.add(themeModeProvider.overrideWith((ref) => mode));
    if (themeStr == 'black') {
      overrides.add(themeBlackProvider.overrideWith((ref) => true));
    }
  }

  // The platform's default dark theme as last fetched (what System means on a
  // dark device); refreshed in the background once the app is up.
  if (await PlatformTheme.load(prefs) == PlatformTheme.black) {
    overrides.add(platformDarkIsBlackProvider.overrideWith((ref) => true));
  }

  final fontFamily = await prefs.getString('font_family');
  if (fontFamily != null) {
    overrides.add(fontFamilyProvider.overrideWith((ref) => fontFamily));
  }

  final fontSizeOffset = await prefs.getDouble('font_size_offset');
  if (fontSizeOffset != null) {
    final normalized =
        fontSizeOffset.abs() > 1
            ? (fontSizeOffset / 10.0).clamp(-0.15, 0.40)
            : fontSizeOffset.clamp(-0.15, 0.40);
    overrides.add(fontSizeOffsetProvider.overrideWith((ref) => normalized));
  }

  final fontBold = await prefs.getBool('font_bold');
  if (fontBold != null) {
    overrides.add(fontBoldProvider.overrideWith((ref) => fontBold));
  }

  final localeStr = await prefs.getString('locale');
  overrides.add(localeProvider.overrideWith((ref) => startupLocale(localeStr)));

  final colorHex = await prefs.getString('theme_seed_color');
  if (colorHex != null) {
    final saved = Color(int.parse(colorHex));
    // The old default teals now mean the Cave default.
    final color =
        saved.toARGB32() == PosTheme.legacyDefaultSeedColor.toARGB32() ||
                saved.toARGB32() == PosTheme.legacyWebTealSeedColor.toARGB32()
            ? PosTheme.defaultSeedColor
            : saved;
    overrides.add(themeColorProvider.overrideWith((ref) => color));
  }

  return overrides;
}
