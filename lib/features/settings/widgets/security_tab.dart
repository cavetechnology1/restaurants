import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class SecurityTab extends ConsumerStatefulWidget {
  const SecurityTab({super.key});
  @override
  ConsumerState<SecurityTab> createState() => _SecurityTabState();
}

class _SecurityTabState extends ConsumerState<SecurityTab> {
  final _password = TextEditingController(), _pin = TextEditingController();
  String? _mode;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    ref.read(authServiceProvider).localSignInMode().then((mode) {
      if (mounted) setState(() => _mode = mode);
    });
  }

  @override
  void dispose() {
    _password.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final owner = ref.read(currentUserProvider),
        t = AppLocalizations.of(context);
    if (owner?.role != 'owner' || _mode == null || _saving) return;
    if (_mode == 'open') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.tr('localOpenMode')),
              content: Text(t.tr('localOpenModeBody')),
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
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(authServiceProvider)
          .configureLocalSignIn(
            ownerId: owner!.id,
            mode: _mode!,
            password: _password.text,
            pin: _pin.text,
          );
      ref.invalidate(authBypassEnabledProvider);
      ref.invalidate(localSignInModeProvider);
      _password.clear();
      _pin.clear();
      if (mounted) {
        CaveToast.show(context, t.tr('localSecuritySaved'));
      }
    } catch (_) {
      if (mounted) {
        CaveToast.show(context, t.tr('localSecurityInvalid'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (ref.watch(currentUserProvider)?.role != 'owner') {
      return Center(child: Text(t.tr('accessDenied')));
    }
    final key = ref.watch(ownerRecoveryKeyProvider);
    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionCard(
            icon: Icons.security_outlined,
            title: t.tr('localSecurityTitle'),
            subtitle: t.tr('localSecurityBody'),
            child: Column(
              children: [
                if (_mode == null)
                  const LinearProgressIndicator()
                else ...[
                  RadioGroup<String>(
                    groupValue: _mode,
                    onChanged: (value) {
                      if (!_saving) {
                        setState(() {
                          _mode = value;
                          _password.clear();
                          _pin.clear();
                        });
                      }
                    },
                    child: Column(
                      children: [
                        for (final mode in ['open', 'pin', 'password'])
                          RadioListTile<String>(
                            value: mode,
                            title: Text(
                              t.tr(
                                {
                                  'open': 'localOpenMode',
                                  'pin': 'localPinMode',
                                  'password': 'localPasswordMode',
                                }[mode]!,
                              ),
                            ),
                            subtitle:
                                mode == 'open'
                                    ? Text(t.tr('localOpenModeBody'))
                                    : null,
                          ),
                      ],
                    ),
                  ),
                  if (_mode == 'password')
                    TextField(
                      controller: _password,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: t.tr('localPassword'),
                        helperText: t.tr('localKeepCredential'),
                      ),
                    ),
                  if (_mode == 'pin')
                    TextField(
                      controller: _pin,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: InputDecoration(
                        labelText: t.tr('localPin'),
                        helperText: t.tr('localKeepCredential'),
                      ),
                    ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(t.tr('save')),
                  ),
                ],
              ],
            ),
          ),
          kSettingsSectionGap,
          SettingsSectionCard(
            icon: Icons.key_outlined,
            title: t.tr('ownerRecoveryKey'),
            subtitle: t.tr('ownerRecoveryKeyDesc'),
            child: key.when(
              loading: () => const LinearProgressIndicator(),
              error: (_, _) => Text(t.tr('error')),
              data:
                  (value) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        value,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton.icon(
                            icon: const Icon(Icons.copy),
                            label: Text(t.tr('copy')),
                            onPressed:
                                () => Clipboard.setData(
                                  ClipboardData(text: value),
                                ),
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.refresh),
                            label: Text(t.tr('regenerateRecoveryKey')),
                            onPressed: () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder:
                                    (ctx) => AlertDialog(
                                      title: Text(
                                        t.tr('regenerateRecoveryKey'),
                                      ),
                                      content: Text(
                                        t.tr('localRecoveryRotateBody'),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed:
                                              () => Navigator.pop(ctx, false),
                                          child: Text(t.tr('cancel')),
                                        ),
                                        FilledButton(
                                          onPressed:
                                              () => Navigator.pop(ctx, true),
                                          child: Text(t.tr('confirm')),
                                        ),
                                      ],
                                    ),
                              );
                              if (confirmed != true || !mounted) return;
                              await ref
                                  .read(recoveryKeyServiceProvider)
                                  .regenerateRecoveryKey(
                                    ref.read(preferencesServiceProvider),
                                  );
                              ref.invalidate(ownerRecoveryKeyProvider);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
