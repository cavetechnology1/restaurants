import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'settings_shared.dart';
import 'shop_page.dart' show pickImageFile;
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

InputDecoration _deco(
  String label, {
  IconData? icon,
  String? helper,
  String? error,
}) => InputDecoration(
  labelText: label,
  helperText: helper,
  errorText: error,
  prefixIcon: icon == null ? null : Icon(icon, size: 20),
  border: const OutlineInputBorder(),
  isDense: true,
);

/// The Whish transfer fields shared by both editors: number, payment link
/// and the Scan-to-Pay QR (with an Upload/Remove pair).
class _WhishTransferFields extends StatelessWidget {
  const _WhishTransferFields({
    required this.enabled,
    required this.phone,
    required this.link,
    required this.qr,
    required this.onEnabled,
    required this.onPickQr,
    required this.onRemoveQr,
    required this.pickingQr,
    this.showLink = true,
  });

  final bool enabled;
  final TextEditingController phone;
  final TextEditingController? link;
  final ImageProvider? qr;
  final ValueChanged<bool> onEnabled;
  final VoidCallback onPickQr;
  final VoidCallback onRemoveQr;
  final bool pickingQr;
  final bool showLink;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final linkText = link?.text.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Image.asset('assets/images/whishpay.png', height: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                t.tr('whishTransferTitle'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            Switch(value: enabled, onChanged: onEnabled),
          ],
        ),
        Text(
          t.tr('whishTransferBody'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        SettingsFieldPair(
          first: TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            textAlign: ltrValueAlign(context),
            decoration: _deco(t.tr('whishNumber'), icon: Icons.phone_outlined),
          ),
          second:
              showLink && link != null
                  ? TextField(
                    controller: link,
                    textDirection: TextDirection.ltr,
                    textAlign: ltrValueAlign(context),
                    decoration: _deco(
                      t.tr('whishLink'),
                      icon: Icons.link,
                      error:
                          linkText.isEmpty || linkText.startsWith('https://')
                              ? null
                              : t.tr('whishLinkInvalid'),
                    ),
                  )
                  : const SizedBox.shrink(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cs.outlineVariant),
                image:
                    qr == null
                        ? null
                        : DecorationImage(
                          image: qr!,
                          fit: BoxFit.contain,
                          onError: (_, _) {},
                        ),
              ),
              child:
                  qr == null
                      ? Icon(Icons.qr_code_2, size: 44, color: cs.outline)
                      : null,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.tr('whishQr'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    t.tr('whishQrHint'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: pickingQr ? null : onPickQr,
                        icon:
                            pickingQr
                                ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                                : const Icon(Icons.upload_outlined, size: 18),
                        label: Text(t.tr('whishUploadQr')),
                      ),
                      if (qr != null)
                        TextButton(
                          onPressed: onRemoveQr,
                          child: Text(t.tr('remove')),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ── Connected shop: the Cave shop's payment settings (online editor) ────────

/// Payments on the Cave shop: Whish transfer settings (saved with the shop)
/// and Whish Pay (connected through the server, which checks the keys).
class CloudWhishPaymentSection extends ConsumerStatefulWidget {
  const CloudWhishPaymentSection({
    super.key,
    required this.value,
    required this.onChanged,
    required this.whishPay,
    required this.currency,
  });

  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final Map<String, dynamic> whishPay;
  final String currency;

  @override
  ConsumerState<CloudWhishPaymentSection> createState() =>
      _CloudWhishPaymentSectionState();
}

class _CloudWhishPaymentSectionState
    extends ConsumerState<CloudWhishPaymentSection> {
  Map<String, dynamic> get _whish => {
    'enabled': false,
    'phone': '',
    'qrImageUrl': '',
    'paymentLink': '',
    ...?(widget.value['whish'] as Map?)?.cast<String, dynamic>(),
  };
  late final _phone = TextEditingController(text: '${_whish['phone']}')
    ..addListener(_push);
  late final _link = TextEditingController(text: '${_whish['paymentLink']}')
    ..addListener(_push);
  late Map<String, dynamic> _whishPay = Map.of(widget.whishPay);
  bool _uploading = false;
  bool _busy = false;

  void _set(Map<String, dynamic> patch) => widget.onChanged({
    ...widget.value,
    'whish': {..._whish, ...patch},
  });

  void _push() =>
      _set({'phone': _phone.text.trim(), 'paymentLink': _link.text.trim()});

  @override
  void dispose() {
    _phone.dispose();
    _link.dispose();
    super.dispose();
  }

  Future<void> _pickQr() async {
    final t = AppLocalizations.of(context);
    final path = await pickImageFile(keepOriginal: true);
    if (path == null) return;
    setState(() => _uploading = true);
    final url = await ref
        .read(cloudSyncServiceProvider)
        .uploadShopImage(path, 'whish_qr');
    if (!mounted) return;
    setState(() => _uploading = false);
    if (url == null) {
      _snack(t.tr('errUpload'), error: true);
      return;
    }
    _set({'qrImageUrl': url, 'enabled': true});
  }

  void _snack(String text, {bool error = false}) =>
      CaveToast.show(context, text, success: !(error));

  Future<void> _connect() async {
    final summary = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const _ConnectWhishPayDialog(),
    );
    if (summary != null && mounted) {
      setState(() => _whishPay = {'enabled': true, ...summary});
    }
  }

  Future<void> _disconnect() async {
    final t = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('whishPayDisconnectTitle')),
            content: Text(t.tr('whishPayDisconnectBody')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('whishPayDisconnect')),
              ),
            ],
          ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await ref.read(cloudSyncServiceProvider).disconnectWhishPay();
      if (mounted) setState(() => _whishPay = {'enabled': false});
    } catch (e) {
      if (mounted) _snack(cloudErrorText(t, e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final whish = _whish;
    final qrUrl = '${whish['qrImageUrl']}';
    final connected = _whishPay['enabled'] == true;
    return SettingsSectionCard(
      icon: Icons.payments_outlined,
      title: t.tr('paymentsTitle'),
      subtitle: t.tr('paymentsBody'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WhishTransferFields(
            enabled: whish['enabled'] == true,
            phone: _phone,
            link: _link,
            qr: qrUrl.isEmpty ? null : NetworkImage(ApiRoute.image(qrUrl)),
            onEnabled: (v) => _set({'enabled': v}),
            onPickQr: _pickQr,
            onRemoveQr: () => _set({'qrImageUrl': ''}),
            pickingQr: _uploading,
          ),
          const Divider(height: 32),
          Row(
            children: [
              Image.asset('assets/images/whishpay.png', height: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  t.tr('whishPayTitle'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              connected
                  ? SettingsStatusChip(
                    label: t.tr('shopConnected'),
                    icon: Icons.check_circle_outline,
                  )
                  : SettingsStatusChip(
                    label: t.tr('whishPayNotConnected'),
                    icon: Icons.link_off,
                    positive: false,
                  ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            t.tr('whishPayBody'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (!['USD', 'LBP'].contains(widget.currency)) ...[
            const SizedBox(height: 6),
            Text(
              t.tr('whishPayCurrency'),
              style: TextStyle(color: CaveStatus.warning),
            ),
          ],
          const SizedBox(height: 12),
          if (connected) ...[
            Text(
              '${t.tr('whishPayMode')}: ${t.tr(_whishPay['env'] == 'production' ? 'whishPayLive' : 'whishPayTest')}'
              '${_whishPay['channelLast4'] == null ? '' : '   ·   Channel •••• ${_whishPay['channelLast4']}'}',
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy ? null : _connect,
                  child: Text(t.tr('whishPayUpdate')),
                ),
                TextButton(
                  onPressed: _busy ? null : _disconnect,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  child: Text(t.tr('whishPayDisconnect')),
                ),
              ],
            ),
          ] else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.icon(
                onPressed: _connect,
                icon: const Icon(Icons.link, size: 18),
                label: Text(t.tr('whishPayConnect')),
              ),
            ),
        ],
      ),
    );
  }
}

class _ConnectWhishPayDialog extends ConsumerStatefulWidget {
  const _ConnectWhishPayDialog();

  @override
  ConsumerState<_ConnectWhishPayDialog> createState() =>
      _ConnectWhishPayDialogState();
}

class _ConnectWhishPayDialogState
    extends ConsumerState<_ConnectWhishPayDialog> {
  final _channel = TextEditingController();
  final _secret = TextEditingController();
  final _website = TextEditingController(text: 'disabled.invalid');
  String _env = 'production';
  bool _obscure = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _channel.dispose();
    _secret.dispose();
    _website.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(cloudSyncServiceProvider)
          .connectWhishPay(
            channel: _channel.text.trim(),
            secret: _secret.text.trim(),
            websiteUrl: _website.text.trim(),
            env: _env,
          );
      if (mounted) {
        Navigator.pop(context, {
          'env': result['env'],
          'channelLast4': result['channelLast4'],
        });
      }
    } catch (e) {
      final raw = '$e';
      setState(
        () =>
            _error =
                raw.contains('WHISH_CREDENTIALS_INVALID')
                    ? t.tr('whishPayInvalid')
                    : cloudErrorText(t, e),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final steps = ['whishGuide1', 'whishGuide2', 'whishGuide3', 'whishGuide4'];
    return AlertDialog(
      title: Row(
        children: [
          Image.asset('assets/images/whishpay.png', height: 22),
          const SizedBox(width: 10),
          Text(t.tr('whishPayConnect')),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t.tr('whishGuideTitle'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 11,
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(child: Text(t.tr(steps[i]))),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _channel,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                decoration: _deco('Channel'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _secret,
                obscureText: _obscure,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                decoration: _deco('Secret').copyWith(
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _website,
                textDirection: TextDirection.ltr,
                decoration: _deco(t.tr('whishPayWebsite')),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'production',
                    label: Text(t.tr('whishPayLive')),
                  ),
                  ButtonSegment(
                    value: 'sandbox',
                    label: Text(t.tr('whishPayTest')),
                  ),
                ],
                selected: {_env},
                onSelectionChanged: (v) => setState(() => _env = v.first),
              ),
              const SizedBox(height: 12),
              Text(
                t.tr('whishPayPrivacy'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
        FilledButton(
          onPressed:
              _saving ||
                      _channel.text.trim().isEmpty ||
                      _secret.text.trim().isEmpty
                  ? null
                  : _save,
          child:
              _saving
                  ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                  : Text(t.tr('whishPayCheckConnect')),
        ),
      ],
    );
  }
}

// ── Local-only shop: Whish at the till ──────────────────────────────────────

/// A shop that isn't connected to Cave can still take Whish at the till:
/// the number and QR shown to the customer, kept on this computer.
class LocalWhishPaymentSection extends ConsumerStatefulWidget {
  const LocalWhishPaymentSection({super.key});

  @override
  ConsumerState<LocalWhishPaymentSection> createState() =>
      _LocalWhishPaymentSectionState();
}

class _LocalWhishPaymentSectionState
    extends ConsumerState<LocalWhishPaymentSection> {
  final _phone = TextEditingController();
  WhishSettings? _settings;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    ref.read(whishSettingsProvider.future).then((s) {
      if (!mounted) return;
      _phone.text = s.phone;
      setState(() => _settings = s);
    });
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    setState(() => _saving = true);
    final next = _settings!.copyWith(phone: _phone.text.trim());
    await next.save(ref.read(preferencesServiceProvider));
    ref.invalidate(whishSettingsProvider);
    if (!mounted) return;
    setState(() {
      _settings = next;
      _saving = false;
    });
    CaveToast.show(context, t.tr('shopProfileSaved'), success: true);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final s = _settings;
    if (s == null) return const SizedBox.shrink();
    return SettingsSectionCard(
      icon: Icons.payments_outlined,
      title: t.tr('paymentsTitle'),
      subtitle: t.tr('paymentsLocalBody'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WhishTransferFields(
            enabled: s.enabled,
            phone: _phone,
            link: null,
            showLink: false,
            qr: s.hasQrFile ? FileImage(File(s.qrLocalPath!)) : null,
            onEnabled:
                (v) => setState(() => _settings = s.copyWith(enabled: v)),
            onPickQr: () async {
              final path = await pickImageFile(keepOriginal: true);
              if (path != null) {
                setState(
                  () =>
                      _settings = s.copyWith(qrLocalPath: path, enabled: true),
                );
              }
            },
            onRemoveQr:
                () => setState(
                  () =>
                      _settings = WhishSettings(
                        enabled: s.enabled,
                        phone: s.phone,
                      ),
                ),
            pickingQr: false,
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: Text(t.tr('save')),
            ),
          ),
        ],
      ),
    );
  }
}
