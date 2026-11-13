import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'dart:io';
import 'package:cave_restaurants/core/services/api_route.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/utils/image_compress.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/features/shared/profile_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'settings_shared.dart';
import 'shop_section.dart';
import 'whish_payment_section.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Settings > Shop. This computer has exactly one shop:
/// - not connected to a Cave account, it lives only here and is edited
///   offline (name, address, phone, tax ID, logo);
/// - connected, it is the Cave shop itself - the same one the web and the
///   mobile app edit - so every one of its settings is here, edited online
///   and then mirrored onto this computer (receipts, the till) so the shop
///   keeps working offline.
class ShopPage extends ConsumerStatefulWidget {
  const ShopPage({super.key});
  @override
  ConsumerState<ShopPage> createState() => _ShopPageState();
}

class _ShopPageState extends ConsumerState<ShopPage>
    with WidgetsBindingObserver {
  bool _refreshing = false;
  int _refreshCount = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ref.read(cloudSyncLinkedShopIdProvider).valueOrNull?.isNotEmpty ==
            true &&
        ref.read(isOnlineProvider).valueOrNull == true) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(cloudSyncServiceProvider).syncShopProfile();
      ref.invalidate(shopProfileProvider);
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
          _refreshCount++;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;
    final online = ref.watch(isOnlineProvider).valueOrNull ?? true;
    final linked = shopId != null && shopId.isNotEmpty;

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (PosProductBoundary.legacyShopsEnabled) ...[
                const ShopConnectionCard(),
                kSettingsSectionGap,
              ],
              if (!linked) ...[
                const _LocalShopForm(),
                kSettingsSectionGap,
                const LocalWhishPaymentSection(),
              ] else if (!online)
                _ShopProfileView(
                  key: const ValueKey('shop-profile-offline'),
                  online: false,
                  note: t.tr('shopEditNeedsInternet'),
                )
              else ...[
                _ShopProfileView(
                  key: ValueKey('shop-profile-$_refreshCount'),
                  online: true,
                  note: t.tr('onlineShopBrowserBody'),
                ),
                kSettingsSectionGap,
                SettingsSectionCard(
                  title: t.tr('onlineShop'),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.icon(
                        icon: const Icon(Icons.open_in_browser),
                        label: Text(t.tr('manageOnlineShop')),
                        onPressed: () async {
                          try {
                            final opened = await launchUrl(
                              Uri.https(
                                'disabled.invalid',
                                '/s/$shopId/settings',
                              ),
                              mode: LaunchMode.externalApplication,
                            );
                            if (!opened) throw StateError('browser');
                          } catch (_) {
                            if (context.mounted) {
                              CaveToast.show(
                                context,
                                t.tr('browserOpenFailed'),
                              );
                            }
                          }
                        },
                      ),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.refresh),
                        label: Text(t.tr('refresh')),
                        onPressed: _refreshing ? null : _refresh,
                      ),
                    ],
                  ),
                ),
                const _BranchCard(),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ── Shared bits ─────────────────────────────────────────────────────────────

/// Lets the owner pick an image, shrinks it like product photos and keeps
/// it in the app's folder as `shop_logo_<time>` (the name
/// CloudSyncService treats as "picked here, upload it").
Future<String?> pickShopImage() => pickImageFile();

/// Picks an image into the app's folder. [keepOriginal] copies it as-is -
/// for a QR code, which recompressing could make unreadable - and names it
/// `whish_qr_<time>`, never taken for a new logo.
Future<String?> pickImageFile({bool keepOriginal = false}) async {
  final result = await FilePicker.platform.pickFiles(type: FileType.image);
  final path = result?.files.firstOrNull?.path;
  if (path == null) return null;
  try {
    final dir = Directory(
      p.join((await getApplicationSupportDirectory()).path, 'logos'),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    if (keepOriginal) {
      final dest = p.join(
        dir.path,
        'whish_qr_$stamp${p.extension(path).toLowerCase()}',
      );
      await File(path).copy(dest);
      return dest;
    }
    final original = await File(path).readAsBytes();
    final compressed = await compressProductImage(original, maxSide: 800);
    final ext = compressed?.extension ?? p.extension(path).toLowerCase();
    final dest = p.join(dir.path, 'shop_logo_$stamp$ext');
    if (compressed != null && compressed.bytes.length < original.length) {
      await File(dest).writeAsBytes(compressed.bytes, flush: true);
    } else {
      await File(path).copy(dest);
    }
    return dest;
  } catch (_) {
    return null;
  }
}

ImageProvider? _imageFor({String? localPath, String? url}) {
  if (localPath != null && localPath.isNotEmpty) {
    if (localPath.startsWith('assets/')) return AssetImage(localPath);
    final f = File(localPath);
    if (f.existsSync()) return FileImage(f);
  }
  if (url != null && url.isNotEmpty) return NetworkImage(ApiRoute.image(url));
  return null;
}

class _LogoPicker extends StatelessWidget {
  const _LogoPicker({required this.image, required this.onPick, this.caption});
  final ImageProvider? image;
  final VoidCallback? onPick;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        InkWell(
          onTap: onPick,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: cs.outlineVariant),
              image:
                  image == null
                      ? null
                      : DecorationImage(
                        image: image!,
                        fit: BoxFit.cover,
                        onError: (_, _) {},
                      ),
            ),
            child:
                image == null
                    ? Icon(Icons.storefront, size: 36, color: cs.outline)
                    : null,
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OutlinedButton.icon(
                onPressed: onPick,
                icon: const Icon(Icons.upload_outlined, size: 18),
                label: Text(t.tr('shopChangeLogo')),
              ),
              if (caption != null) ...[
                const SizedBox(height: 6),
                Text(caption!, style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

InputDecoration _field(String label, {IconData? icon, String? hint}) =>
    InputDecoration(
      labelText: label,
      helperText: hint,
      prefixIcon: icon == null ? null : Icon(icon, size: 20),
      border: const OutlineInputBorder(),
      isDense: true,
    );

class _SaveBar extends StatelessWidget {
  const _SaveBar({
    required this.saving,
    required this.onSave,
    required this.label,
  });
  final bool saving;
  final VoidCallback onSave;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size(180, 48)),
          onPressed: saving ? null : onSave,
          icon:
              saving
                  ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                  : const Icon(Icons.save_outlined),
          label: Text(label),
        ),
      ),
    );
  }
}

void _snack(BuildContext context, String text, {bool error = false}) {
  CaveToast.show(context, text, success: !(error));
}

// ── Not connected: the shop on this computer only ───────────────────────────

class _LocalShopForm extends ConsumerStatefulWidget {
  const _LocalShopForm();

  @override
  ConsumerState<_LocalShopForm> createState() => _LocalShopFormState();
}

class _LocalShopFormState extends ConsumerState<_LocalShopForm> {
  final _name = TextEditingController();
  final _nameAr = TextEditingController();
  final _address = TextEditingController();
  final _phone = TextEditingController();
  final _taxId = TextEditingController();
  ShopProfile? _profile;
  String? _logoPath;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final profile = await ref.read(shopServiceProvider).getProfile();
    if (!mounted) return;
    _name.text = profile.name;
    _nameAr.text = profile.nameAr ?? '';
    _address.text = profile.address ?? '';
    _phone.text = profile.phone ?? '';
    _taxId.text = profile.taxId ?? '';
    setState(() {
      _profile = profile;
      _logoPath = profile.logoPath;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _nameAr.dispose();
    _address.dispose();
    _phone.dispose();
    _taxId.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    if (_name.text.trim().isEmpty) {
      _snack(context, t.tr('shopNameRequired'), error: true);
      return;
    }
    setState(() => _saving = true);
    String? clean(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    // copyWith keeps what this form doesn't show (base currency, receipt
    // footer, stock and scale settings) instead of blanking it.
    final updated = ShopProfile(
      name: _name.text.trim(),
      nameAr: clean(_nameAr),
      address: clean(_address),
      phone: clean(_phone),
      taxId: clean(_taxId),
      logoPath: _logoPath,
      receiptFooter: _profile!.receiptFooter,
      baseCurrency: _profile!.baseCurrency,
      cloudLogoUrl: _profile!.cloudLogoUrl,
      trackStock: _profile!.trackStock,
      scaleBarcodeConfig: _profile!.scaleBarcodeConfig,
    );
    await ref.read(shopServiceProvider).updateProfile(updated);
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _profile = updated;
    });
    _snack(context, t.tr('shopProfileSaved'));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (_profile == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          icon: Icons.storefront_outlined,
          title: t.tr('shopDetailsTitle'),
          subtitle: t.tr('shopLocalDetailsBody'),
          child: Column(
            children: [
              _LogoPicker(
                image: _imageFor(
                  localPath: _logoPath,
                  url: _profile!.cloudLogoUrl,
                ),
                caption: t.tr('shopLogoCaption'),
                onPick: () async {
                  final path = await pickShopImage();
                  if (path != null) setState(() => _logoPath = path);
                },
              ),
              const SizedBox(height: 20),
              SettingsFieldPair(
                first: TextField(
                  controller: _name,
                  decoration: _field(
                    t.tr('shopName'),
                    icon: Icons.badge_outlined,
                  ),
                ),
                second: TextField(
                  controller: _nameAr,
                  textDirection: TextDirection.rtl,
                  decoration: _field(
                    t.tr('shopNameAr'),
                    icon: Icons.badge_outlined,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _address,
                decoration: _field(
                  t.tr('address'),
                  icon: Icons.location_on_outlined,
                ),
              ),
              const SizedBox(height: 12),
              SettingsFieldPair(
                first: TextField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  textDirection: TextDirection.ltr,
                  textAlign: ltrValueAlign(context),
                  decoration: _field(t.tr('phone'), icon: Icons.phone_outlined),
                ),
                second: TextField(
                  controller: _taxId,
                  textDirection: TextDirection.ltr,
                  textAlign: ltrValueAlign(context),
                  decoration: _field(t.tr('taxId'), icon: Icons.numbers),
                ),
              ),
            ],
          ),
        ),
        _SaveBar(
          saving: _saving,
          onSave: _save,
          label: t.tr('saveShopProfile'),
        ),
      ],
    );
  }
}

// ── Connected: the shop's profile ──────────────────────────────────────────

/// The connected shop as a profile: its logo and names, status chips, and
/// its contact, business and online details. Reads the shop from the cloud
/// when online and what this computer saved when not.
class _ShopProfileView extends ConsumerStatefulWidget {
  const _ShopProfileView({super.key, required this.note, required this.online});
  final String note;
  final bool online;

  @override
  ConsumerState<_ShopProfileView> createState() => _ShopProfileViewState();
}

class _ShopProfileViewState extends ConsumerState<_ShopProfileView> {
  Map<String, dynamic>? _cloud;

  @override
  void initState() {
    super.initState();
    if (widget.online) _load();
  }

  Future<void> _load() async {
    try {
      final r = await ref.read(cloudSyncServiceProvider).fetchShopDocument();
      if (mounted && r.shop != null) setState(() => _cloud = r.shop);
    } catch (_) {
      /* Offline or signed out: the saved copy is shown. */
    }
  }

  static String? _text(Object? v) =>
      v is String && v.trim().isNotEmpty ? v.trim() : null;

  /// A translated field of the cloud shop, in the language asked for first.
  String? _translated(String field, bool arabic) {
    final tr = _cloud?['translations'];
    if (tr is! Map) return null;
    String? read(String lang) =>
        _text((tr[lang] is Map) ? (tr[lang] as Map)[field] : null);
    return arabic ? (read('ar') ?? read('en')) : (read('en') ?? read('ar'));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final arabic = t.locale.languageCode == 'ar';
    final profile = ref.watch(shopProfileProvider).valueOrNull;
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;
    final status = ref.watch(licenseStatusProvider).valueOrNull;
    final license =
        status != null && !status.softLocked ? status.license : null;
    final cloud = _cloud;

    final nameEn = _translated('name', false) ?? profile?.name ?? '';
    final nameAr = _translated('name', true) ?? profile?.nameAr;
    final title = arabic && (nameAr ?? '').isNotEmpty ? nameAr! : nameEn;
    final secondary =
        arabic
            ? (nameEn != title ? nameEn : null)
            : (nameAr != null && nameAr != title ? nameAr : null);
    final address = _translated('address', arabic) ?? profile?.address;
    final phone = _text(cloud?['phoneNumber']) ?? profile?.phone;
    final whatsapp = _text(cloud?['whatsappNumber']);
    final email = _text(cloud?['email']);
    final taxId = _text(cloud?['taxId']) ?? profile?.taxId;
    final area = _text(cloud?['area']);
    final trackStock = cloud?['stockTrackingEnabled'] ?? profile?.trackStock;
    final link =
        shopId == null || shopId.isEmpty
            ? null
            : 'https://disabled.invalid';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ProfileHeader(
          avatar: ProfileAvatar(
            image: _imageFor(
              localPath: profile?.logoPath,
              url: profile?.cloudLogoUrl,
            ),
            initials: initialsOf(title),
            size: 84,
            square: true,
          ),
          title: title.isEmpty ? '—' : title,
          secondary: secondary,
          subtitle: _translated('description', arabic),
          chips: [
            CaveBadge(
              t.tr('shopProfileSubtitleCloud'),
              kind: CaveToneKind.success,
            ),
            if (license != null && license.planName.isNotEmpty)
              CaveBadge(license.planName, kind: CaveToneKind.info),
            if (trackStock != null)
              CaveBadge(
                '${t.tr('shopStockTracking')}: ${t.tr(trackStock == true ? 'shopOn' : 'shopOff')}',
                kind: CaveToneKind.neutral,
              ),
          ],
        ),
        const SizedBox(height: 8),
        SettingsOfflineNote(text: widget.note),
        kSettingsSectionGap,
        ProfileFacts(
          icon: Icons.contact_phone_outlined,
          title: t.tr('shopContactTitle'),
          copiedLabel: t.tr('shopCopied'),
          facts: [
            ProfileFact(Icons.phone_outlined, t.tr('phone'), phone, ltr: true),
            ProfileFact(
              Icons.chat_outlined,
              t.tr('shopWhatsapp'),
              whatsapp,
              ltr: true,
            ),
            ProfileFact(
              Icons.alternate_email,
              t.tr('shopEmailLabel'),
              email,
              ltr: true,
              copy: true,
            ),
            ProfileFact(
              Icons.location_on_outlined,
              t.tr('address'),
              [address, area].whereType<String>().join(', '),
            ),
          ],
        ),
        kSettingsSectionGap,
        ProfileFacts(
          icon: Icons.business_center_outlined,
          title: t.tr('shopBusinessTitle'),
          copiedLabel: t.tr('shopCopied'),
          facts: [
            ProfileFact(Icons.badge_outlined, t.tr('shopName'), nameEn),
            ProfileFact(Icons.translate, t.tr('shopNameAr'), nameAr),
            ProfileFact(Icons.numbers, t.tr('taxId'), taxId, ltr: true),
            ProfileFact(
              Icons.attach_money,
              t.tr('shopBaseCurrency'),
              profile?.baseCurrency,
              ltr: true,
            ),
          ],
        ),
        if (link != null) ...[
          kSettingsSectionGap,
          ProfileFacts(
            icon: Icons.public,
            title: t.tr('shopOnlineTitle'),
            copiedLabel: t.tr('shopCopied'),
            facts: [
              ProfileFact(
                Icons.link,
                t.tr('shopPageLink'),
                link,
                ltr: true,
                copy: true,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _BranchCard extends ConsumerStatefulWidget {
  const _BranchCard();

  @override
  ConsumerState<_BranchCard> createState() => _BranchCardState();
}

class _BranchCardState extends ConsumerState<_BranchCard> {
  ShopBranch? _current;
  List<ShopBranch>? _branches;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final current = await ThisBranch.load();
    List<ShopBranch>? branches;
    var failed = false;
    try {
      final shopId = await ref.read(cloudSyncServiceProvider).getLinkedShopId();
      if (shopId != null) {
        branches = await ref
            .read(cloudSyncServiceProvider)
            .fetchBranches(shopId);
      }
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _current = current;
      _branches = branches;
      _failed = failed;
      _loading = false;
    });
    // Keep the saved copy fresh (renamed branch, new address).
    if (current != null && branches != null) {
      final fresh = branches.where((b) => b.id == current.id).firstOrNull;
      if (fresh != null) await ThisBranch.save(fresh);
      if (mounted && fresh != null) setState(() => _current = fresh);
    }
  }

  Future<void> _choose(String? id) async {
    final branch = _branches?.where((b) => b.id == id).firstOrNull;
    await ThisBranch.save(branch);
    if (mounted) setState(() => _current = branch);
    // Stock per branch: this till now shows its new branch's stock.
    if (await StockPerBranch.enabled()) {
      await ref.read(cloudSyncServiceProvider).syncProductsFromCloud();
      ref.invalidate(productListProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final arabic = t.locale.languageCode == 'ar';
    final branches = _branches ?? const <ShopBranch>[];
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull ?? '';
    // Keep a saved branch selectable even if the list couldn't load.
    final options = [
      ...branches,
      if (_current != null && !branches.any((b) => b.id == _current!.id))
        _current!,
    ];
    return SettingsSectionCard(
      icon: Icons.account_tree_outlined,
      title: t.tr('branchThisComputer'),
      subtitle: t.tr('branchThisComputerBody'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_loading)
            const LinearProgressIndicator()
          else if (options.isEmpty)
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(t.tr(_failed ? 'branchLoadFailed' : 'branchNone')),
                if (_failed)
                  TextButton(onPressed: _load, child: Text(t.tr('retry')))
                else
                  OutlinedButton.icon(
                    onPressed:
                        shopId.isEmpty
                            ? null
                            : () => launchUrl(
                              Uri.https(
                                'disabled.invalid',
                                '/s/$shopId/branches',
                                {'lang': t.locale.languageCode},
                              ),
                              mode: LaunchMode.externalApplication,
                            ),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: Text(t.tr('ownDomainManage')),
                  ),
              ],
            )
          else ...[
            DropdownButtonFormField<String>(
              key: ValueKey(_current?.id),
              initialValue: _current?.id ?? '',
              decoration: InputDecoration(
                labelText: t.tr('branchLabel'),
                border: const OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(value: '', child: Text(t.tr('branchNoneSet'))),
                for (final b in options)
                  DropdownMenuItem(
                    value: b.id,
                    child: Text(b.localizedName(arabic: arabic)),
                  ),
              ],
              onChanged: (v) => _choose(v == null || v.isEmpty ? null : v),
            ),
            if (_failed) ...[
              const SizedBox(height: 8),
              Text(
                t.tr('branchLoadFailed'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ],
      ),
    );
  }
}
