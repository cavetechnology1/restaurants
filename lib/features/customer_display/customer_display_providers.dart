import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_flow.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_service.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/display_sample.dart';

/// The shop's customer display choices (kept on this computer).
final customerDisplaySettingsProvider = StateNotifierProvider<
  CustomerDisplaySettingsNotifier,
  CustomerDisplaySettings
>((ref) => CustomerDisplaySettingsNotifier());

class CustomerDisplaySettingsNotifier
    extends StateNotifier<CustomerDisplaySettings> {
  CustomerDisplaySettingsNotifier({CustomerDisplaySettingsStore? store})
    : _store = store ?? CustomerDisplaySettingsStore(),
      super(const CustomerDisplaySettings()) {
    _load();
  }

  final CustomerDisplaySettingsStore _store;
  bool loaded = false;

  Future<void> _load() async {
    final saved = await _store.load();
    if (!mounted) return;
    loaded = true;
    state = saved;
  }

  Future<void> update(
    CustomerDisplaySettings Function(CustomerDisplaySettings) change,
  ) async {
    final next = change(state);
    state = next;
    await _store.save(next);
  }
}

/// Whether the plan includes the customer display (and this is a desktop).
final customerDisplayAvailableProvider = Provider<bool>((ref) {
  if (kIsWeb || !(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
    return false;
  }
  return ref.watch(premiumFeatureAvailableProvider('CUSTOMER_DISPLAY'));
});

/// How the customer screen looks, from the settings and the shop.
final customerDisplayConfigProvider = Provider<DisplayConfig>((ref) {
  final settings = ref.watch(customerDisplaySettingsProvider);
  final profile = ref.watch(shopProfileProvider).valueOrNull;
  final locale = ref.watch(localeProvider);
  final themeMode = ref.watch(themeModeProvider);
  final black = ref.watch(darkSlotIsBlackProvider);
  final explicitBlack = ref.watch(themeBlackProvider);
  final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;

  final language =
      settings.language == 'follow'
          ? (locale.languageCode == 'ar' ? 'ar' : 'en')
          : settings.language;
  final theme =
      settings.theme != 'follow'
          ? settings.theme
          : explicitBlack
          ? 'black'
          : switch (themeMode) {
            ThemeMode.dark => black ? 'black' : 'dark',
            ThemeMode.system =>
              WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                      Brightness.dark
                  ? (black ? 'black' : 'dark')
                  : 'light',
            ThemeMode.light => 'light',
          };
  return DisplayConfig(
    language: language,
    theme: theme,
    showPictures: settings.showPictures,
    shopName: profile?.name ?? '',
    shopNameAr: profile?.nameAr ?? '',
    logoPath: profile?.logoPath,
    welcomeEn: settings.welcomeEn,
    welcomeAr: settings.welcomeAr,
    promoImages:
        IsolatedBetaRuntime.enabled
            ? [
              for (final path in settings.promoImages)
                if (IsolatedBetaRuntime.customerDisplayAssetReadable(path))
                  path,
            ]
            : settings.promoImages,
    promoSeconds: settings.promoSeconds,
    thanksSeconds: settings.thanksSeconds,
    shopUrl:
        settings.showShopQr && shopId != null && shopId.isNotEmpty
            ? 'https://disabled.invalid'
            : null,
  );
});

/// The flow the till's screens report to (see [CustomerDisplayFlow]).
final customerDisplayFlowProvider = Provider<CustomerDisplayFlow>((ref) {
  final flow = CustomerDisplayFlow(
    publish: CustomerDisplayService.instance.publish,
    thanksFor: Duration(
      seconds: ref.read(customerDisplaySettingsProvider).thanksSeconds,
    ),
  );
  ref.listen<CustomerDisplaySettings>(customerDisplaySettingsProvider, (
    _,
    next,
  ) {
    flow.thanksFor = Duration(seconds: next.thanksSeconds);
  });
  ref.onDispose(flow.dispose);
  return flow;
});

/// Keeps the display window in line with the settings, the plan and the
/// shop. Put once near the top of the app.
class CustomerDisplayLifecycle extends ConsumerStatefulWidget {
  const CustomerDisplayLifecycle({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<CustomerDisplayLifecycle> createState() =>
      _CustomerDisplayLifecycleState();
}

class _CustomerDisplayLifecycleState
    extends ConsumerState<CustomerDisplayLifecycle> {
  bool _scheduled = false;

  /// Debug builds only: CAVE_DISPLAY_DEMO=1 opens the preview window and runs a
  /// sample sale on it, to check the second window on a computer with one
  /// monitor. Compiled out of release builds.
  bool _demoStarted = false;
  Future<void> _demo() async {
    if (_demoStarted) return;
    _demoStarted = true;
    final service = CustomerDisplayService.instance;
    final config = ref.read(customerDisplayConfigProvider);
    debugPrint('[CustomerDisplayDemo] opening the preview window');
    await service.openPreview(config);
    final ar = Platform.environment['CAVE_DISPLAY_DEMO_LANG'] == 'ar';
    for (var round = 0; mounted && round < 3; round++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      for (final step in <DisplaySnapshot>[
        DisplaySample.selling(arabic: ar, items: 2),
        DisplaySample.selling(arabic: ar, items: 4),
        DisplaySample.paying(arabic: ar),
        DisplaySample.thanks(),
        DisplaySnapshot.idle,
      ]) {
        debugPrint('[CustomerDisplayDemo] ${step.stage.name}');
        service.publish(step);
        await Future<void>.delayed(const Duration(seconds: 4));
      }
    }
  }

  void _apply() {
    if (kDebugMode && Platform.environment['CAVE_DISPLAY_DEMO'] == '1') {
      unawaited(_demo());
      return;
    }
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (!mounted) return;
      unawaited(
        CustomerDisplayService.instance.apply(
          active: ref.read(customerDisplayAvailableProvider),
          settings: ref.read(customerDisplaySettingsProvider),
          config: ref.read(customerDisplayConfigProvider),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(customerDisplayAvailableProvider, (_, __) => _apply());
    ref.listen(customerDisplaySettingsProvider, (_, __) => _apply());
    ref.listen(customerDisplayConfigProvider, (_, __) => _apply());
    // The first run, once the saved settings have loaded.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_started) {
        _started = true;
        _apply();
      }
    });
    return widget.child;
  }

  bool _started = false;
}
