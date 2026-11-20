import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:cave_restaurants/features/shared/cloud_sync_feedback.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class CloudSyncTab extends ConsumerStatefulWidget {
  const CloudSyncTab({super.key, this.embedded = false});

  /// Shown inside the Account & Cloud page instead of as its own tab.
  final bool embedded;

  @override
  ConsumerState<CloudSyncTab> createState() => _CloudSyncTabState();
}

class _CloudSyncTabState extends ConsumerState<CloudSyncTab> {
  bool _isLinking = false;
  bool _isSyncingProducts = false;
  bool _isSyncingCustomers = false;
  bool _isSyncingCurrencies = false;
  bool _isSyncingCategories = false;
  bool _isSyncingProfile = false;
  bool _isRetrying = false;
  bool _isSyncingOrders = false;
  bool _isSyncingBrands = false;
  bool _isFullSyncing = false;

  // Progress tracking
  int _productsCurrent = 0, _productsTotal = 0;
  int _customersCurrent = 0, _customersTotal = 0;
  int _currenciesCurrent = 0, _currenciesTotal = 0;
  int _categoriesCurrent = 0, _categoriesTotal = 0;
  int _brandsCurrent = 0, _brandsTotal = 0;
  int _retryingCurrent = 0, _retryingTotal = 0;
  int _ordersCurrent = 0, _ordersTotal = 0;
  int _fullSyncStep = 0, _fullSyncTotal = 0;
  String _fullSyncStepName = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _retryOnOpen());
  }

  Future<void> _retryOnOpen() async {
    final enabled = await ref.read(cloudSyncServiceProvider).isSyncEnabled();
    if (!enabled || !mounted) return;
    await ref.read(cloudSyncServiceProvider).retryPendingOrders();
    if (!mounted) return;
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(cloudSyncPendingCountProvider);
    ref.invalidate(cloudSyncEnabledProvider);
  }

  @override
  void dispose() {
    super.dispose();
  }

  void _invalidateProviders() {
    ref.invalidate(cloudSyncLinkedEmailProvider);
    ref.invalidate(cloudSyncLinkedShopIdProvider);
    ref.invalidate(cloudSyncLinkedShopNameProvider);
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(cloudSyncPosSyncEnabledProvider);
    ref.invalidate(cloudSyncPendingCountProvider);
  }

  // ── Step 2: Confirm the selected shop ─────────────────────────────────────

  Future<void> _turnOnSync(AppLocalizations t) async {
    final service = ref.read(cloudSyncServiceProvider);
    final shopId = await service.getLinkedShopId();
    final shopName = await service.getLinkedShopName();
    if (shopId == null || !mounted) return;
    final shop = CloudSyncShop(shopId: shopId, name: shopName ?? '');

    // Warn up front if this device's local catalog is already bigger than
    // the target shop's plan allows online - otherwise the owner would
    // only find out as products/customers silently fail to push one by
    // one during the automatic sync right after linking below.
    final preview = await ref
        .read(cloudSyncServiceProvider)
        .previewLinkMigration(shop.shopId);
    if (!mounted) return;
    if (preview != null && preview.anyOverLimit) {
      final parts = <String>[];
      if (preview.productsOverLimit) {
        parts.add(
          t
              .tr('cloudSyncMigrationOverLimitProducts')
              .replaceAll('{local}', '${preview.localProducts}')
              .replaceAll('{limit}', '${preview.productLimit}'),
        );
      }
      if (preview.customersOverLimit) {
        parts.add(
          t
              .tr('cloudSyncMigrationOverLimitCustomers')
              .replaceAll('{local}', '${preview.localCustomers}')
              .replaceAll('{limit}', '${preview.customerLimit}'),
        );
      }
      final proceed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.tr('cloudSyncMigrationOverLimitTitle')),
              content: Text(
                '${parts.join('\n\n')}\n\n${t.tr('cloudSyncMigrationOverLimitBody')}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.tr('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.tr('cloudSyncMigrationOverLimitProceed')),
                ),
              ],
            ),
      );
      if (proceed != true) return;
    }

    setState(() => _isLinking = true);
    final result = await service.enableSync();
    if (!mounted) return;
    setState(() => _isLinking = false);
    ref.invalidate(cloudSyncEnabledProvider);

    if (result.success) {
      _invalidateProviders();
      CaveToast.show(context, t.tr('cloudSyncLinkedSuccess'), success: true);

      // Get the owner's existing local catalog online right away as part
      // of "joining the ecosystem in simple clicks" - without this, it
      // silently stays local-only until they separately discover and
      // press "Sync Now" themselves. Over-the-limit items were already
      // warned about above and simply stay local-pending (each push
      // still individually respects the plan limit, same as any other
      // create/update).
      setState(() {
        _isFullSyncing = true;
        _fullSyncStep = 0;
        _fullSyncStepName = '';
      });
      final syncResult = await ref
          .read(cloudSyncServiceProvider)
          .fullSync(
            onStepProgress: (current, total, stepName) {
              if (mounted) {
                setState(() {
                  _fullSyncStep = current;
                  _fullSyncTotal = total;
                  _fullSyncStepName = t.tr(stepName);
                });
              }
            },
          );
      if (!mounted) return;
      setState(() {
        _isFullSyncing = false;
        _fullSyncStep = 0;
        _fullSyncStepName = '';
      });
      ProductService.invalidateGlobalCache();
      _invalidateProviders();
      ref.invalidate(productListProvider);
      ref.invalidate(localCustomerDataProvider);
      ref.invalidate(currencyListProvider);
      ref.invalidate(categoryListProvider);
      ref.invalidate(brandListProvider);
      ref.invalidate(localOrderDataProvider);
      ref.invalidate(shopProfileProvider);
      ref.invalidate(whishSettingsProvider);
      if (!syncResult.success && mounted) {
        CaveToast.show(
          context,
          t.tr('cloudSyncInitialSyncFailed'),
          success: false,
        );
      }
    } else {
      CaveToast.show(
        context,
        result.error == 'PLAN_LACKS_SYNC'
            ? t.tr('cloudSyncUpgradeRequired')
            : cloudErrorText(t, result.error),
        success: false,
      );
    }
  }

  // ── Unlink ────────────────────────────────────────────────────────────────

  Future<void> _turnOffSync(AppLocalizations t) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('cloudSyncUnlink')),
            content: Text(t.tr('cloudSyncUnlinkConfirm')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                child: Text(t.tr('cloudSyncUnlink')),
              ),
            ],
          ),
    );
    if (confirm != true) return;

    // Safety net: never unlink without first making sure everything is
    // actually pulled down locally - reuses the same fullSync + progress
    // UI the "Sync Now" button below uses. If this fails, the shop stays
    // linked and nothing is lost; the user can retry.
    setState(() {
      _isFullSyncing = true;
      _fullSyncStep = 0;
      _fullSyncStepName = '';
    });
    final syncResult = await ref
        .read(cloudSyncServiceProvider)
        .fullSync(
          onStepProgress: (current, total, stepName) {
            if (mounted) {
              setState(() {
                _fullSyncStep = current;
                _fullSyncTotal = total;
                _fullSyncStepName = t.tr(stepName);
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isFullSyncing = false;
      _fullSyncStep = 0;
      _fullSyncStepName = '';
    });

    if (!syncResult.success) {
      CaveToast.show(
        context,
        t.tr('cloudSyncUnlinkSyncFailed'),
        success: false,
      );
      return;
    }

    await ref.read(cloudSyncServiceProvider).disableSync();
    if (!mounted) return;
    ref.invalidate(cloudSyncEnabledProvider);
    ProductService.invalidateGlobalCache();
    _invalidateProviders();
    ref.invalidate(productListProvider);
    ref.invalidate(localCustomerDataProvider);
    ref.invalidate(currencyListProvider);
    ref.invalidate(categoryListProvider);
    ref.invalidate(brandListProvider);
    ref.invalidate(localOrderDataProvider);
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);
    CaveToast.show(context, t.tr('cloudSyncUnlinkedSuccess'));
  }

  // ── Sync actions ──────────────────────────────────────────────────────────

  Future<void> _syncShopProfile(AppLocalizations t) async {
    setState(() => _isSyncingProfile = true);
    final result = await ref.read(cloudSyncServiceProvider).syncShopProfile();
    if (!mounted) return;
    setState(() => _isSyncingProfile = false);
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);

    CaveToast.show(
      context,
      result.success
          ? t.tr('cloudSyncProfileSynced')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncProducts(AppLocalizations t) async {
    setState(() {
      _isSyncingProducts = true;
      _productsCurrent = 0;
      _productsTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncProductsFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _productsCurrent = current;
                _productsTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingProducts = false;
      _productsCurrent = 0;
      _productsTotal = 0;
    });

    ProductService.invalidateGlobalCache();
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(productListProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncProductsSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncCustomers(AppLocalizations t) async {
    setState(() {
      _isSyncingCustomers = true;
      _customersCurrent = 0;
      _customersTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncCustomersFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _customersCurrent = current;
                _customersTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingCustomers = false;
      _customersCurrent = 0;
      _customersTotal = 0;
    });
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(localCustomerDataProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncCustomersSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncCurrencies(AppLocalizations t) async {
    setState(() {
      _isSyncingCurrencies = true;
      _currenciesCurrent = 0;
      _currenciesTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncCurrenciesFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _currenciesCurrent = current;
                _currenciesTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingCurrencies = false;
      _currenciesCurrent = 0;
      _currenciesTotal = 0;
    });
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(currencyListProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncCurrenciesSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncCategories(AppLocalizations t) async {
    setState(() {
      _isSyncingCategories = true;
      _categoriesCurrent = 0;
      _categoriesTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncCategoriesFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _categoriesCurrent = current;
                _categoriesTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingCategories = false;
      _categoriesCurrent = 0;
      _categoriesTotal = 0;
    });
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(categoryListProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncCategoriesSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncBrands(AppLocalizations t) async {
    setState(() {
      _isSyncingBrands = true;
      _brandsCurrent = 0;
      _brandsTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncBrandsFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _brandsCurrent = current;
                _brandsTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingBrands = false;
      _brandsCurrent = 0;
      _brandsTotal = 0;
    });
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(brandListProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncBrandsSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _syncOrders(AppLocalizations t) async {
    setState(() {
      _isSyncingOrders = true;
      _ordersCurrent = 0;
      _ordersTotal = 0;
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .syncOrdersFromCloud(
          onProgress: (current, total) {
            if (mounted) {
              setState(() {
                _ordersCurrent = current;
                _ordersTotal = total;
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isSyncingOrders = false;
      _ordersCurrent = 0;
      _ordersTotal = 0;
    });
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(localOrderDataProvider);

    CaveToast.show(
      context,
      result.success
          ? t
              .tr('cloudSyncOrdersSynced')
              .replaceAll('{count}', '${result.count}')
          : '${t.tr("cloudSyncError")}: ${cloudErrorText(t, result.error)}',
      success: result.success,
    );
  }

  Future<void> _fullSync(AppLocalizations t) async {
    if (_isFullSyncing) return;
    setState(() {
      _isFullSyncing = true;
      _fullSyncStep = 0;
      _fullSyncStepName = '';
    });
    final result = await ref
        .read(cloudSyncServiceProvider)
        .fullSync(
          onStepProgress: (current, total, stepName) {
            if (mounted) {
              setState(() {
                _fullSyncStep = current;
                _fullSyncTotal = total;
                _fullSyncStepName = t.tr(stepName);
              });
            }
          },
        );
    if (!mounted) return;
    setState(() {
      _isFullSyncing = false;
      _fullSyncStep = 0;
      _fullSyncStepName = '';
    });

    ProductService.invalidateGlobalCache();
    _invalidateProviders();
    ref.invalidate(productListProvider);
    ref.invalidate(localCustomerDataProvider);
    ref.invalidate(currencyListProvider);
    ref.invalidate(categoryListProvider);
    ref.invalidate(brandListProvider);
    ref.invalidate(localOrderDataProvider);
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);

    CaveToast.show(
      context,
      cloudSyncResultText(t, result),
      success: result.success,
    );
  }

  /// Retries every pending entity type, not just orders - the pending
  /// count shown next to this button now reflects products/customers/
  /// categories/brands/currencies too (see getTotalPendingCount), so this
  /// needs to clear all of them or the count would stay stuck after a
  /// "successful" retry with no explanation.
  Future<void> _retryPending(AppLocalizations t) async {
    if (_isRetrying) return;
    setState(() {
      _isRetrying = true;
      _retryingCurrent = 0;
      _retryingTotal = 0;
    });
    try {
      final result = await ref
          .read(cloudSyncServiceProvider)
          .fullSync(
            onStepProgress: (current, total, _) {
              if (mounted) {
                setState(() {
                  _retryingCurrent = current;
                  _retryingTotal = total;
                });
              }
            },
          );
      if (!mounted) return;
      _invalidateProviders();
      CaveToast.show(
        context,
        cloudSyncResultText(t, result),
        success: result.success,
      );
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final activity = ref.watch(cloudSyncActivityProvider).valueOrNull;
    final fullSyncing = _isFullSyncing || (activity?.running ?? false);
    final fullStep = activity?.running == true ? activity!.step : _fullSyncStep;
    final fullTotal =
        activity?.running == true ? activity!.total : _fullSyncTotal;
    final fullLabel =
        activity?.running == true ? t.tr(activity!.label) : _fullSyncStepName;
    final cs = Theme.of(context).colorScheme;

    final emailAsync = ref.watch(cloudSyncLinkedEmailProvider);
    final shopIdAsync = ref.watch(cloudSyncLinkedShopIdProvider);
    final shopNameAsync = ref.watch(cloudSyncLinkedShopNameProvider);
    final statusAsync = ref.watch(cloudSyncSyncStatusProvider);
    final posSyncAsync = ref.watch(cloudSyncPosSyncEnabledProvider);

    final linkedEmail = emailAsync.value;
    final isLinked = linkedEmail != null && linkedEmail.isNotEmpty;
    final posSyncEnabled = posSyncAsync.value ?? true;

    final syncOn = ref.watch(cloudSyncEnabledProvider).valueOrNull ?? false;
    final shopName = shopNameAsync.valueOrNull ?? '';

    // Signing in and choosing the shop happen in Account; this page only
    // turns syncing of data on or off for the linked shop.
    Widget accountChild;
    if (emailAsync.isLoading) {
      accountChild = const LinearProgressIndicator();
    } else if (!posSyncEnabled) {
      accountChild = _UpgradeRequiredCard(t: t, cs: cs);
    } else if (!syncOn) {
      accountChild = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t.tr('cloudSyncOffBody').replaceAll('{shop}', shopName)),
          const SizedBox(height: 12),
          if (fullSyncing) ...[
            Text(fullLabel, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: fullTotal > 0 ? fullStep / fullTotal : null,
            ),
          ] else
            FilledButton.icon(
              onPressed: _isLinking ? null : () => _turnOnSync(t),
              icon: const Icon(Icons.cloud_sync, size: 18),
              label: Text(t.tr('cloudSyncTurnOn')),
            ),
        ],
      );
    } else {
      accountChild = _LinkedAccountWidget(
        email: linkedEmail ?? '',
        shopIdAsync: shopIdAsync,
        shopNameAsync: shopNameAsync,
        isSyncingProfile: _isSyncingProfile,
        onUnlink: () => _turnOffSync(t),
        onSyncProfile: () => _syncShopProfile(t),
        onChangeShop:
            () => Navigator.of(
              context,
            ).pushReplacementNamed(Routes.settings, arguments: 'shop'),
        t: t,
        cs: cs,
      );
    }

    return settingsTabBody(
      embedded: widget.embedded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Account Link Section ────────────────────────
          SettingsSectionCard(
            icon: Icons.cloud_sync_outlined,
            title: t.tr('cloudSync'),
            subtitle: t.tr('cloudSyncDesc'),
            child: emailAsync.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text('${t.tr("error")}: $e'),
              data: (_) => accountChild,
            ),
          ),

          if (isLinked && syncOn && posSyncEnabled) ...[
            kSettingsSectionGap,

            // ── Full Sync Button ─────────────────────────
            SettingsSectionCard(
              title: t.tr('cloudSyncFullSync'),
              child: Column(
                children: [
                  if (fullSyncing) ...[
                    Text(
                      fullLabel,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: fullTotal > 0 ? fullStep / fullTotal : null,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$fullStep / $fullTotal',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: cs.primary),
                    ),
                  ] else
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: posSyncEnabled ? () => _fullSync(t) : null,
                        icon: const Icon(Icons.sync, size: 18),
                        label: Text(t.tr('cloudSyncFullSync')),
                      ),
                    ),
                ],
              ),
            ),
            kSettingsSectionGap,

            // ── Sync Status Section ──────────────────────
            SettingsSectionCard(
              title: t.tr('cloudSyncStatus'),
              subtitle: t.tr('cloudSyncStatusDesc'),
              child: statusAsync.when(
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text('${t.tr("error")}: $e'),
                data:
                    (status) => Column(
                      children: [
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncProducts'),
                          lastSync: status.lastProductSync,
                          isSyncing: _isSyncingProducts,
                          currentProgress: _productsCurrent,
                          totalProgress: _productsTotal,
                          onSync: () => _syncProducts(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        const Divider(height: 16),
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncCustomers'),
                          lastSync: status.lastCustomerSync,
                          isSyncing: _isSyncingCustomers,
                          currentProgress: _customersCurrent,
                          totalProgress: _customersTotal,
                          onSync: () => _syncCustomers(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        const Divider(height: 16),
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncCurrencies'),
                          lastSync: status.lastCurrencySync,
                          isSyncing: _isSyncingCurrencies,
                          currentProgress: _currenciesCurrent,
                          totalProgress: _currenciesTotal,
                          onSync: () => _syncCurrencies(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        const Divider(height: 16),
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncCategories'),
                          lastSync: status.lastCategorySync,
                          isSyncing: _isSyncingCategories,
                          currentProgress: _categoriesCurrent,
                          totalProgress: _categoriesTotal,
                          onSync: () => _syncCategories(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        const Divider(height: 16),
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncBrands'),
                          lastSync: status.lastBrandSync,
                          isSyncing: _isSyncingBrands,
                          currentProgress: _brandsCurrent,
                          totalProgress: _brandsTotal,
                          onSync: () => _syncBrands(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        const Divider(height: 16),
                        _SyncStatusRow(
                          label: t.tr('cloudSyncSyncOrders'),
                          lastSync: status.lastOrderSync,
                          isSyncing: _isSyncingOrders,
                          currentProgress: _ordersCurrent,
                          totalProgress: _ordersTotal,
                          onSync: () => _syncOrders(t),
                          enabled: posSyncEnabled,
                          t: t,
                        ),
                        if (status.lastOrderPush != null) ...[
                          const Divider(height: 16),
                          _LastSyncInfo(
                            label: t.tr('cloudSyncLastOrderPush'),
                            lastSync: status.lastOrderPush,
                            t: t,
                          ),
                        ],
                        if (status.pendingCount > 0) ...[
                          const Divider(height: 16),
                          _PendingUploadsRow(
                            count: status.pendingCount,
                            isRetrying: _isRetrying,
                            onRetry: () => _retryPending(t),
                            t: t,
                            cs: cs,
                            currentProgress: _retryingCurrent,
                            totalProgress: _retryingTotal,
                          ),
                        ] else if (status.lastOrderPush != null) ...[
                          const Divider(height: 16),
                          Row(
                            children: [
                              const Icon(
                                Icons.check_circle_outline,
                                size: 16,
                                color: CaveStatus.success,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                t.tr('cloudSyncEverythingSynced'),
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: CaveStatus.success),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Sub-widgets ──────────────────────────────────────────────────────────────
class _LinkedAccountWidget extends StatelessWidget {
  const _LinkedAccountWidget({
    required this.email,
    required this.shopIdAsync,
    required this.shopNameAsync,
    required this.isSyncingProfile,
    required this.onUnlink,
    required this.onSyncProfile,
    required this.onChangeShop,
    required this.t,
    required this.cs,
  });

  final String email;
  final AsyncValue<String?> shopIdAsync;
  final AsyncValue<String?> shopNameAsync;
  final bool isSyncingProfile;
  final VoidCallback onUnlink;
  final VoidCallback onSyncProfile;
  final VoidCallback onChangeShop;
  final AppLocalizations t;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final shopName = shopNameAsync.value;
    final shopId = shopIdAsync.value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.cloud_done, color: cs.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${t.tr("cloudSyncLinkedAs")}: $email',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                  if (shopName != null && shopName.isNotEmpty)
                    Text(
                      '${t.tr("cloudSyncLinkedShopName")}: $shopName',
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else if (shopId != null && shopId.isNotEmpty)
                    Text(
                      '${t.tr("cloudSyncLinkedShop")}: $shopId',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onUnlink,
              icon: const Icon(Icons.link_off, size: 16),
              label: Text(t.tr('cloudSyncUnlink')),
              style: OutlinedButton.styleFrom(
                foregroundColor: cs.error,
                side: BorderSide(color: cs.error),
              ),
            ),
            isSyncingProfile
                ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
                : OutlinedButton.icon(
                  onPressed: onSyncProfile,
                  icon: const Icon(Icons.store_outlined, size: 16),
                  label: Text(t.tr('cloudSyncSyncProfile')),
                ),
            OutlinedButton.icon(
              onPressed: onChangeShop,
              icon: const Icon(Icons.swap_horiz, size: 16),
              label: Text(t.tr('cloudSyncChangeShop')),
            ),
          ],
        ),
      ],
    );
  }
}

class _UpgradeRequiredCard extends StatelessWidget {
  const _UpgradeRequiredCard({required this.t, required this.cs});

  final AppLocalizations t;
  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    return SettingsSectionCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline, color: cs.error, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.tr('cloudSyncUpgradeRequired'),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: cs.onSurface),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed:
                      () => Navigator.of(context).pushReplacementNamed(
                        Routes.settings,
                        arguments: 'subscription',
                      ),
                  icon: const Icon(Icons.workspace_premium_outlined, size: 14),
                  label: Text(t.tr('cloudSyncUpgradeButton')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: cs.primary,
                    side: BorderSide(color: cs.primary),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncStatusRow extends StatelessWidget {
  const _SyncStatusRow({
    required this.label,
    required this.lastSync,
    required this.isSyncing,
    this.currentProgress = 0,
    this.totalProgress = 0,
    required this.onSync,
    this.enabled = true,
    required this.t,
  });

  final String label;
  final DateTime? lastSync;
  final bool isSyncing;
  final int currentProgress;
  final int totalProgress;
  final VoidCallback onSync;
  final bool enabled;
  final AppLocalizations t;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  _LastSyncInfo(lastSync: lastSync, t: t),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (isSyncing && totalProgress > 0)
              Text(
                '$currentProgress / $totalProgress',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              )
            else if (isSyncing)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              OutlinedButton.icon(
                onPressed: enabled ? onSync : null,
                icon: const Icon(Icons.sync, size: 16),
                label: Text(t.tr('apply')),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
              ),
          ],
        ),
        if (isSyncing && totalProgress > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: LinearProgressIndicator(
              value: currentProgress / totalProgress,
            ),
          ),
      ],
    );
  }
}

class _PendingUploadsRow extends StatelessWidget {
  const _PendingUploadsRow({
    required this.count,
    required this.isRetrying,
    required this.onRetry,
    required this.t,
    required this.cs,
    this.currentProgress = 0,
    this.totalProgress = 0,
  });

  final int count;
  final bool isRetrying;
  final VoidCallback onRetry;
  final AppLocalizations t;
  final ColorScheme cs;
  final int currentProgress;
  final int totalProgress;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.cloud_upload_outlined, size: 16, color: cs.error),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            t.tr('cloudSyncPendingItems').replaceAll('{count}', '$count'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.error,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (isRetrying && totalProgress > 0)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              '$currentProgress / $totalProgress',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        isRetrying
            ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
            : OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.upload, size: 14),
              label: Text(t.tr('cloudSyncRetryUploads')),
              style: OutlinedButton.styleFrom(
                foregroundColor: cs.error,
                side: BorderSide(color: cs.error),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
              ),
            ),
      ],
    );
  }
}

class _LastSyncInfo extends StatelessWidget {
  const _LastSyncInfo({this.label, required this.lastSync, required this.t});

  final String? label;
  final DateTime? lastSync;
  final AppLocalizations t;

  @override
  Widget build(BuildContext context) {
    final text =
        lastSync == null ? t.tr('cloudSyncNever') : _formatDateTime(lastSync!);
    final prefix = label ?? t.tr('cloudSyncLastSync');
    return Text(
      '$prefix: $text',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.outline,
      ),
    );
  }

  String _formatDateTime(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
}
