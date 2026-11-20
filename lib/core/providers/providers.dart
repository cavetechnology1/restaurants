import '../services/cloud_paid_runtime.dart';
import '../services/cloud_native_runtime.dart';
import 'package:uuid/uuid.dart';
import "package:cave_restaurants/core/services/restaurant_product.dart";
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/foundation.dart';
import 'dart:io';
import 'package:cave_restaurants/core/constants/feature_catalog.dart'
    as catalog;
import 'dart:async';
import 'dart:convert';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:flutter/material.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/shop_notifications.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/customer_service.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/order_history_service.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/recovery_key_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/services/shift_service.dart';
import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:cave_restaurants/core/services/barcode_generator_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/connectivity_service.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/local_storage_health.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/core/models/referral.dart';
import 'package:cave_restaurants/core/services/platform_theme.dart';

// ── Service singletons ──────────────────────

// These providers are app-scoped (not autoDispose). Merely reading an inert
// authority does not open Settings, Accounts, custody, SQLite or a connection.
final cloudPaidRuntimeProvider = Provider<CloudPaidRuntime>((ref) {
  final runtime = CloudPaidBuildPolicy.compiled();
  ref.onDispose(runtime.dispose);
  return runtime;
});
final localLicenseServiceProvider = Provider<LicenseService>((ref) {
  final authority = ref.read(cloudPaidRuntimeProvider).authority;
  return LicenseService(
    paidAllowance:
        authority.enabled || LicenseService.cloudLane ? authority : null,
  );
});
final cloudNativeRuntimeProvider = Provider<CloudNativeRuntime?>((ref) {
  if (!CloudNativeSetupPolicy.enabled) return null;
  final runtime = CloudNativeRuntime(
    product: 'restaurants',
    profile: CloudNativeSetupPolicy.profile,
    paidAuthority: ref.read(cloudPaidRuntimeProvider).authority,
  );
  ref.onDispose(runtime.dispose);
  return runtime;
});
final authServiceProvider = Provider(
  (ref) => AuthService(license: ref.read(localLicenseServiceProvider)),
);
final productServiceProvider = Provider(
  (ref) => ProductService(ref.read(cloudSyncServiceProvider)),
);
final customerServiceProvider = Provider(
  (ref) => CustomerService(ref.read(cloudSyncServiceProvider)),
);
final currencyServiceProvider = Provider((_) => CurrencyService());
final orderServiceProvider = Provider((_) => OrderService());
final printServiceProvider = Provider((_) => PrintService());
final backupServiceProvider = Provider((_) => BackupService());
final analyticsServiceProvider = Provider((_) => AnalyticsService());
final shopServiceProvider = Provider((_) => ShopService());
final preferencesServiceProvider = Provider((_) => PreferencesService());
final recoveryKeyServiceProvider = Provider((_) => RecoveryKeyService());
final receiptSettingsServiceProvider = Provider(
  (_) => ReceiptSettingsService(),
);
final shiftServiceProvider = Provider((_) => ShiftService());
final updateServiceProvider = Provider((_) => UpdateService());

final shopSettingsRevisionProvider = StreamProvider<int>((ref) {
  final events = StreamController<int>();
  void changed() => events.add(CloudSyncService.shopSettingsRevision.value);
  CloudSyncService.shopSettingsRevision.addListener(changed);
  ref.onDispose(() {
    CloudSyncService.shopSettingsRevision.removeListener(changed);
    events.close();
  });
  return events.stream;
});

final shiftFeatureEnabledProvider = FutureProvider<bool>((ref) async {
  ref.watch(shopSettingsRevisionProvider);
  final enabled = await ref
      .read(preferencesServiceProvider)
      .getBool('shift_feature_enabled');
  return enabled ?? false;
});

final productImagesEnabledProvider = FutureProvider<bool>((ref) async {
  final enabled = await ref
      .read(preferencesServiceProvider)
      .getBool('product_images_enabled');
  return enabled ?? true;
});

final posImageOnlyModeProvider = FutureProvider<bool>((ref) async {
  final enabled = await ref
      .read(preferencesServiceProvider)
      .getBool('pos_image_only_mode');
  return enabled ?? false;
});

final stockValidationEnabledProvider = FutureProvider<bool>((ref) async {
  ref.watch(shopSettingsRevisionProvider);
  final enabled = await ref
      .read(preferencesServiceProvider)
      .getBool('stock_validation_enabled');
  return enabled ?? true;
});

final authBypassEnabledProvider = FutureProvider<bool>((ref) async {
  return await ref.read(authServiceProvider).localSignInMode() == 'open';
});
final localSignInModeProvider = FutureProvider<String>(
  (ref) => ref.read(authServiceProvider).localSignInMode(),
);
final showPremiumFeaturesProvider = FutureProvider<bool>(
  (ref) async =>
      await ref
          .read(preferencesServiceProvider)
          .getBool('show_premium_features') ??
      true,
);
final premiumFeatureAvailableProvider = Provider.family<bool, String>((
  ref,
  feature,
) {
  if (RestaurantProduct.includesCoreFeature(feature)) return true;
  if (catalog.featureCatalog[feature]?.baselinePlatforms.contains('desktop') ==
      true) {
    return true;
  }
  // Debug builds only: CAVE_DISPLAY_UNLOCK=1 unlocks the customer display for
  // trying it without a plan. Compiled out of release builds.
  if (kDebugMode &&
      feature == 'CUSTOMER_DISPLAY' &&
      Platform.environment['CAVE_DISPLAY_UNLOCK'] == '1') {
    return true;
  }
  final status = ref.watch(licenseStatusProvider).valueOrNull;
  return status != null &&
      !status.softLocked &&
      (status.license?.hasFeature(feature) == true ||
          (feature == 'DESKTOP_SYNC' &&
              (status.license?.entitlementVersion ?? 2) < 2 &&
              status.license?.hasFeature('POS') == true));
});

/// Values: 'required' | 'optional' | 'hidden'
final productCodeModeProvider = FutureProvider<String>((ref) async {
  ref.watch(shopSettingsRevisionProvider);
  final raw = await ref
      .read(preferencesServiceProvider)
      .getString('product_code_mode');
  if (raw == 'optional' || raw == 'hidden') return raw!;
  return 'required';
});

/// Runs once per app session (cached by Riverpod). Returns the update result
/// if an update is available and not skipped; null otherwise.
final silentUpdateCheckProvider = FutureProvider<UpdateCheckResult?>((
  ref,
) async {
  try {
    final result = await ref.read(updateServiceProvider).checkForUpdates();
    if (!result.hasUpdate) return null;
    if (result.status == UpdateCheckStatus.updateAvailable) {
      final skipped = await ref
          .read(preferencesServiceProvider)
          .getString('skipped_update_version');
      if (skipped != null && skipped == result.latestVersion) return null;
    }
    return result;
  } catch (_) {
    return null;
  }
});

/// True once the user dismisses the update banner for this session.
final updateBannerDismissedProvider = StateProvider<bool>((ref) => false);

final ownerRecoveryKeyProvider = FutureProvider<String>((ref) async {
  final prefs = ref.read(preferencesServiceProvider);
  final service = ref.read(recoveryKeyServiceProvider);
  return service.ensureRecoveryKey(prefs);
});

/// The user-selected preferred printer name. Null means auto-detect.
final receiptPrinterSelectionProvider = FutureProvider<ReceiptPrinterSelection>(
  (ref) => ReceiptPrinterSelection.read(ref.read(preferencesServiceProvider)),
);

final preferredPrinterNameProvider = FutureProvider<String?>((ref) async {
  final v = await ref
      .read(preferencesServiceProvider)
      .getString('preferred_printer_name');
  return (v == null || v.isEmpty) ? null : v;
});

final posDisplayCurrencyProvider = FutureProvider<String?>((ref) async {
  ref.watch(currencyListProvider);
  final raw = await ref
      .read(preferencesServiceProvider)
      .getString('pos_display_currency');
  if (raw == null || raw.trim().isEmpty) return null;
  final code = raw.trim().toUpperCase();
  final selected = await ref
      .read(preferencesServiceProvider)
      .getString('cloud_active_currency_codes');
  if (selected != null && !(jsonDecode(selected) as List).contains(code)) {
    return null;
  }
  return code;
});

// ── Locale state ────────────────────────────

final localeProvider = StateProvider<Locale>((ref) => const Locale('en'));

// ── Theme mode ──────────────────────────────

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

/// True when the Black theme is chosen: a dark theme on a near-black ground.
/// Black always runs with [themeModeProvider] set to dark; System never
/// picks it.
final themeBlackProvider = StateProvider<bool>((ref) => false);

/// True when the platform's default dark theme is Black (Admin > Platform
/// settings on the web or mobile). It only decides what System means on a dark
/// device; an explicit Light, Dark or Black choice ignores it. Starts from the
/// value cached on this computer ([_loadSavedPreferences]) and is refreshed
/// by [platformDarkThemeRefreshProvider].
final platformDarkIsBlackProvider = StateProvider<bool>((ref) => false);

/// Fetches the platform's default dark theme once and applies it. Watched by
/// the app root; offline it leaves the cached value in place.
final platformDarkThemeRefreshProvider = FutureProvider<void>((ref) async {
  final value =
      await ref.read(cloudSyncServiceProvider).fetchPlatformDefaultDarkTheme();
  ref.read(platformDarkIsBlackProvider.notifier).state =
      value == PlatformTheme.black;
});

/// The Black theme is used when it is chosen, or when the person follows the
/// device ([ThemeMode.system]) and the platform's default dark theme is Black.
/// An explicit Dark is always the navy theme.
final darkSlotIsBlackProvider = Provider<bool>((ref) {
  final explicit = ref.watch(themeBlackProvider);
  final system = ref.watch(themeModeProvider) == ThemeMode.system;
  return explicit || (system && ref.watch(platformDarkIsBlackProvider));
});

// ── Theme seed color ─────────────────────────

final themeColorProvider = StateProvider<Color>(
  (ref) => PosTheme.defaultSeedColor,
);

// ── Font settings ───────────────────────────

final fontFamilyProvider = StateProvider<String>((ref) => 'Default');
final fontSizeOffsetProvider = StateProvider<double>(
  (ref) => 0,
); // -2, 0, +2, +4
final fontBoldProvider = StateProvider<bool>((ref) => false);

// ── Auth state ──────────────────────────────

final currentUserProvider = StateProvider<UserSession?>((ref) => null);

// ── Products ────────────────────────────────

final productListProvider = FutureProvider<List<ProductEntity>>((ref) async {
  return ref.read(productServiceProvider).listProducts();
});

final categoryListProvider = FutureProvider<List<CategoryEntity>>((ref) async {
  return ref.read(productServiceProvider).listCategories();
});

final brandListProvider = FutureProvider<List<BrandEntity>>((ref) async {
  return ref.read(productServiceProvider).listBrands();
});

// ── Customers ───────────────────────────────

// Customer changes can change the label and search results on older receipts.
final localCustomerDataProvider = Provider<Object>((_) => Object());

final customerListProvider = FutureProvider<List<CustomerEntity>>((ref) async {
  ref.watch(localCustomerDataProvider);
  return ref.read(customerServiceProvider).listCustomers();
});

// ── Currencies ──────────────────────────────

final currencyListProvider = FutureProvider<List<CurrencyEntity>>((ref) async {
  return ref.read(currencyServiceProvider).listCurrencies();
});

/// Every currency remains available for reading prices and historical data;
/// only the shop's selected currencies are offered at the till.
final activeCurrencyListProvider = FutureProvider<List<CurrencyEntity>>((
  ref,
) async {
  final currencies = await ref.watch(currencyListProvider.future);
  final raw = await ref
      .read(preferencesServiceProvider)
      .getString('cloud_active_currency_codes');
  return activeCurrenciesFromSettings(currencies, raw);
});

// ── Orders ───────────────────────────────────

// All local receipt readers refresh together without building a full order list.
final localOrderDataProvider = Provider<Object>((_) => Object());

final allOrderCountProvider = FutureProvider<int>((ref) async {
  ref.watch(localOrderDataProvider);
  final user = ref.watch(currentUserProvider);
  final ownOnly = !roleCan(user?.role, Permission.viewAllOrders);
  final rows = await AppDatabase.instance.db.rawQuery(
    'SELECT COUNT(*) AS count FROM orders${ownOnly ? ' WHERE user_id = ?' : ''}',
    ownOnly ? [user?.id] : null,
  );
  return rows.first['count'] as int;
});

final includeArchivedOrdersProvider = StateProvider<bool>((ref) => false);

final setupHasOrdersProvider = FutureProvider<bool>((ref) async {
  ref.watch(localOrderDataProvider);
  final user = ref.watch(currentUserProvider);
  if (user == null) return false;
  final ownOnly = !roleCan(user.role, Permission.viewAllOrders);
  final includeArchived = ref.watch(includeArchivedOrdersProvider);
  final rows = await AppDatabase.instance.db.query(
    'orders',
    columns: ['id'],
    where: [
      '1',
      if (ownOnly) 'user_id = ?',
      if (!includeArchived) 'is_archived = 0',
    ].join(' AND '),
    whereArgs: ownOnly ? [user.id] : null,
    limit: 1,
  );
  return rows.isNotEmpty;
});

final orderListProvider = FutureProvider<List<OrderEntity>>((ref) async {
  ref.watch(localOrderDataProvider);
  final user = ref.watch(currentUserProvider);
  final ownOnly = !roleCan(user?.role, Permission.viewAllOrders);
  return ref
      .read(orderServiceProvider)
      .listOrders(
        includeArchived: ref.watch(includeArchivedOrdersProvider),
        userId: ownOnly ? user?.id : null,
      );
});

final orderHistoryServiceProvider = Provider((_) => OrderHistoryService());

final _orderHistoryOverviewProvider = FutureProvider.autoDispose
    .family<OrderHistoryOverview, OrderHistoryFilter>((ref, filter) {
      ref.watch(localOrderDataProvider);
      ref.watch(localCustomerDataProvider);
      final user = ref.watch(currentUserProvider);
      final includeArchived = ref.watch(includeArchivedOrdersProvider);
      if (user == null) return const OrderHistoryOverview();
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      return ref
          .watch(orderHistoryServiceProvider)
          .overview(
            filter,
            includeArchived: includeArchived,
            userId:
                roleCan(user.role, Permission.viewAllOrders) ? null : user.id,
            isCancelled: () => cancelled,
          );
    });

final orderHistoryProvider = FutureProvider.autoDispose
    .family<OrderHistoryPage, OrderHistoryQuery>((ref, query) async {
      if (query.page < 0 || query.size < 1 || query.size > 100) {
        throw ArgumentError('Invalid order history page');
      }
      final user = ref.watch(currentUserProvider);
      final includeArchived = ref.watch(includeArchivedOrdersProvider);
      final service = ref.watch(orderHistoryServiceProvider);
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      final overview = await ref.watch(
        _orderHistoryOverviewProvider(query.filter).future,
      );
      if (cancelled || user == null || overview.count == 0) {
        return (overview: overview, page: 0, rows: const <OrderHistoryRow>[]);
      }
      final page = query.page.clamp(0, (overview.count - 1) ~/ query.size);
      final rows = await service.page(
        query.filter,
        includeArchived: includeArchived,
        userId: roleCan(user.role, Permission.viewAllOrders) ? null : user.id,
        isCancelled: () => cancelled,
        offset: page * query.size,
        size: query.size,
      );
      return (overview: overview, page: page, rows: rows);
    });

final dueOrdersProvider = FutureProvider<List<OrderEntity>>((ref) async {
  return ref.read(orderServiceProvider).listDueOrders();
});

final activeShiftProvider = FutureProvider<ShiftSessionEntity?>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return null;
  return ref.read(shiftServiceProvider).getOpenShift(user.id);
});

// ── Shop Profile ────────────────────────────

/// The shop's Whish details for the till (offline) - see WhishSettings.
final whishSettingsProvider = FutureProvider.autoDispose<WhishSettings>(
  (ref) => WhishSettings.load(ref.read(preferencesServiceProvider)),
);

/// Personal offers for a shop (win-back / invite rewards). Online only.
final personalOffersProvider = FutureProvider.autoDispose
    .family<List<PersonalOffer>, String>(
      (ref, shopId) =>
          ref.read(cloudSyncServiceProvider).fetchPersonalOffers(shopId),
    );

/// The shop's invite link and results. Online only.
final referralInfoProvider = FutureProvider.autoDispose
    .family<ReferralInfo, String>(
      (ref, shopId) =>
          ref.read(cloudSyncServiceProvider).fetchReferralInfo(shopId),
    );

/// Cave's support contact for "Need help paying?" - the saved copy
/// offline.
final supportContactProvider = FutureProvider<SupportContact>(
  (ref) => ref.read(cloudSyncServiceProvider).fetchSupportContact(),
);

final shopProfileProvider = FutureProvider<ShopProfile>((ref) async {
  return ref.read(shopServiceProvider).getProfile();
});

/// The linked shop's payments, newest first. Online only; errors offline.
final shopPaymentsProvider = FutureProvider<List<ShopPayment>>((ref) async {
  final shopId = await ref.watch(cloudSyncLinkedShopIdProvider.future);
  if (shopId == null) return const [];
  return ref.read(cloudSyncServiceProvider).fetchShopPayments(shopId);
});

/// Formats an amount the way the shop's currency settings say (symbol side,
/// decimals, separators) - in the base currency unless [code] names
/// another. Every screen showing money reads this instead of hand-building
/// "12.50", so a change in Settings > Currencies shows up everywhere.
typedef MoneyFormatter = String Function(double amount, {String? code});

final moneyFormatterProvider = Provider<MoneyFormatter>((ref) {
  final currencies =
      ref.watch(currencyListProvider).valueOrNull ?? const <CurrencyEntity>[];
  final base =
      ref.watch(shopProfileProvider).valueOrNull?.baseCurrency ?? 'USD';
  return (amount, {code}) {
    final c = code ?? base;
    return formatMoney(amount, currencyByCode(currencies, c), code: c);
  };
});

// ── Barcode Generator ────────────────────────

final barcodeGeneratorServiceProvider = Provider<BarcodeGeneratorService>((
  ref,
) {
  return BarcodeGeneratorService(ref.read(preferencesServiceProvider));
});

final barcodeGenFormatProvider = FutureProvider<String>((ref) async {
  final v = await ref
      .read(preferencesServiceProvider)
      .getString('barcode_gen_format');
  return v ?? 'ean13';
});

final barcodeGenCounterProvider = FutureProvider<int>((ref) async {
  final v = await ref
      .read(preferencesServiceProvider)
      .getInt('barcode_gen_counter');
  return v ?? 1;
});

// ── Connectivity ─────────────────────────────

/// Real internet reachability (see ConnectivityService's doc comment) -
/// `true`/`false`, never null once the first probe completes. Backed by a
/// singleton that keeps watching for the app's whole lifetime, so this
/// provider is cheap to watch from anywhere (AppShell, the sync scheduler)
/// without each watcher spinning up its own polling.
final isOnlineProvider = StreamProvider<bool>((ref) async* {
  final service = ConnectivityService.instance;
  service.start();
  // The first value is a real answer, not the placeholder from before the
  // first probe (which made pages flash "needs internet" on launch).
  yield service.hasChecked ? service.lastKnownOnline : await service.checkNow();
  yield* service.onStatusChanged;
});

// ── Cloud Sync ───────────────────────────────

final cloudSyncServiceProvider = Provider((_) => CloudSyncService());

/// The cloud calls the Add-ons dialog makes (overridden in tests).
final addonsApiProvider = Provider<AddonsApi>(
  (ref) => CloudAddonsApi(ref.read(cloudSyncServiceProvider)),
);

final cloudSyncLinkedEmailProvider = FutureProvider<String?>((ref) async {
  return ref.read(cloudSyncServiceProvider).getLinkedEmail();
});

final cloudSyncLinkedShopIdProvider = FutureProvider<String?>((ref) async {
  if (!PosProductBoundary.legacyShopsEnabled) return null;
  return ref.read(cloudSyncServiceProvider).getLinkedShopId();
});

final cloudSyncLinkedShopNameProvider = FutureProvider<String?>((ref) async {
  return ref.read(cloudSyncServiceProvider).getLinkedShopName();
});

final cloudSyncPosSyncEnabledProvider = FutureProvider<bool>((ref) async {
  return ref.read(cloudSyncServiceProvider).isPosSyncEnabled();
});

/// Total pending across every synced entity type (orders/products/
/// customers/categories/brands/currencies) - not just orders, now that all
/// six track sync_status. Watched by both Settings and AppShell's
/// always-visible indicator.
final cloudSyncPendingCountProvider = FutureProvider<int>((ref) async {
  return ref.read(cloudSyncServiceProvider).getTotalPendingCount();
});

final cloudSyncActivityProvider = StreamProvider<CloudSyncActivity>((ref) {
  final events = StreamController<CloudSyncActivity>();
  void changed() {
    final state = CloudSyncService.activity.value;
    events.add(state);
    if (!state.running && state.result != null) {
      ProductService.invalidateGlobalCache();
      ref.invalidate(cloudSyncPendingCountProvider);
      ref.invalidate(cloudSyncSyncStatusProvider);
      ref.invalidate(licenseStatusProvider);
      ref.invalidate(cloudSyncPosSyncEnabledProvider);
      ref.invalidate(cloudSyncEnabledProvider);
      ref.invalidate(productListProvider);
      ref.invalidate(localCustomerDataProvider);
      ref.invalidate(currencyListProvider);
      ref.invalidate(posDisplayCurrencyProvider);
      ref.invalidate(categoryListProvider);
      ref.invalidate(brandListProvider);
      ref.invalidate(localOrderDataProvider);
      ref.invalidate(shopProfileProvider);
      ref.invalidate(stockValidationEnabledProvider);
      ref.invalidate(shiftFeatureEnabledProvider);
      ref.invalidate(productCodeModeProvider);
    }
  }

  CloudSyncService.activity.addListener(changed);
  events.add(CloudSyncService.activity.value);
  ref.onDispose(() {
    CloudSyncService.activity.removeListener(changed);
    events.close();
  });
  return events.stream;
});

final cloudSyncSyncStatusProvider = FutureProvider<CloudSyncStatus>((
  ref,
) async {
  final service = ref.read(cloudSyncServiceProvider);
  return CloudSyncStatus(
    lastFullSync: await service.getLastFullSync(),
    failures: await service.getSyncFailures(),
    hasOrderReview: await service.hasOrderReviewRequired(),
    lastProductSync: await service.getLastProductSync(),
    lastCustomerSync: await service.getLastCustomerSync(),
    lastOrderPush: await service.getLastOrderPush(),
    lastOrderSync: await service.getLastOrderSync(),
    lastCurrencySync: await service.getLastCurrencySync(),
    lastCategorySync: await service.getLastCategorySync(),
    lastBrandSync: await service.getLastBrandSync(),
    pendingCount: await service.getTotalPendingCount(),
  );
});

/// The verified, locally cached POS license (null = none). Invalidate after
/// anything that changes it (buying, refreshing, signing out).
final posLicenseProvider = FutureProvider<LicensePayload?>((ref) async {
  return LicenseService().getCachedLicense();
});

/// The license judged against the trusted clock, refreshed every minute so
/// the expiry banner appears without anyone opening Settings.
final clockVerificationProvider = StreamProvider<bool>((ref) {
  final events = StreamController<bool>();
  final verifying = TrustedClock.instance.verifying;
  void changed() => events.add(verifying.value);
  verifying.addListener(changed);
  changed();
  ref.onDispose(() {
    verifying.removeListener(changed);
    events.close();
  });
  return events.stream;
});

final licenseStatusProvider = StreamProvider<LicenseStatus>((ref) {
  final events = StreamController<LicenseStatus>();
  final service = LicenseService();
  var running = false;
  var requested = false;
  var disposed = false;
  Future<void> refresh() async {
    if (disposed) return;
    if (running) {
      requested = true;
      return;
    }
    running = true;
    try {
      do {
        requested = false;
        final status = await service.status();
        if (disposed) return;
        ref.invalidate(localCapacityProvider);
        events.add(status);
      } while (requested && !disposed);
    } catch (e, st) {
      if (!disposed) events.addError(e, st);
    } finally {
      running = false;
    }
  }

  final changes = TrustedClock.instance.healthChanges.listen((_) => refresh());
  final timer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
  unawaited(refresh());
  ref.onDispose(() {
    disposed = true;
    changes.cancel();
    timer.cancel();
    events.close();
  });
  return events.stream;
});

/// Whether cloud sync is enabled (linked to a shop).
final cloudSyncEnabledProvider = FutureProvider<bool>((ref) async {
  return ref.read(cloudSyncServiceProvider).isSyncEnabled();
});

/// The shop's notifications behind the bell, checked again every 90
/// seconds while the till is online and linked to a shop (and when asked:
/// `ref.invalidate`). Empty when not linked or offline.
final shopNotificationsProvider = StreamProvider<List<ShopNotification>>((
  ref,
) async* {
  final service = ref.read(cloudSyncServiceProvider);
  if (!await service.isSyncEnabled()) {
    yield const [];
    return;
  }
  var last = const <ShopNotification>[];
  while (true) {
    final online = ref.read(isOnlineProvider).valueOrNull ?? true;
    if (online) {
      last = await service.fetchNotifications() ?? last;
      yield last;
    }
    await Future<void>.delayed(const Duration(seconds: 90));
  }
});

// ── Cart (in-memory) ────────────────────────

/// The table whose bill the till's cart is (restaurants), or null.
final activeTableProvider = StateProvider<String?>((ref) => null);

/// Tables and kitchen are core local capabilities in Cave Restaurants.
/// No legacy Shops license or network connection is required.
final restaurantPlanProvider = FutureProvider<bool>((ref) async => true);

/// This standalone product is always a restaurant, including first setup
/// before any tables exist. Other premium entitlements remain unchanged.
final restaurantModeProvider = FutureProvider<bool>((ref) async => true);

final cartProvider = StateNotifierProvider<CartNotifier, List<CartItem>>((ref) {
  return CartNotifier(
    decimalPlaces: () {
      final base =
          ref.read(shopProfileProvider).valueOrNull?.baseCurrency ?? 'USD';
      return currencyByCode(
            ref.read(currencyListProvider).valueOrNull ?? const [],
            base,
          )?.decimalPlaces ??
          currencyPreset(base)?.decimalPlaces ??
          2;
    },
  );
});

class CartNotifier extends StateNotifier<List<CartItem>> {
  CartNotifier({int Function()? decimalPlaces})
    : _decimalPlaces = decimalPlaces ?? (() => 2),
      super([]);
  final int Function() _decimalPlaces;
  MoneyPrecision get precision => MoneyPrecision(_decimalPlaces());

  /// [validateStock] — when true, caps the cart quantity at [product.stockQty].
  /// Returns `false` if the item was blocked by stock validation, `true` otherwise.
  bool addItem(
    ProductEntity product, {
    double qty = 1,
    bool validateStock = false,
  }) {
    final idx = state.indexWhere((i) => i.product.id == product.id);
    if (idx >= 0) {
      final item = state[idx];
      final newQty = item.qty + qty;
      if (validateStock && newQty > product.stockQty) return false;
      state = [
        for (int i = 0; i < state.length; i++)
          if (i == idx) item.copyWith(qty: newQty) else state[i],
      ];
    } else {
      if (validateStock && qty > product.stockQty) return false;
      state = [
        ...state,
        CartItem(
          product: product,
          qty: qty,
          unitPrice: product.sellPrice,
          kitchenLineId: const Uuid().v4(),
        ),
      ];
    }
    return true;
  }

  void removeItem(int productId, {String? kitchenLineId}) {
    state =
        state
            .where(
              (i) =>
                  i.product.id != productId ||
                  (kitchenLineId != null && i.kitchenLineId != kitchenLineId),
            )
            .toList();
  }

  /// [maxQty] — when non-null, caps the quantity at that value.
  void updateQty(
    int productId,
    double qty, {
    double? maxQty,
    String? kitchenLineId,
  }) {
    final idx = state.indexWhere(
      (i) =>
          i.product.id == productId &&
          (kitchenLineId == null || i.kitchenLineId == kitchenLineId),
    );
    if (idx >= 0) {
      if (qty <= 0) {
        removeItem(productId, kitchenLineId: kitchenLineId);
      } else {
        // Lower bound is 0 (not 1) so a weight-based item's decoded/edited
        // fractional qty, e.g. 0.348, isn't forced up to a whole unit - the
        // qty <= 0 check above already routes non-positive values to
        // removeItem instead of reaching here.
        final clampedQty =
            maxQty != null ? qty.clamp(0, maxQty).toDouble() : qty;
        state = [
          for (int i = 0; i < state.length; i++)
            if (i == idx) state[i].copyWith(qty: clampedQty) else state[i],
        ];
      }
    }
  }

  void updateDiscount(int productId, double discount) {
    final idx = state.indexWhere((i) => i.product.id == productId);
    if (idx >= 0) {
      state = [
        for (int i = 0; i < state.length; i++)
          if (i == idx) state[i].copyWith(discount: discount) else state[i],
      ];
    }
  }

  /// A note for the kitchen on a line ("no onions"); empty removes it.
  void setNote(int productId, String note, {String? kitchenLineId}) {
    state = [
      for (final i in state)
        if (i.product.id == productId &&
            (kitchenLineId == null || i.kitchenLineId == kitchenLineId))
          CartItem(
            product: i.product,
            qty: i.qty,
            unitPrice: i.unitPrice,
            discount: i.discount,
            note: note.trim().isEmpty ? null : note.trim(),
            kitchenLineId:
                (i.note ?? '') == note.trim()
                    ? i.kitchenLineId
                    : const Uuid().v4(),
          )
        else
          i,
    ];
  }

  void clear() => state = [];

  /// Replaces the whole cart (e.g. loading a table's open bill).
  void replaceAll(List<CartItem> items) => state = List.of(items);

  double subtotalFor(Iterable<CartItem> items) => precision.value(
    items.fold<int>(0, (sum, item) => sum + precision.units(item.lineTotal)),
  );
  double get subtotal => subtotalFor(state);
  double total({
    double? subtotal,
    double discount = 0,
    double tax = 0,
    double serviceCharge = 0,
  }) => precision.value(
    precision.units(subtotal ?? this.subtotal) -
        precision.units(discount) +
        precision.units(tax) +
        precision.units(serviceCharge),
  );
}

/// Signed local allowances, including the permanent Free fallback.
final localCapacityProvider = FutureProvider<Map<String, int?>>((ref) async {
  if (!LicenseService.cloudLane) ref.watch(posLicenseProvider);
  return ref.read(localLicenseServiceProvider).localLimits();
});

final cloudCapacityProvider = FutureProvider<Map<String, dynamic>?>((
  ref,
) async {
  ref.watch(cloudSyncLinkedShopIdProvider);
  return ref.read(cloudSyncServiceProvider).fetchCapacity();
});

final localStorageHealthProvider =
    StreamProvider.autoDispose<LocalStorageHealth?>((ref) {
      final controller = StreamController<LocalStorageHealth?>();
      final service = LocalStorageHealthService();
      var disposed = false;
      Future<void> inspect() async {
        LocalStorageHealth? health;
        try {
          health = await service.inspect();
        } catch (_) {
          /* Unknown health. */
        }
        if (!disposed) controller.add(health);
      }

      final timer = Timer.periodic(
        const Duration(minutes: 10),
        (_) => unawaited(inspect()),
      );
      ref.onDispose(() {
        disposed = true;
        timer.cancel();
        service.dispose();
        unawaited(controller.close());
      });
      unawaited(inspect());
      return controller.stream;
    });
