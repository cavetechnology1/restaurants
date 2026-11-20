import 'package:cave_restaurants/features/shared/nav_menu.dart';
import 'package:cave_restaurants/features/shared/profile_ui.dart';
import 'package:cave_restaurants/features/shared/powered_by_cave.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/features/shared/notification_bell.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/shortcuts/shortcut_keys.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import 'dart:io';
import 'package:cave_restaurants/features/auth/pin_switch_dialog.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Persistent side navigation for the main app shell.
class AppSidebar extends ConsumerStatefulWidget {
  const AppSidebar({super.key, required this.currentRoute});
  final String currentRoute;

  @override
  ConsumerState<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends ConsumerState<AppSidebar> {
  bool _collapsedManually = false;
  final _scroll = ScrollController();
  String _appVersion = 'v-';

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    final value = await AppInfoService.versionLabel();
    if (!mounted) return;
    setState(() => _appVersion = value);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _showCompanyInfoDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _CompanyInfoDialog(appVersion: _appVersion),
    );
  }

  Widget _logoWidget(String? path, {double size = 40}) {
    bool canReadFile(String? filePath) {
      if (filePath == null || filePath.isEmpty) return false;
      try {
        final file = File(filePath);
        if (!file.existsSync()) return false;
        final handle = file.openSync(mode: FileMode.read);
        handle.closeSync();
        return true;
      } catch (_) {
        return false;
      }
    }

    if (path == null || path.isEmpty) {
      return Image.asset(
        'assets/images/cave_restaurants_logo.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
      );
    }
    if (path.startsWith('assets/')) {
      return Image.asset(path, width: size, height: size, fit: BoxFit.contain);
    }
    if (!canReadFile(path)) {
      return Image.asset(
        'assets/images/cave_restaurants_logo.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
      );
    }
    return Image.file(
      File(path),
      width: size,
      height: size,
      fit: BoxFit.contain,
      errorBuilder:
          (_, __, ___) => Image.asset(
            'assets/images/cave_restaurants_logo.png',
            width: size,
            height: size,
            fit: BoxFit.contain,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final shopAsync = ref.watch(shopProfileProvider);
    final cs = Theme.of(context).colorScheme;
    final t = AppLocalizations.of(context);

    String roleLabel(String? role) {
      switch (role) {
        case 'owner':
          return t.tr('adminRole');
        case 'manager':
          return t.tr('shopAdminRole');
        case 'cashier':
          return t.tr('cashier');
        default:
          return role ?? '';
      }
    }

    final shopName = shopAsync.maybeWhen(
      data: (shop) => shop.localizedName(arabic: t.isRtl),
      orElse: () => t.isRtl ? 'المتجر' : 'Shop',
    );

    final shopLogoPath = shopAsync.maybeWhen(
      data: (shop) => shop.logoPath,
      orElse: () => null,
    );

    final wideScreen = MediaQuery.of(context).size.width > 1100;
    final isExtended = wideScreen && !_collapsedManually;

    // (icon, label, route, permission) - permission null means every role
    // sees it. Filtered once here so the rendered list, the selected index,
    // and taps all agree on the same positions - there is no separate
    // index table to drift out of sync with this one.
    final restaurant = ref.watch(restaurantModeProvider).valueOrNull ?? false;
    final restaurantUnlocked = ref.watch(
      premiumFeatureAvailableProvider('TABLE_ORDERING'),
    );
    final showPremium =
        ref.watch(showPremiumFeaturesProvider).valueOrNull ?? true;
    final allNavEntries = [
      for (final g in posNavMenu)
        for (final i in g.items)
          if (i.route != Routes.tables && i.route != Routes.kitchen ||
              restaurant ||
              (showPremium && user?.role == 'owner') ||
              user?.role == 'waiter' ||
              user?.role == 'kitchen')
            (i.icon, t.tr(i.labelKey), i.route),
    ];
    final navEntries = [
      for (final e in allNavEntries)
        if (roleCanReachRoute(user?.role, e.$3) &&
            !(!showPremium &&
                !restaurantUnlocked &&
                (e.$3 == Routes.kitchen ||
                    (e.$3 == Routes.tables && !restaurant))))
          e,
    ];
    final selectedIndex = navEntries.indexWhere(
      (e) => e.$3 == widget.currentRoute,
    );
    // Grouped like the web console's menu (docs/navigation-spec.json); the
    // groups and their order come from posNavMenu.
    String sectionOf(String route) =>
        posNavMenu
            .firstWhere((g) => g.items.any((i) => i.route == route))
            .labelKey;
    final sectionOrder = [for (final g in posNavMenu) g.labelKey];
    final brightness = Theme.of(context).brightness;
    final border = Theme.of(context).dividerColor;
    final muted = cs.onSurfaceVariant;

    Widget sectionHeader(String key) =>
        isExtended
            ? Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 14, 12, 4),
              child: Text(
                t.tr(key).toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                  color: muted,
                ),
              ),
            )
            : Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 18),
              child: Divider(height: 1, color: border),
            );

    final userName = user?.displayName ?? '';
    final initials =
        userName.trim().isEmpty
            ? '?'
            : userName
                .trim()
                .split(RegExp(r'\s+'))
                .take(2)
                .map((w) => w.characters.first.toUpperCase())
                .join();

    return Container(
      width: isExtended ? 256.0 : 76.0,
      decoration: BoxDecoration(
        color: cs.surface,
        border: BorderDirectional(end: BorderSide(color: border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Cave brand + collapse ───────────────────
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              isExtended ? 16 : 8,
              14,
              8,
              8,
            ),
            child: Row(
              mainAxisAlignment:
                  isExtended
                      ? MainAxisAlignment.spaceBetween
                      : MainAxisAlignment.center,
              children: [
                Flexible(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _showCompanyInfoDialog(context),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _logoWidget(
                          'assets/images/cave_restaurants_logo.png',
                          size: 28,
                        ),
                        if (isExtended) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              t.tr('navAppName'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: Theme.of(context).textTheme.titleLarge?.color,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (wideScreen && isExtended)
                  IconButton(
                    tooltip: t.tr('collapseDrawer'),
                    // Icons.menu_open does not mirror by itself: in Arabic the
                    // drawer is on the right, so the arrow must point the other way.
                    icon: const MirrorInRtl(
                      child: Icon(Icons.menu_open, size: 20),
                    ),
                    onPressed: () => setState(() => _collapsedManually = true),
                  ),
              ],
            ),
          ),
          if (wideScreen && !isExtended)
            IconButton(
              tooltip: t.tr('expandDrawer'),
              icon: const Icon(Icons.menu, size: 20),
              onPressed: () => setState(() => _collapsedManually = false),
            ),
          // ── The shop, with its sync state ───────────
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: isExtended ? 12 : 10,
              vertical: 4,
            ),
            child: Tooltip(
              message: isExtended ? '' : shopName,
              child: InkWell(
                borderRadius: BorderRadius.circular(CaveTokens.radiusMd),
                onTap: () => _showCompanyInfoDialog(context),
                child: Container(
                  padding: EdgeInsets.all(isExtended ? 8 : 6),
                  decoration: BoxDecoration(
                    border: Border.all(color: border),
                    borderRadius: BorderRadius.circular(CaveTokens.radiusMd),
                  ),
                  child: Row(
                    mainAxisAlignment:
                        isExtended
                            ? MainAxisAlignment.start
                            : MainAxisAlignment.center,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _logoWidget(
                          shopLogoPath,
                          size: isExtended ? 34 : 36,
                        ),
                      ),
                      if (isExtended) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                shopName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                  color: cs.onSurface,
                                ),
                              ),
                              Consumer(
                                builder: (context, ref, _) {
                                  final synced =
                                      (ref
                                              .watch(cloudSyncEnabledProvider)
                                              .valueOrNull ??
                                          false) &&
                                      (ref
                                              .watch(
                                                cloudSyncPosSyncEnabledProvider,
                                              )
                                              .valueOrNull ??
                                          false);
                                  if (!synced) return const SizedBox.shrink();
                                  final online =
                                      ref.watch(isOnlineProvider).valueOrNull ??
                                      true;
                                  final tone =
                                      online
                                          ? CaveTone.success(brightness)
                                          : CaveTone.warning(brightness);
                                  return Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(
                                          color: tone.fg,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          online
                                              ? t.tr('cloudSyncActive')
                                              : t.tr('syncOffline'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: muted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          // ── Destinations, in sections ───────────────
          Expanded(
            child: SingleChildScrollView(
              key: const PageStorageKey('app-sidebar-scroll'),
              controller: _scroll,
              padding: EdgeInsets.symmetric(
                horizontal: isExtended ? 8 : 10,
                vertical: 4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final section in sectionOrder)
                    if (navEntries.any((e) => sectionOf(e.$3) == section)) ...[
                      sectionHeader(section),
                      for (int i = 0; i < navEntries.length; i++)
                        if (sectionOf(navEntries[i].$3) == section)
                          _SidebarNavItem(
                            icon:
                                !restaurantUnlocked &&
                                        [
                                          Routes.tables,
                                          Routes.kitchen,
                                        ].contains(navEntries[i].$3)
                                    ? Icons.lock_outline
                                    : navEntries[i].$1,
                            label:
                                !restaurantUnlocked &&
                                        [
                                          Routes.tables,
                                          Routes.kitchen,
                                        ].contains(navEntries[i].$3)
                                    ? '${navEntries[i].$2} · ${t.tr('premiumLabel')}'
                                    : navEntries[i].$2,
                            selected: i == selectedIndex,
                            isExtended: isExtended,
                            cs: cs,
                            onTap:
                                () =>
                                    _navigateToRoute(context, navEntries[i].$3),
                          ),
                    ],
                ],
              ),
            ),
          ),
          // ── Who is signed in ────────────────────────
          Container(
            padding: EdgeInsets.fromLTRB(
              isExtended ? 12 : 6,
              10,
              isExtended ? 6 : 6,
              10,
            ),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: border)),
            ),
            child:
                isExtended
                    ? Row(
                      children: [
                        CircleAvatar(
                          radius: 17,
                          backgroundColor: cs.primaryContainer,
                          child: Text(
                            initials,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: cs.onPrimaryContainer,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                userName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                  color: cs.onSurface,
                                ),
                              ),
                              Text(
                                '${roleLabel(user?.role)} · $_appVersion',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11.5, color: muted),
                              ),
                            ],
                          ),
                        ),
                        if ((user?.role == 'owner' || user?.role == 'manager'))
                          const NotificationBell(),
                        IconButton(
                          tooltip: t.tr('switchUser'),
                          icon: const Icon(
                            Icons.switch_account_outlined,
                            size: 19,
                          ),
                          onPressed: () => showPinSwitch(context, ref),
                        ),
                        if (ref.watch(authBypassEnabledProvider).valueOrNull ==
                            false)
                          IconButton(
                            tooltip: t.tr('logout'),
                            icon: Icon(Icons.logout, size: 19, color: cs.error),
                            onPressed: () {
                              ref.read(currentUserProvider.notifier).state =
                                  null;
                              Navigator.of(
                                context,
                              ).pushReplacementNamed(Routes.login);
                            },
                          ),
                      ],
                    )
                    : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Tooltip(
                          message: '$userName · ${roleLabel(user?.role)}',
                          child: CircleAvatar(
                            radius: 16,
                            backgroundColor: cs.primaryContainer,
                            child: Text(
                              initials,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: cs.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        if ((user?.role == 'owner' || user?.role == 'manager'))
                          const NotificationBell(size: 18),
                        IconButton(
                          tooltip: t.tr('switchUser'),
                          icon: const Icon(
                            Icons.switch_account_outlined,
                            size: 18,
                          ),
                          onPressed: () => showPinSwitch(context, ref),
                        ),
                        if (ref.watch(authBypassEnabledProvider).valueOrNull ==
                            false)
                          IconButton(
                            tooltip: t.tr('logout'),
                            icon: Icon(Icons.logout, size: 18, color: cs.error),
                            onPressed: () {
                              ref.read(currentUserProvider.notifier).state =
                                  null;
                              Navigator.of(
                                context,
                              ).pushReplacementNamed(Routes.login);
                            },
                          ),
                      ],
                    ),
          ),
          // ── Powered by Cave (the Cave design system's line) ──
          if (isExtended)
            const Padding(
              padding: EdgeInsets.only(bottom: 6),
              child: PoweredByCave(),
            ),
        ],
      ),
    );
  }

  void _navigateToRoute(BuildContext context, String route) {
    if (route != widget.currentRoute) {
      navigateWorkspace(context, route);
    }
  }
}

/// Wraps a page body with the sidebar, global keyboard shortcuts,
/// and the silent update notification banner.
class AppShell extends ConsumerWidget {
  const AppShell({
    super.key,
    required this.currentRoute,
    required this.body,
    this.primary = false,
  });
  final bool primary;
  final String currentRoute;
  final Widget body;

  void _handleShortcut(BuildContext context, WidgetRef ref, String route) {
    if (route == currentRoute) return;
    final role = ref.read(currentUserProvider)?.role;
    if (!roleCanReachRoute(role, route)) return;
    navigateWorkspace(context, route);
  }

  Future<void> _toggleFullscreen() async {
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    final isFull = await windowManager.isFullScreen();
    await windowManager.setFullScreen(!isFull);
  }

  Widget _buildUpdateBanner(
    BuildContext context,
    WidgetRef ref,
    UpdateCheckResult result,
    AppLocalizations t,
  ) {
    final isRequired = result.status == UpdateCheckStatus.updateRequired;
    final cs = Theme.of(context).colorScheme;
    final bannerColor = isRequired ? cs.errorContainer : cs.secondaryContainer;
    final onBannerColor =
        isRequired ? cs.onErrorContainer : cs.onSecondaryContainer;

    return Material(
      color: bannerColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(
              isRequired
                  ? Icons.warning_amber_rounded
                  : Icons.system_update_alt,
              color: onBannerColor,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isRequired
                        ? t.tr('updateRequired')
                        : t.tr('updateAvailable'),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: onBannerColor,
                      fontSize: 13,
                    ),
                  ),
                  if ((result.latestVersion ?? '').isNotEmpty)
                    Text(
                      '${t.tr('latestVersion')}: \u2066${result.latestVersion}\u2069',
                      style: TextStyle(
                        fontSize: 12,
                        color: onBannerColor.withValues(alpha: 0.75),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // "Skip this version" only for optional updates
            if (!isRequired)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: onBannerColor),
                onPressed: () async {
                  if ((result.latestVersion ?? '').isNotEmpty) {
                    await ref
                        .read(preferencesServiceProvider)
                        .setString(
                          'skipped_update_version',
                          result.latestVersion!,
                        );
                  }
                  ref.read(updateBannerDismissedProvider.notifier).state = true;
                },
                child: Text(t.tr('updateSkipVersion')),
              ),
            if (!isRequired)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: onBannerColor),
                onPressed:
                    () =>
                        ref.read(updateBannerDismissedProvider.notifier).state =
                            true,
                child: Text(t.tr('updateRemindLater')),
              ),
            const SizedBox(width: 4),
            FilledButton.icon(
              icon: const Icon(Icons.download, size: 16),
              label: Text(t.tr('downloadUpdate')),
              style: FilledButton.styleFrom(
                backgroundColor: isRequired ? cs.error : cs.primary,
                foregroundColor: isRequired ? cs.onError : cs.onPrimary,
              ),
              onPressed: () async {
                if ((result.downloadUrl ?? '').isNotEmpty) {
                  await launchUrl(
                    Uri.parse(result.downloadUrl!),
                    mode: LaunchMode.externalApplication,
                  );
                }
                if (!isRequired) {
                  ref.read(updateBannerDismissedProvider.notifier).state = true;
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  /// A slim, non-blocking strip - not a popup or a modal, since staying
  /// usable while offline is this app's whole design strength. Only takes
  /// up space when there's actually something to say (offline, or items
  /// waiting to sync); invisible the rest of the time. Never shown at all
  /// for a shop that's never linked cloud sync - offline/online state
  /// isn't meaningful to them.
  Widget? _buildSyncStatusBar(BuildContext context, WidgetRef ref) {
    final syncEnabled = ref.watch(cloudSyncEnabledProvider).valueOrNull;
    if (syncEnabled != true) return null;

    final isOnline = ref.watch(isOnlineProvider).valueOrNull ?? true;
    final pendingCount =
        ref.watch(cloudSyncPendingCountProvider).valueOrNull ?? 0;
    final activity = ref.watch(cloudSyncActivityProvider).valueOrNull;
    final status = ref.watch(cloudSyncSyncStatusProvider).valueOrNull;
    final syncing = activity?.running ?? false;
    final incomplete =
        (status?.failures.isNotEmpty ?? false) ||
        (status?.hasOrderReview ?? false);
    if (isOnline && pendingCount == 0 && !syncing && !incomplete) return null;

    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final label =
        !isOnline
            ? t.tr('syncOffline')
            : syncing
            ? t.tr('syncInProgress')
            : incomplete
            ? t.tr('syncIncompleteTitle')
            : t
                .tr('cloudSyncPendingItems')
                .replaceAll('{count}', '$pendingCount');
    return Material(
      color: isOnline ? cs.secondaryContainer : cs.errorContainer,
      child: InkWell(
        onTap:
            () => navigateWorkspace(
              context,
              Routes.settings,
              arguments: 'cloudSync',
            ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                syncing
                    ? Icons.sync
                    : incomplete
                    ? Icons.sync_problem
                    : isOnline
                    ? Icons.cloud_upload_outlined
                    : Icons.cloud_off,
                size: 14,
                color: isOnline ? cs.onSecondaryContainer : cs.onErrorContainer,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  color:
                      isOnline ? cs.onSecondaryContainer : cs.onErrorContainer,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Subscription / clock warnings. Shown for every shop that owns a license,
  /// offline or not, so nobody first finds out by being unable to add a
  /// product. Never blocks anything itself - selling always keeps working.
  Widget? _buildLicenseBanner(BuildContext context, WidgetRef ref) {
    final storage = ref.watch(localStorageHealthProvider).valueOrNull;
    if (storage?.lowSpace == true) {
      return MaterialBanner(
        content: Text(AppLocalizations.of(context).tr('localDiskLow')),
        actions: [
          TextButton(
            onPressed:
                () => navigateWorkspace(
                  context,
                  Routes.settings,
                  arguments: 'backup',
                ),
            child: Text(AppLocalizations.of(context).tr('backup')),
          ),
        ],
      );
    }
    final status = ref.watch(licenseStatusProvider).valueOrNull;
    if (status == null || !status.needsAttention) return null;

    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    final String message;
    final Color bg;
    final Color fg;
    final IconData icon;

    final checkingClock =
        ref.watch(clockVerificationProvider).valueOrNull ??
        TrustedClock.instance.verifying.value;
    if (checkingClock &&
        (status.clockWarning ||
            status.state == LicenseState.clockVerifyRequired)) {
      message = t.tr('licenseBannerClockChecking');
      bg = cs.secondaryContainer;
      fg = cs.onSecondaryContainer;
      icon = Icons.sync;
    } else if (status.state == LicenseState.clockVerifyRequired) {
      message = t.tr('licenseBannerClockVerify');
      bg = cs.errorContainer;
      fg = cs.onErrorContainer;
      icon = Icons.schedule;
    } else if (status.state == LicenseState.expired) {
      message = t.tr('licenseBannerExpired');
      bg = cs.errorContainer;
      fg = cs.onErrorContainer;
      icon = Icons.lock_outline;
    } else if (status.clockWarning) {
      final hours = status.clock.runtimeLeft.inHours;
      message = t
          .tr('licenseBannerClockWarning')
          .replaceAll('{hours}', '$hours');
      bg = cs.tertiaryContainer;
      fg = cs.onTertiaryContainer;
      icon = Icons.schedule;
    } else if (status.state == LicenseState.inGrace) {
      message = t
          .tr('licenseBannerGrace')
          .replaceAll('{days}', '${status.graceDaysLeft ?? 0}');
      bg = cs.tertiaryContainer;
      fg = cs.onTertiaryContainer;
      icon = Icons.warning_amber;
    } else {
      message = t
          .tr('licenseBannerEndsSoon')
          .replaceAll('{days}', '${status.daysLeft ?? 0}');
      bg = cs.secondaryContainer;
      fg = cs.onSecondaryContainer;
      icon = Icons.info_outline;
    }

    return Material(
      color: bg,
      child: InkWell(
        onTap:
            () => navigateWorkspace(
              context,
              Routes.settings,
              arguments: 'subscription',
            ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(fontSize: 12.5, color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!primary && WorkspaceScope.maybeOf(context) != null) return body;
    final t = AppLocalizations.of(context);
    final updateAsync = ref.watch(silentUpdateCheckProvider);
    final bannerDismissed = ref.watch(updateBannerDismissedProvider);
    final updateResult = updateAsync.valueOrNull;
    final showBanner = updateResult != null && !bannerDismissed;
    final syncStatusBar = _buildSyncStatusBar(context, ref);
    final licenseBanner = _buildLicenseBanner(context, ref);

    return Scaffold(
      body: Column(
        children: [
          if (showBanner) _buildUpdateBanner(context, ref, updateResult, t),
          if (licenseBanner != null) licenseBanner,
          if (syncStatusBar != null) syncStatusBar,
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                PosShortcutKeys.dashboard:
                    () => _handleShortcut(context, ref, Routes.dashboard),
                PosShortcutKeys.newOrder:
                    () => _handleShortcut(context, ref, Routes.pos),
                PosShortcutKeys.products:
                    () => _handleShortcut(context, ref, Routes.products),
                PosShortcutKeys.customers:
                    () => _handleShortcut(context, ref, Routes.customers),
                PosShortcutKeys.orderHistory:
                    () => _handleShortcut(context, ref, Routes.orderHistory),
                PosShortcutKeys.categories:
                    () => _handleShortcut(context, ref, Routes.categories),
                PosShortcutKeys.analytics:
                    () => _handleShortcut(context, ref, Routes.analytics),
                PosShortcutKeys.dues:
                    () => _handleShortcut(context, ref, Routes.dues),
                PosShortcutKeys.settings:
                    () => _handleShortcut(context, ref, Routes.settings),
                PosShortcutKeys.fullscreen: _toggleFullscreen,
                PosShortcutKeys.shortcutsHelp:
                    () => showShortcutsDialog(context, t.tr),
              },
              child: Focus(
                autofocus: true,
                child: HeroMode(
                  enabled: false,
                  child: Row(
                    children: [
                      AppSidebar(currentRoute: currentRoute),
                      const VerticalDivider(width: 1, thickness: 1),
                      Expanded(child: body),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.isExtended,
    required this.cs,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool isExtended;
  final ColorScheme cs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? cs.onPrimaryContainer : cs.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Tooltip(
        message: isExtended ? '' : label,
        preferBelow: false,
        waitDuration: const Duration(milliseconds: 500),
        child: Material(
          color: selected ? cs.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(CaveTokens.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(CaveTokens.radiusMd),
            onTap: onTap,
            child: SizedBox(
              height: 40,
              child: Row(
                mainAxisAlignment:
                    isExtended
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                children: [
                  if (isExtended) const SizedBox(width: 12),
                  Icon(icon, size: 20, color: fg),
                  if (isExtended) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color:
                              selected ? cs.onPrimaryContainer : cs.onSurface,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompanyInfoDialog extends StatefulWidget {
  const _CompanyInfoDialog({required this.appVersion});

  final String appVersion;

  @override
  State<_CompanyInfoDialog> createState() => _CompanyInfoDialogState();
}

class _CompanyInfoDialogState extends State<_CompanyInfoDialog> {
  static const _email = 'info@cave.technology';
  static const _phone = '+96181804403';
  static const _handle = '@cavetechnology';
  String? _failedContactUrl;
  int _contactAttempt = 0;
  bool _copyFailed = false;
  int _copyAttempt = 0;

  Future<void> _openContact(String url) async {
    final attempt = ++_contactAttempt;
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // A missing desktop handler or plugin failure is a recoverable UI state.
    }
    if (!mounted || attempt != _contactAttempt) return;
    setState(() => _failedContactUrl = opened ? null : url);
  }

  Future<void> _copyContacts(AppLocalizations t) async {
    final attempt = ++_copyAttempt;
    try {
      await Clipboard.setData(
        ClipboardData(
          text: [
            t.tr('brandDisplay'),
            '${t.tr('email')}: $_email',
            '${t.tr('phone')}: $_phone',
            '${t.tr('whatsapp')}: $_phone',
            '${t.tr('socialMediaHandles')}: $_handle',
            '${t.tr('linkedin')}: $_handle',
            '${t.tr('appVersion')}: ${widget.appVersion}',
          ].join('\n'),
        ),
      );
    } catch (_) {
      if (mounted && attempt == _copyAttempt) {
        setState(() => _copyFailed = true);
      }
      return;
    }
    if (!mounted || attempt != _copyAttempt) return;
    setState(() => _copyFailed = false);
    CaveToast.show(context, t.tr('copied'));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final unavailable = t.tr('companyLinkNotConfigured');

    Widget contact({
      required IconData icon,
      required String label,
      required String value,
      required String url,
    }) => _InfoRow(
      icon: icon,
      label: t.tr(label),
      value: value,
      forceLtr: true,
      onTap: () => _openContact(url),
      errorText:
          _failedContactUrl == url ? t.tr('companyContactOpenFailed') : null,
    );

    return AlertDialog(
      // Title and content share a scroll view; actions remain reachable at
      // narrow desktop sizes and with large English or Arabic text.
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      title: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/images/cave_logo.png',
              width: 28,
              height: 28,
              errorBuilder: (_, __, ___) => const Icon(Icons.info),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(t.tr('companyInfo'))),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t.tr('brandDisplay'),
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            // These product links are not configured in this independent
            // snapshot. Do not launch placeholders or imply legal readiness.
            _InfoRow(
              icon: Icons.language,
              label: t.tr('website'),
              value: unavailable,
            ),
            contact(
              icon: Icons.email,
              label: 'email',
              value: _email,
              url: 'mailto:$_email',
            ),
            contact(
              icon: Icons.phone,
              label: 'phone',
              value: _phone,
              url: 'tel:$_phone',
            ),
            contact(
              icon: Icons.chat,
              label: 'whatsapp',
              value: _phone,
              url: 'https://wa.me/96181804403',
            ),
            _InfoRow(
              icon: Icons.alternate_email,
              label: t.tr('socialMediaHandles'),
              value: _handle,
              forceLtr: true,
            ),
            _InfoRow(
              icon: Icons.business,
              label: t.tr('linkedin'),
              value: _handle,
              forceLtr: true,
            ),
            const SizedBox(height: 8),
            _InfoRow(
              icon: Icons.gavel,
              label: t.tr('terms'),
              value: unavailable,
            ),
            _InfoRow(
              icon: Icons.privacy_tip,
              label: t.tr('privacy'),
              value: unavailable,
            ),
            const SizedBox(height: 8),
            Text(
              '${t.tr('appVersion')}: ${widget.appVersion}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        if (_copyFailed)
          SizedBox(
            width: double.infinity,
            child: Semantics(
              liveRegion: true,
              child: Text(
                t.tr('companyContactCopyFailed'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        TextButton.icon(
          onPressed: () => _copyContacts(t),
          icon: const Icon(Icons.copy, size: 16),
          label: Text(t.tr('copy')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('close')),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.forceLtr = false,
    this.onTap,
    this.errorText,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool forceLtr;
  final VoidCallback? onTap;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 18),
      title: Text(label, style: Theme.of(context).textTheme.labelMedium),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Directionality(
            textDirection:
                forceLtr ? TextDirection.ltr : Directionality.of(context),
            child: Text(value),
          ),
          if (errorText != null)
            Semantics(
              liveRegion: true,
              child: Text(
                errorText!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      trailing:
          onTap == null
              ? null
              : IconButton(
                icon: const Icon(Icons.open_in_new, size: 16),
                onPressed: onTap,
              ),
      onTap: onTap,
    );
  }
}
