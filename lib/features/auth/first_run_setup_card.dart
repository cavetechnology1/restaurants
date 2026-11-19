import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/powered_by_cave.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';

/// Shown instead of the login form on a fresh install: the owner creates
/// their own credentials rather than signing in with a factory password.
class FirstRunSetupCard extends ConsumerStatefulWidget {
  const FirstRunSetupCard({super.key, required this.onDone});

  final void Function(UserSession session) onDone;

  @override
  ConsumerState<FirstRunSetupCard> createState() => _FirstRunSetupCardState();
}

class _FirstRunSetupCardState extends ConsumerState<FirstRunSetupCard> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _shopCtrl = TextEditingController();

  final _passwordCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String _signInMode = 'password';
  final _pinCtrl = TextEditingController();
  bool _saving = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _nameCtrl.dispose();
    _shopCtrl.dispose();

    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit(AppLocalizations t) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final session = await ref
          .read(authServiceProvider)
          .completeFirstRunSetup(
            displayName: _nameCtrl.text,
            username: 'local-owner',
            password: _passwordCtrl.text,
            shopName: _shopCtrl.text,
            signInMode: _signInMode,
            pin: _signInMode == 'pin' ? _pinCtrl.text : null,
          );
      if (!mounted) return;
      await _showRecoveryKey(t);
      if (!mounted) return;
      widget.onDone(session);
    } on ArgumentError catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '${e.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '$e';
      });
    }
  }

  Future<void> _showRecoveryKey(AppLocalizations t) async {
    final key = await ref.read(ownerRecoveryKeyProvider.future);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('setupRecoveryKeyTitle')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('setupRecoveryKeyBody')),
                const SizedBox(height: 12),
                SelectableText(
                  key,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton.icon(
                onPressed: () => Clipboard.setData(ClipboardData(text: key)),
                icon: const Icon(Icons.copy, size: 16),
                label: Text(t.tr('copy')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('setupRecoveryKeySaved')),
              ),
            ],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return Card(
      elevation: 4,
      child: Container(
        width: 420,
        padding: const EdgeInsets.all(32),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Image.asset(
                    'assets/images/cave_restaurants_logo.png',
                    width: 80,
                    height: 80,
fit: BoxFit.contain,
                    errorBuilder:
                        (_, __, ___) =>
                            Icon(Icons.storefront, size: 64, color: cs.primary),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const PoweredByCave(),
              const SizedBox(height: 12),
              Text(
                t.tr('setupWelcomeTitle'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                t.tr('setupWelcomeSubtitle'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 24),
              RadioGroup<String>(
                groupValue: _signInMode,
                onChanged: (mode) {
                  if (!_saving) {
                    setState(() {
                      _signInMode = mode!;
                      _passwordCtrl.clear();
                      _confirmCtrl.clear();
                      _pinCtrl.clear();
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
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              if (_signInMode == 'open')
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(t.tr('localOpenModeBody')),
                ),
              TextFormField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: t.tr('setupYourName'),
                  prefixIcon: const Icon(Icons.badge_outlined),
                ),
                textInputAction: TextInputAction.next,
                validator:
                    (v) =>
                        v == null || v.trim().isEmpty
                            ? t.tr('requiredField')
                            : null,
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _shopCtrl,
                decoration: InputDecoration(
                  labelText: t.tr('setupShopName'),
                  prefixIcon: const Icon(Icons.storefront_outlined),
                ),
                textInputAction: TextInputAction.next,
                validator:
                    (v) =>
                        v == null || v.trim().isEmpty
                            ? t.tr('requiredField')
                            : null,
              ),
              const SizedBox(height: 14),
              if (_signInMode == 'password') ...[
                TextFormField(
                  controller: _passwordCtrl,
                  obscureText: _obscure,
                  decoration: InputDecoration(
                    labelText: t.tr('password'),
                    prefixIcon: const Icon(Icons.lock),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscure ? Icons.visibility_off : Icons.visibility,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                  textInputAction: TextInputAction.next,
                  validator:
                      (v) =>
                          v == null || v.length < 8
                              ? t.tr('passwordMinLength')
                              : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _confirmCtrl,
                  obscureText: _obscure,
                  decoration: InputDecoration(
                    labelText: t.tr('confirmPassword'),
                    prefixIcon: const Icon(Icons.lock_outline),
                  ),
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(t),
                  validator:
                      (v) =>
                          v != _passwordCtrl.text
                              ? t.tr('passwordsDoNotMatch')
                              : null,
                ),
              ],
              if (_signInMode == 'pin') ...[
                TextFormField(
                  controller: _pinCtrl,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  decoration: InputDecoration(labelText: t.tr('localPin')),
                  validator:
                      (value) =>
                          AuthService.isValidPin(value ?? '')
                              ? null
                              : t.tr('localPinRequired'),
                ),
                const SizedBox(height: 14),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: TextStyle(color: cs.error)),
              ],
              const SizedBox(height: 22),
              SizedBox(
                height: 48,
                child: FilledButton(
                  onPressed: _saving ? null : () => _submit(t),
                  child:
                      _saving
                          ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                          : Text(t.tr('setupCreateAccount')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
