import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/shared/profile_ui.dart';
import 'package:cave_restaurants/features/shared/registration_card.dart';
import 'google_device_sign_in.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class AccountTab extends ConsumerStatefulWidget {
  const AccountTab({super.key, this.embedded = false});
  final bool embedded;
  @override
  ConsumerState<AccountTab> createState() => _AccountTabState();
}

class _AccountTabState extends ConsumerState<AccountTab>
    with WidgetsBindingObserver {
  // The linked email is only a local sign-in indicator, not a profile source.
  String? _email, _appVersion;
  CanonicalAccountProfile? _profile;
  Timer? _profileExpiry;
  StreamSubscription<String>? _profileInvalidations;
  int _profileGeneration = 0;
  bool _foreground = true;

  void _clearProfile() {
    _profileGeneration++;
    _profileExpiry?.cancel();
    _profileExpiry = null;
    if (mounted && _profile != null) setState(() => _profile = null);
  }

  bool _refreshing = false, _refreshAgain = false, _signingOut = false;
  Future<void>? _refreshTask;
  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _profileInvalidations = ref
        .read(cloudSyncServiceProvider)
        .accountProfileInvalidations
        .listen((project) {
          if (project != 'restaurants-unconfigured') return;
          _clearProfile();
          if (_refreshTask != null && !_signingOut) _refreshAgain = true;
        }, onError: (_) => _clearProfile());
    _refresh();
    AppInfoService.versionLabel().then((v) {
      if (mounted) setState(() => _appVersion = v);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _profileGeneration++;
    _profileExpiry?.cancel();
    _profileInvalidations?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _clearProfile();
    if (_foreground) _refresh();
  }

  Future<void> _refresh() {
    if (!mounted || _signingOut) return Future<void>.value();
    if (_refreshTask != null) {
      _refreshAgain = true;
      return _refreshTask!;
    }
    final task = _refreshLoop();
    _refreshTask = task;
    return task.whenComplete(() => _refreshTask = null);
  }

  Future<void> _refreshLoop() async {
    do {
      _refreshAgain = false;
      await _performRefresh();
    } while (_refreshAgain && mounted && !_signingOut);
  }

  Future<void> _performRefresh() async {
    if (_refreshing) return;
    _clearProfile();
    final generation = _profileGeneration;
    setState(() => _refreshing = true);
    try {
      final cloud = ref.read(cloudSyncServiceProvider);
      final email = await cloud.getLinkedEmail();
      if (mounted) setState(() => _email = email);
      if (email?.isNotEmpty == true &&
          (ref.read(isOnlineProvider).valueOrNull ?? true)) {
        // Activation must not depend on an optional profile lookup succeeding.
        if (await cloud.refreshRegistration() && mounted) {
          ref.invalidate(localCapacityProvider);
        }
        // This optional read has a separate default-off purpose gate. No
        // product Auth/users fields or persisted personal cache are fallbacks.
        if (_foreground) {
          final profile = await cloud.fetchCanonicalAccountProfile();
          if (mounted &&
              generation == _profileGeneration &&
              !_signingOut &&
              _foreground &&
              (ref.read(isOnlineProvider).valueOrNull ?? true) &&
              profile?.isFresh == true) {
            setState(() => _profile = profile);
            _profileExpiry = Timer(profile!.remainingLifetime, _clearProfile);
          }
        }
      }
    } catch (_) {
      /* Local sign-in state and verified activation stay available offline. */
    } finally {
      if (mounted) {
        ref.invalidate(cloudSyncLinkedEmailProvider);
        ref.invalidate(cloudSyncLinkedShopIdProvider);
        ref.invalidate(cloudSyncLinkedShopNameProvider);
        ref.invalidate(cloudSyncEnabledProvider);
        ref.invalidate(cloudSyncPosSyncEnabledProvider);
        ref.invalidate(cloudSyncSyncStatusProvider);
        ref.invalidate(posLicenseProvider);
        ref.invalidate(localCapacityProvider);
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _openAccount() async {
    try {
      final opened = await launchUrl(
        Uri.https('disabled.invalid', '/account'),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) throw StateError('browser');
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('browserOpenFailed'),
        );
      }
    }
  }

  Future<void> _signOut() async {
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('accountSignOut')),
            content: Text(t.tr('caveSignOutBody')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    _clearProfile();
    setState(() => _signingOut = true);
    try {
      await _refreshTask;
      if (!mounted) return;
      await ref.read(cloudSyncServiceProvider).unlinkAccount();
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
    if (!mounted) return;
    setState(() {
      _email = null;
    });
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final online = ref.watch(isOnlineProvider).valueOrNull ?? true;
    ref.listen(isOnlineProvider, (previous, next) {
      if (next.valueOrNull != true) _clearProfile();
      if (next.valueOrNull == true && previous?.valueOrNull != true) {
        _refresh();
      }
    });
    final profile =
        online && _foreground && !_signingOut && _profile?.isFresh == true
            ? _profile
            : null;
    final unlimited =
        ref.watch(localCapacityProvider).valueOrNull?['products'] == 0;
    final signedIn = _email?.isNotEmpty == true;
    final license = ref.watch(licenseStatusProvider).valueOrNull;
    final activeLicense =
        license != null && !license.softLocked ? license.license : null;
    String when(DateTime? d) => d == null ? '' : _date(d);
    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RegistrationCard(
                signedIn: signedIn,
                activating: _refreshing,
                onRetry: online && !_refreshing ? _refresh : null,
              ),
              if (signedIn) ...[
                ProfileHeader(
                  busy: _refreshing,
                  avatar:
                      profile == null
                          ? const Icon(Icons.account_circle_outlined, size: 76)
                          : ProfileAvatar(
                            image:
                                profile.avatarBytes == null
                                    ? null
                                    : ResizeImage.resizeIfNeeded(
                                      128,
                                      128,
                                      MemoryImage(profile.avatarBytes!),
                                    ),
                            initials: initialsOf(profile.displayName),
                          ),
                  title: profile?.displayName ?? t.tr('caveAccount'),
                  secondary: profile?.displayNameAr,
                  subtitle: t.tr('accProfileManagedInAccounts'),
                  chips: [
                    CaveBadge(
                      t.tr(unlimited ? 'accOfflineReady' : 'accGuest'),
                      kind:
                          unlimited
                              ? CaveToneKind.success
                              : CaveToneKind.neutral,
                    ),
                  ],
                  actions: [
                    FilledButton.icon(
                      onPressed: online ? _openAccount : null,
                      icon: const Icon(Icons.open_in_browser),
                      label: Text(t.tr('manageCaveAccount')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _refreshing ? null : _refresh,
                      icon: const Icon(Icons.refresh),
                      label: Text(t.tr('refresh')),
                    ),
                    TextButton(
                      onPressed: _signingOut ? null : _signOut,
                      child: Text(t.tr('accountSignOut')),
                    ),
                  ],
                ),
                if (!online) ...[
                  const SizedBox(height: 8),
                  SettingsOfflineNote(text: t.tr('accProfileOffline')),
                ],
                kSettingsSectionGap,
                if (profile == null)
                  SettingsSectionCard(
                    icon: Icons.person_outline,
                    title: t.tr('accountDetails'),
                    child: Text(t.tr('accProfileUnavailable')),
                  )
                else
                  ProfileFacts(
                    icon: Icons.person_outline,
                    title: t.tr('accountDetails'),
                    facts: [
                      ProfileFact(
                        Icons.badge_outlined,
                        t.tr('accName'),
                        profile.displayName,
                      ),
                      ProfileFact(
                        Icons.translate,
                        t.tr('accNameAr'),
                        profile.displayNameAr,
                      ),
                    ],
                  ),
                kSettingsSectionGap,
                if (CloudSyncService.useCentralAccounts) ...[
                  CaveBrowserSignIn(onSignedIn: _refresh, enabled: online),
                  kSettingsSectionGap,
                ],
                const _ConnectedShopCard(),
                kSettingsSectionGap,
                ProfileFacts(
                  icon: Icons.computer_outlined,
                  title: t.tr('accThisComputer'),
                  facts: [
                    ProfileFact(
                      Icons.verified_user_outlined,
                      t.tr('accLocalCatalog'),
                      t.tr(unlimited ? 'accLocalCatalogUnlimited' : 'accGuest'),
                    ),
                    ProfileFact(
                      Icons.workspace_premium_outlined,
                      t.tr('accLicense'),
                      activeLicense == null
                          ? t.tr('accNoLicense')
                          : t
                              .tr('accLicenseValid')
                              .replaceAll('{plan}', activeLicense.planName)
                              .replaceAll(
                                '{date}',
                                when(activeLicense.expiresAt),
                              ),
                    ),
                    ProfileFact(
                      Icons.info_outline,
                      t.tr('accAppVersion'),
                      _appVersion,
                      ltr: true,
                    ),
                  ],
                ),
              ] else
                SettingsSectionCard(
                  icon: Icons.cloud_outlined,
                  title: t.tr('caveAccount'),
                  subtitle: t.tr('caveAccountBrowserBody'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_refreshing) const LinearProgressIndicator(),
                      CaveBrowserSignIn(onSignedIn: _refresh, enabled: online),
                      if (!online)
                        SettingsOfflineNote(text: t.tr('accountNeedsInternet')),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The shop this computer is connected to, with its plan and the way into
/// the Shop and Subscription pages.
class _ConnectedShopCard extends ConsumerWidget {
  const _ConnectedShopCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;
    final linked = shopId != null && shopId.isNotEmpty;
    final profile = ref.watch(shopProfileProvider).valueOrNull;
    final cloudName = ref.watch(cloudSyncLinkedShopNameProvider).valueOrNull;
    final status = ref.watch(licenseStatusProvider).valueOrNull;
    final license =
        status != null && !status.softLocked ? status.license : null;
    final logo = profile?.logoPath;
    ImageProvider? image;
    if (logo != null && logo.isNotEmpty && File(logo).existsSync()) {
      image = FileImage(File(logo));
    } else if (profile?.cloudLogoUrl != null &&
        profile!.cloudLogoUrl!.isNotEmpty) {
      image = NetworkImage(ApiRoute.image(profile.cloudLogoUrl!));
    }
    final name =
        (cloudName?.isNotEmpty == true ? cloudName : profile?.name) ?? '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.storefront_outlined, size: 20, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    t.tr('accConnectedShop'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (!linked)
              Text(t.tr('accNoShopConnected'))
            else
              Row(
                children: [
                  ProfileAvatar(
                    image: image,
                    initials: initialsOf(name),
                    size: 56,
                    square: true,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            if (license != null && license.planName.isNotEmpty)
                              CaveBadge(
                                license.planName,
                                kind: CaveToneKind.info,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.storefront_outlined),
                  label: Text(t.tr('accOpenShopPage')),
                  onPressed:
                      () => Navigator.of(context).pushReplacementNamed(
                        Routes.settings,
                        arguments: 'shop',
                      ),
                ),
                if (linked)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.workspace_premium_outlined),
                    label: Text(t.tr('accOpenPlanPage')),
                    onPressed:
                        () => Navigator.of(context).pushReplacementNamed(
                          Routes.settings,
                          arguments: 'subscription',
                        ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
