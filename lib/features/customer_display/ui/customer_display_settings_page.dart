import 'dart:async';
import 'dart:io';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_providers.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_service.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/display_sample.dart';
import 'package:cave_restaurants/features/customer_display/lan/lan_display_server.dart';
import 'package:cave_restaurants/features/settings/widgets/settings_shared.dart';

/// Settings > Receipts and devices > Customer display.
class CustomerDisplaySettingsPage extends ConsumerStatefulWidget {
  const CustomerDisplaySettingsPage({super.key});

  @override
  ConsumerState<CustomerDisplaySettingsPage> createState() =>
      _CustomerDisplaySettingsPageState();
}

class _CustomerDisplaySettingsPageState
    extends ConsumerState<CustomerDisplaySettingsPage> {
  final _service = CustomerDisplayService.instance;
  List<MonitorInfo> _monitors = const [];
  final _welcomeEn = TextEditingController();
  final _welcomeAr = TextEditingController();
  bool _fieldsLoaded = false;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMonitors());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _welcomeEn.dispose();
    _welcomeAr.dispose();
    super.dispose();
  }

  Future<void> _loadMonitors() async {
    final list = await _service.monitors();
    if (mounted) setState(() => _monitors = list);
  }

  void _update(CustomerDisplaySettings Function(CustomerDisplaySettings) f) {
    unawaited(ref.read(customerDisplaySettingsProvider.notifier).update(f));
  }

  /// Text fields save a moment after the last key, not on every letter.
  void _updateLater(
    CustomerDisplaySettings Function(CustomerDisplaySettings) f,
  ) {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () => _update(f));
  }

  Future<void> _addPicture(CustomerDisplaySettings settings) async {
    if (settings.promoImages.length >= CustomerDisplaySettings.maxPromoImages) {
      return;
    }
    final result = await FilePicker.platform.pickFiles(type: FileType.image);
    final picked = result?.files.single.path;
    if (!mounted || picked == null) return;
    try {
      final dir = Directory(
        p.join(
          IsolatedBetaRuntime.enabled
              ? IsolatedBetaRuntime.rootPath
              : (await getApplicationSupportDirectory()).path,
          'customer_display',
        ),
      );
      await IsolatedBetaRuntime.guardCustomerDisplayDirectory(dir.path);
      await dir.create(recursive: true);
      final dest = p.join(
        dir.path,
        'promo_${DateTime.now().millisecondsSinceEpoch}${p.extension(picked)}',
      );
      await IsolatedBetaRuntime.guardCustomerDisplayAsset(dest);
      await File(picked).copy(dest);
      _update((s) => s.copyWith(promoImages: [...s.promoImages, dest]));
    } catch (error) {
      if (!IsolatedBetaRuntime.enabled) rethrow;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _removePicture(String path) async {
    if (IsolatedBetaRuntime.enabled) {
      try {
        await IsolatedBetaRuntime.guardCustomerDisplayAsset(path);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$error')));
        }
        return;
      }
    }
    if (!mounted) return;
    _update(
      (s) => s.copyWith(
        promoImages: [
          for (final x in s.promoImages)
            if (x != path) x,
        ],
      ),
    );
    try {
      await File(path).delete();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final settings = ref.watch(customerDisplaySettingsProvider);
    final config = ref.watch(customerDisplayConfigProvider);
    if (!_fieldsLoaded &&
        ref.read(customerDisplaySettingsProvider.notifier).loaded) {
      _fieldsLoaded = true;
      _welcomeEn.text = settings.welcomeEn;
      _welcomeAr.text = settings.welcomeAr;
    }
    final supported = _service.supported;
    return settingsTabBody(
      embedded: false,
      maxWidth: 760,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.tr('cdIntro'), style: Theme.of(context).textTheme.bodyMedium),
          kSettingsSectionGap,
          SettingsSectionCard(
            title: t.tr('cdSecondMonitor'),
            subtitle: t.tr('cdSecondMonitorHint'),
            icon: Icons.desktop_windows_outlined,
            trailing: ValueListenableBuilder<DisplayStatus>(
              valueListenable: _service.status,
              builder: (_, status, __) => _StatusChip(status: status, t: t),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('cdEnable')),
                  value: settings.enabled && supported,
                  onChanged:
                      supported
                          ? (v) => _update((s) => s.copyWith(enabled: v))
                          : null,
                ),
                ValueListenableBuilder<DisplayStatus>(
                  valueListenable: _service.status,
                  builder: (_, status, __) {
                    final text = switch (status) {
                      DisplayStatus.noSecondMonitor => t.tr('cdStatusNoSecond'),
                      DisplayStatus.showing => t
                          .tr('cdStatusShowing')
                          .replaceAll('{monitor}', _service.monitorName ?? ''),
                      DisplayStatus.error => t
                          .tr('cdStatusError')
                          .replaceAll('{error}', _service.lastError ?? ''),
                      _ => '',
                    };
                    return text.isEmpty
                        ? const SizedBox.shrink()
                        : Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            text,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                  },
                ),
                SettingsFieldPair(
                  first: DropdownButtonFormField<String?>(
                    key: ValueKey(
                      'monitor-${settings.monitorId}-${_monitors.length}',
                    ),
                    initialValue:
                        _monitors.any((m) => m.id == settings.monitorId)
                            ? settings.monitorId
                            : null,
                    decoration: InputDecoration(
                      labelText: t.tr('cdMonitor'),
                      suffixIcon: IconButton(
                        tooltip: t.tr('cdRefresh'),
                        icon: const Icon(Icons.refresh),
                        onPressed: _loadMonitors,
                      ),
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(t.tr('cdMonitorAuto')),
                      ),
                      for (final m in _monitors)
                        DropdownMenuItem<String?>(
                          value: m.id,
                          child: Text(
                            '${m.name} (${m.bounds.width.round()}x${m.bounds.height.round()})${m.primary ? ' *' : ''}',
                          ),
                        ),
                    ],
                    onChanged: (v) => _update((s) => s.copyWith(monitorId: v)),
                  ),
                  second: DropdownButtonFormField<String>(
                    initialValue: settings.language,
                    decoration: InputDecoration(labelText: t.tr('cdLanguage')),
                    items: [
                      DropdownMenuItem(
                        value: 'follow',
                        child: Text(t.tr('cdLanguageFollow')),
                      ),
                      const DropdownMenuItem(
                        value: 'en',
                        child: Text('English'),
                      ),
                      const DropdownMenuItem(
                        value: 'ar',
                        child: Text('العربية'),
                      ),
                    ],
                    onChanged:
                        (v) =>
                            _update((s) => s.copyWith(language: v ?? 'follow')),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: settings.theme,
                  decoration: InputDecoration(labelText: t.tr('cdTheme')),
                  items: [
                    DropdownMenuItem(
                      value: 'follow',
                      child: Text(t.tr('cdThemeFollow')),
                    ),
                    DropdownMenuItem(
                      value: 'light',
                      child: Text(t.tr('cdThemeLight')),
                    ),
                    DropdownMenuItem(
                      value: 'dark',
                      child: Text(t.tr('cdThemeDark')),
                    ),
                    DropdownMenuItem(
                      value: 'black',
                      child: Text(t.tr('cdThemeBlack')),
                    ),
                  ],
                  onChanged:
                      (v) => _update((s) => s.copyWith(theme: v ?? 'follow')),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed:
                          supported ? () => _service.openPreview(config) : null,
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: Text(t.tr('cdPreview')),
                    ),
                    OutlinedButton.icon(
                      onPressed: supported ? () => _sample(config) : null,
                      icon: const Icon(Icons.play_arrow_outlined, size: 18),
                      label: Text(t.tr('cdSample')),
                    ),
                  ],
                ),
              ],
            ),
          ),
          kSettingsSectionGap,
          SettingsSectionCard(
            title: t.tr('cdWhatSees'),
            icon: Icons.visibility_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('cdShowPictures')),
                  value: settings.showPictures,
                  onChanged: (v) => _update((s) => s.copyWith(showPictures: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('cdShowName')),
                  value: settings.showCustomerName,
                  onChanged:
                      (v) => _update((s) => s.copyWith(showCustomerName: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('cdShowShopQr')),
                  subtitle: Text(t.tr('cdShowShopQrHint')),
                  value: settings.showShopQr,
                  onChanged: (v) => _update((s) => s.copyWith(showShopQr: v)),
                ),
                const SizedBox(height: 8),
                SettingsFieldPair(
                  first: TextField(
                    controller: _welcomeEn,
                    decoration: InputDecoration(labelText: t.tr('cdWelcomeEn')),
                    onChanged:
                        (v) => _updateLater((s) => s.copyWith(welcomeEn: v)),
                  ),
                  second: TextField(
                    controller: _welcomeAr,
                    textDirection: TextDirection.rtl,
                    decoration: InputDecoration(labelText: t.tr('cdWelcomeAr')),
                    onChanged:
                        (v) => _updateLater((s) => s.copyWith(welcomeAr: v)),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  t.tr('cdPromo'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Text(
                  t
                      .tr('cdPromoHint')
                      .replaceAll(
                        '{max}',
                        '${CustomerDisplaySettings.maxPromoImages}',
                      ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final path in settings.promoImages)
                      _PromoTile(
                        path: path,
                        removeLabel: t.tr('cdRemovePicture'),
                        onRemove: () => _removePicture(path),
                      ),
                    if (settings.promoImages.length <
                        CustomerDisplaySettings.maxPromoImages)
                      OutlinedButton.icon(
                        onPressed: () => _addPicture(settings),
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                        label: Text(t.tr('cdAddPicture')),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                SettingsFieldPair(
                  first: _SecondsField(
                    label: t.tr('cdPromoSeconds'),
                    value: settings.promoSeconds,
                    onChanged:
                        (v) => _update((s) => s.copyWith(promoSeconds: v)),
                  ),
                  second: _SecondsField(
                    label: t.tr('cdThanksSeconds'),
                    value: settings.thanksSeconds,
                    onChanged:
                        (v) => _update((s) => s.copyWith(thanksSeconds: v)),
                  ),
                ),
              ],
            ),
          ),
          kSettingsSectionGap,
          _TabletCard(settings: settings, service: _service, onChange: _update),
        ],
      ),
    );
  }

  /// A made-up sale on the display, then back to the welcome screen.
  Future<void> _sample(DisplayConfig config) async {
    final ar = config.isArabic;
    final service = _service;
    service.publish(DisplaySample.selling(arabic: ar, items: 2));
    await Future<void>.delayed(const Duration(seconds: 2));
    service.publish(DisplaySample.selling(arabic: ar, items: 4));
    await Future<void>.delayed(const Duration(seconds: 3));
    service.publish(DisplaySample.paying(arabic: ar));
    await Future<void>.delayed(const Duration(seconds: 3));
    service.publish(DisplaySample.thanks());
    await Future<void>.delayed(Duration(seconds: config.thanksSeconds));
    service.publish(DisplaySnapshot.idle);
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status, required this.t});
  final DisplayStatus status;
  final AppLocalizations t;

  @override
  Widget build(BuildContext context) {
    final (label, icon, positive) = switch (status) {
      DisplayStatus.off => (
        t.tr('cdStatusOff'),
        Icons.power_settings_new,
        false,
      ),
      DisplayStatus.opening => (
        t.tr('cdStatusOpening'),
        Icons.hourglass_empty,
        false,
      ),
      DisplayStatus.showing => (
        t.tr('cdStatusShowing').replaceAll('{monitor}', '').trim(),
        Icons.check_circle_outline,
        true,
      ),
      DisplayStatus.noSecondMonitor => (
        t.tr('cdStatusOff'),
        Icons.monitor_outlined,
        false,
      ),
      DisplayStatus.error => (t.tr('cdStatusOff'), Icons.error_outline, false),
    };
    return SettingsStatusChip(label: label, icon: icon, positive: positive);
  }
}

class _PromoTile extends StatelessWidget {
  const _PromoTile({
    required this.path,
    required this.removeLabel,
    required this.onRemove,
  });
  final String path;
  final String removeLabel;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child:
            !IsolatedBetaRuntime.customerDisplayAssetReadable(path)
                ? Container(
                  width: 120,
                  height: 72,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    semanticLabel: AppLocalizations.of(
                      context,
                    ).tr('recordedUnavailable'),
                  ),
                )
                : Image.file(
                  File(path),
                  width: 120,
                  height: 72,
                  fit: BoxFit.cover,
                  cacheWidth: 240,
                  errorBuilder:
                      (_, __, ___) => Container(
                        width: 120,
                        height: 72,
                        color:
                            Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                        child: const Icon(Icons.broken_image_outlined),
                      ),
                ),
      ),
      PositionedDirectional(
        top: 2,
        end: 2,
        child: Tooltip(
          message: removeLabel,
          child: InkWell(
            onTap: onRemove,
            customBorder: const CircleBorder(),
            child: const CircleAvatar(
              radius: 11,
              backgroundColor: Colors.black54,
              child: Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
        ),
      ),
    ],
  );
}

class _SecondsField extends StatelessWidget {
  const _SecondsField({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<int>(
    initialValue: value,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final s in const [3, 5, 8, 10, 15, 20, 30])
        DropdownMenuItem(value: s, child: Text('$s')),
    ],
    onChanged: (v) => onChanged(v ?? value),
  );
}

class _TabletCard extends StatelessWidget {
  const _TabletCard({
    required this.settings,
    required this.service,
    required this.onChange,
  });
  final CustomerDisplaySettings settings;
  final CustomerDisplayService service;
  final void Function(CustomerDisplaySettings Function(CustomerDisplaySettings))
  onChange;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SettingsSectionCard(
      title: t.tr('cdTablet'),
      subtitle: t.tr('cdTabletHint'),
      icon: Icons.tablet_mac_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t.tr('cdTabletEnable')),
            value: settings.tabletEnabled,
            onChanged:
                (v) => onChange(
                  (s) => s.copyWith(
                    tabletEnabled: v,
                    tabletCode:
                        v && s.tabletCode.isEmpty
                            ? CustomerDisplaySettings.newCode()
                            : s.tabletCode,
                  ),
                ),
          ),
          if (settings.tabletEnabled)
            ValueListenableBuilder<LanDisplayStatus>(
              valueListenable: service.lanStatus,
              builder: (context, status, _) {
                if (status == LanDisplayStatus.error) {
                  return Text(
                    t
                        .tr('cdTabletStatusError')
                        .replaceAll('{error}', service.lanError ?? ''),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  );
                }
                final address = service.tabletAddress;
                if (address == null) return const SizedBox.shrink();
                final pair = '$address?code=${settings.tabletCode}';
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: QrImageView(
                        data: pair,
                        size: 132,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.tr('cdTabletAddress'),
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          SelectableText(
                            address,
                            textDirection: TextDirection.ltr,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            t.tr('cdTabletCode'),
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          Row(
                            children: [
                              SelectableText(
                                settings.tabletCode,
                                textDirection: TextDirection.ltr,
                                style: Theme.of(
                                  context,
                                ).textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 4,
                                ),
                              ),
                              const SizedBox(width: 12),
                              TextButton(
                                onPressed:
                                    () => onChange(
                                      (s) => s.copyWith(
                                        tabletCode:
                                            CustomerDisplaySettings.newCode(),
                                      ),
                                    ),
                                child: Text(t.tr('cdTabletNewCode')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ValueListenableBuilder<int>(
                            valueListenable: service.tabletClients,
                            builder:
                                (_, n, __) => Text(
                                  n == 0
                                      ? t.tr('cdTabletWaiting')
                                      : t
                                          .tr('cdTabletConnected')
                                          .replaceAll('{n}', '$n'),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          if (settings.tabletEnabled) ...[
            const SizedBox(height: 12),
            Text(
              t.tr('cdTabletFirewall'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              t.tr('cdTabletPrivacy'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}
