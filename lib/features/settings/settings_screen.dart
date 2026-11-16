import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/features/shared/setting_help.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/features/auth/user_management_screen.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/responsive_page_header.dart';
import 'widgets/account_tab.dart';
import 'widgets/cloud_native_services_page.dart';
import 'widgets/local_owner_tab.dart';
import 'widgets/cloud_sync_page.dart';
import 'widgets/subscription_page.dart';
import 'widgets/app_settings_page.dart';
import 'widgets/backup_tab.dart';
import 'widgets/maintenance_tab.dart';
import 'widgets/currency_tab.dart';
import 'widgets/hardware_tab.dart';
import '../restaurant/local_print_hardware_screen.dart';
import 'widgets/others_tab.dart';
import 'widgets/security_tab.dart';
import 'package:cave_restaurants/features/shared/premium_feature.dart';
import 'widgets/receipt_customization_tab.dart';
import 'widgets/shop_page.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_settings_page.dart';

/// Ids other screens can pass as the route argument to open a specific page
/// (e.g. the sync status bar opens [SettingsPages.cloudSync]).
abstract final class SettingsPages {
  static const account = 'account';
  static const posServices = 'posServices';
  static const localOwner = 'localOwner';
  static const subscription = 'subscription';
  static const cloudSync = 'cloudSync';

  /// The former combined Account & Cloud page; old links land on Account.
  static const legacyAccountCloud = 'accountCloud';

  /// The one shop page (details, and its Cave account connection).
  static const shop = 'shop';

  /// The former Shop Branding page; old links land on Shop.
  static const legacyBranding = 'branding';
  static const currencies = 'currencies';
  static const users = 'users';
  static const receipt = 'receipt';
  static const hardware = 'hardware';
  static const localPrintQueue = 'localPrintQueue';
  static const customerDisplay = 'customerDisplay';

  /// The App page: language, appearance, fonts and updates as its tabs. The
  /// old ids for the first three still open it, on their own tab.
  static const app = 'app';
  static const language = 'language';
  static const appearance = 'appearance';
  static const fonts = 'fonts';
  static const backup = 'backup';
  static const maintenance = 'maintenance';
  static const others = 'others';
  static const security = 'security';
}

class _PageDef {
  const _PageDef(
    this.id,
    this.labelKey,
    this.icon,
    this.build, [
    this.permission,
  ]);
  final String id;
  final String labelKey;
  final IconData icon;
  final Widget Function() build;

  /// null = every role can open this page.
  final Permission? permission;
}

class _GroupDef {
  const _GroupDef(this.labelKey, this.pages);
  final String? labelKey;
  final List<_PageDef> pages;
}

final _groups = <_GroupDef>[
  if (!PosProductBoundary.legacyShopsEnabled)
    _GroupDef('settingsGroupAccount', [
      _PageDef(
        SettingsPages.posServices,
        'posServicesTitle',
        Icons.workspace_premium_outlined,
        () => const CloudNativeServicesPage(),
        Permission.manageAccountAndCloud,
      ),
    ]),
  if (PosProductBoundary.legacyShopsEnabled)
    _GroupDef('settingsGroupAccount', [
      _PageDef(
        SettingsPages.account,
        'caveAccount',
        Icons.cloud_outlined,
        () => const AccountTab(),
        Permission.manageAccountAndCloud,
      ),
      _PageDef(
        SettingsPages.subscription,
        'settingsPagePlanBilling',
        Icons.workspace_premium_outlined,
        () => const SubscriptionPage(),
        Permission.manageAccountAndCloud,
      ),
      _PageDef(
        SettingsPages.cloudSync,
        'cloudSync',
        Icons.cloud_sync_outlined,
        () => const PremiumFeature(
          feature: 'DESKTOP_SYNC',
          child: CloudSyncPage(),
        ),
        Permission.manageAccountAndCloud,
      ),
    ]),
  _GroupDef('settingsGroupShop', [
    _PageDef(
      SettingsPages.shop,
      'shop',
      Icons.storefront_outlined,
      () => const ShopPage(),
      Permission.manageShopSettings,
    ),
    _PageDef(
      SettingsPages.currencies,
      'currencies',
      Icons.attach_money,
      () => const CurrencyTab(),
      Permission.manageShopSettings,
    ),
    _PageDef(
      SettingsPages.others,
      'settingsPagePosProducts',
      Icons.tune,
      () => const OthersTab(),
      Permission.manageShopSettings,
    ),
  ]),
  _GroupDef('settingsGroupPeople', [
    _PageDef(
      SettingsPages.localOwner,
      'localOwner',
      Icons.person_outline,
      () => const LocalOwnerTab(),
      Permission.manageUsers,
    ),
    _PageDef(
      SettingsPages.users,
      'localEmployees',
      Icons.group_outlined,
      () => const UserManagementScreen(),
      Permission.manageUsers,
    ),
    _PageDef(
      SettingsPages.security,
      'securityAccess',
      Icons.security_outlined,
      () => const SecurityTab(),
      Permission.manageUsers,
    ),
  ]),
  _GroupDef('settingsGroupReceiptsDevices', [
    _PageDef(
      SettingsPages.receipt,
      'receiptCustomization',
      Icons.receipt_long_outlined,
      () => const ReceiptCustomizationTab(),
      Permission.manageShopSettings,
    ),
    _PageDef(
      SettingsPages.hardware,
      'hardwareSetup',
      Icons.print_outlined,
      () => const HardwareTab(),
      Permission.manageShopSettings,
    ),
    _PageDef(
      SettingsPages.localPrintQueue,
      'localPrintQueue',
      Icons.print_outlined,
      () => const LocalPrintHardwareScreen(),
      Permission.manageShopSettings,
    ),
    _PageDef(
      SettingsPages.customerDisplay,
      'customerDisplay',
      Icons.desktop_windows_outlined,
      () => const PremiumFeature(
        feature: 'CUSTOMER_DISPLAY',
        child: CustomerDisplaySettingsPage(),
      ),
      Permission.manageShopSettings,
    ),
  ]),
  _GroupDef('settingsGroupApp', [
    _PageDef(
      SettingsPages.app,
      'settingsPageApp',
      Icons.palette_outlined,
      () => const AppSettingsPage(),
    ),
  ]),
  _GroupDef('settingsGroupData', [
    _PageDef(
      SettingsPages.maintenance,
      'settingsPageMaintenance',
      Icons.inventory_2_outlined,
      () => const MaintenanceTab(),
      Permission.manageUsers,
    ),
    _PageDef(
      SettingsPages.backup,
      'backupRestore',
      Icons.backup_outlined,
      () => const BackupTab(),
      Permission.manageBackup,
    ),
  ]),
];

final _allPages = [for (final g in _groups) ...g.pages];

List<_GroupDef> _visibleGroups(String? role, {bool hideCloud = false}) => [
  for (final g in _groups)
    if (g.pages.any(
      (p) =>
          (!hideCloud || p.id != SettingsPages.cloudSync) &&
          (p.permission == null || roleCan(role, p.permission!)),
    ))
      _GroupDef(g.labelKey, [
        for (final p in g.pages)
          if ((!hideCloud || p.id != SettingsPages.cloudSync) &&
              (p.permission == null || roleCan(role, p.permission!)))
            p,
      ]),
];

/// The page (and, for the App page, the tab) a requested id opens: old ids
/// land on the page that replaced them.
({String page, String? appTab}) resolveSettingsPage(String? requested) =>
    switch (requested) {
      null => (page: SettingsPages.localOwner, appTab: null),
      SettingsPages.account ||
      SettingsPages.subscription ||
      SettingsPages.cloudSync ||
      SettingsPages.legacyAccountCloud
          when !PosProductBoundary.legacyShopsEnabled =>
        (page: SettingsPages.localOwner, appTab: null),
      SettingsPages.legacyAccountCloud => (
        page: SettingsPages.account,
        appTab: null,
      ),
      SettingsPages.legacyBranding => (page: SettingsPages.shop, appTab: null),
      SettingsPages.language ||
      SettingsPages.appearance ||
      SettingsPages.fonts => (page: SettingsPages.app, appTab: requested),
      _ => (page: requested, appTab: null),
    };

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.initialPage});

  final String? initialPage;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late String _selected;

  /// The App page's tab a deep link asked for (language, appearance, fonts).
  String? _appTab;

  @override
  void initState() {
    super.initState();
    // Clamped to whatever this role can actually see in build() below - a
    // deep link or a stale saved id just falls back to the first visible
    // page instead of showing a page a cashier/manager isn't allowed to see.
    final r = resolveSettingsPage(widget.initialPage);
    _selected = r.page;
    _appTab = r.appTab;
  }

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialPage != null &&
        widget.initialPage != oldWidget.initialPage) {
      final r = resolveSettingsPage(widget.initialPage);
      _selected = r.page;
      _appTab = r.appTab;
    }
  }

  static const double _sidebarWidth = 236;
  static const double _wideBreakpoint = 820;

  Widget _sidebar(
    BuildContext context,
    AppLocalizations t,
    int pendingCount,
    List<_GroupDef> groups,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: _sidebarWidth,
      decoration: BoxDecoration(
        border: Border(
          right: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      child: ListView(
        key: const ValueKey('settings-pages-list'),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        children: [
          for (final group in groups) ...[
            if (group.labelKey != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
                child: Text(
                  t.tr(group.labelKey!).toUpperCase(),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            for (final page in group.pages)
              ListTile(
                dense: true,
                selected: page.id == _selected,
                selectedTileColor: cs.primaryContainer.withValues(alpha: 0.5),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                leading: Icon(page.icon, size: 20),
                title: Text(t.tr(page.labelKey)),
                trailing:
                    page.id == SettingsPages.cloudSync && pendingCount > 0
                        ? Badge(
                          label: Text('$pendingCount'),
                          backgroundColor: cs.error,
                        )
                        : null,
                onTap: () => setState(() => _selected = page.id),
              ),
          ],
        ],
      ),
    );
  }

  Widget _compactPicker(AppLocalizations t, List<_PageDef> pages) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: DropdownButtonFormField<String>(
        initialValue: _selected,
        isExpanded: true,
        decoration: const InputDecoration(
          isDense: true,
          border: OutlineInputBorder(),
        ),
        items: [
          for (final page in pages)
            DropdownMenuItem(
              value: page.id,
              child: Row(
                children: [
                  Icon(page.icon, size: 18),
                  const SizedBox(width: 10),
                  Text(t.tr(page.labelKey)),
                ],
              ),
            ),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _selected = v);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final pendingCount = ref.watch(cloudSyncPendingCountProvider).value ?? 0;
    final role = ref.watch(currentUserProvider)?.role;
    final groups = _visibleGroups(
      role,
      hideCloud:
          ref.watch(showPremiumFeaturesProvider).valueOrNull == false &&
          !ref.watch(premiumFeatureAvailableProvider('DESKTOP_SYNC')),
    );
    final pages = [for (final g in groups) ...g.pages];
    if (pages.isNotEmpty && !pages.any((p) => p.id == _selected)) {
      _selected = pages.first.id;
    }
    final page = pages.firstWhere(
      (p) => p.id == _selected,
      orElse: () => _allPages.first,
    );
    final content = KeyedSubtree(
      key: ValueKey(page.id == SettingsPages.app ? 'app-$_appTab' : page.id),
      child:
          page.id == SettingsPages.app
              ? AppSettingsPage(initialTab: _appTab)
              : page.build(),
    );

    return AppShell(
      currentRoute: Routes.settings,
      body: Column(
        children: [
          ResponsivePageHeader(
            title: t.tr('settings'),
            actions: [
              if (_selected == SettingsPages.cloudSync)
                const SettingHelpButton(topic: 'sync'),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth >= _wideBreakpoint) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sidebar(context, t, pendingCount, groups),
                      Expanded(child: content),
                    ],
                  );
                }
                return Column(
                  children: [
                    _compactPicker(t, pages),
                    Expanded(child: content),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
