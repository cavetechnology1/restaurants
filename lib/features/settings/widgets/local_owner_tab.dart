import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class LocalOwnerTab extends StatelessWidget {
  const LocalOwnerTab({super.key});
  @override
  Widget build(BuildContext context) => const SingleChildScrollView(
    padding: kSettingsPagePadding,
    child: LocalSignInCard(),
  );
}

class LocalSignInCard extends ConsumerStatefulWidget {
  const LocalSignInCard({super.key});

  @override
  ConsumerState<LocalSignInCard> createState() => _LocalSignInCardState();
}

class _LocalSignInCardState extends ConsumerState<LocalSignInCard> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();

  final _password = TextEditingController();
  final _confirm = TextEditingController();
  UserEntity? _owner;
  bool _saving = false;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final owner = await ref.read(authServiceProvider).mainOwner();
    if (!mounted || owner == null) return;
    _name.text = owner.displayName;

    setState(() => _owner = owner);
  }

  @override
  void dispose() {
    _name.dispose();

    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);

    if (!_formKey.currentState!.validate()) return;
    final auth = ref.read(authServiceProvider);
    final owner = _owner!;
    final username = owner.username;
    setState(() => _saving = true);
    final name = _name.text.trim();
    await auth.updateUser(owner.id, username: username, displayName: name);
    if (_password.text.isNotEmpty) {
      await auth.changePassword(owner.id, _password.text);
    }
    final current = ref.read(currentUserProvider);
    if (current != null && current.id == owner.id) {
      ref.read(currentUserProvider.notifier).state = UserSession(
        id: current.id,
        username: username,
        displayName: name,
        role: current.role,
      );
    }
    _password.clear();
    _confirm.clear();
    if (!mounted) return;
    setState(() => _saving = false);
    CaveToast.show(context, t.tr('localSignInSaved'), success: true);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (_owner == null) return const SizedBox.shrink();
    final minLength = AuthService.minPasswordLength('owner');
    InputDecoration deco(
      String label,
      IconData icon, {
      String? error,
      String? helper,
    }) => InputDecoration(
      labelText: label,
      errorText: error,
      helperText: helper,
      prefixIcon: Icon(icon, size: 20),
      border: const OutlineInputBorder(),
      isDense: true,
    );
    return SettingsSectionCard(
      icon: Icons.computer_outlined,
      title: t.tr('localOwner'),
      subtitle: t.tr('localOwnerBody'),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              controller: _name,
              decoration: deco(t.tr('fullName'), Icons.badge_outlined),
              validator:
                  (value) =>
                      (value ?? '').trim().isEmpty
                          ? t.tr('fieldRequired')
                          : null,
            ),
            const SizedBox(height: 12),
            SettingsFieldPair(
              first: TextFormField(
                controller: _password,
                obscureText: _obscure,
                decoration: deco(
                  t.tr('newPasswordOptional'),
                  Icons.lock_outline,
                  helper: t
                      .tr('passwordMinChars')
                      .replaceAll('{n}', '$minLength'),
                ).copyWith(
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                validator: (v) {
                  final value = v ?? '';
                  if (value.isEmpty) return null;
                  return value.length < minLength
                      ? t.tr('passwordMinChars').replaceAll('{n}', '$minLength')
                      : null;
                },
              ),
              second: TextFormField(
                controller: _confirm,
                obscureText: _obscure,
                decoration: deco(
                  t.tr('confirmPassword'),
                  Icons.lock_reset_outlined,
                ),
                validator:
                    (v) =>
                        (v ?? '') != _password.text
                            ? t.tr('accountPasswordsMismatch')
                            : null,
              ),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon:
                    _saving
                        ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : const Icon(Icons.save_outlined, size: 18),
                label: Text(t.tr('save')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
