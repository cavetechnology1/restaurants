import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/auth/user_management_screen.dart'
    show roleLabel;

/// Pick a person and type their PIN to take over the till, without the
/// full username and password. Signs them in and opens their first screen.
Future<void> showPinSwitch(BuildContext context, WidgetRef ref) async {
  final session = await showDialog<UserSession>(
    context: context,
    builder: (_) => const PinSwitchDialog(),
  );
  if (session == null || !context.mounted) return;
  ref.read(currentUserProvider.notifier).state = session;
  Navigator.of(context).pushReplacementNamed(Routes.landingFor(session.role));
}

class PinSwitchDialog extends ConsumerStatefulWidget {
  const PinSwitchDialog({super.key});

  @override
  ConsumerState<PinSwitchDialog> createState() => _PinSwitchDialogState();
}

/// Wrong PINs in a row on this computer; five lock the switch for 30 s.
int _failures = 0;
DateTime? _lockedUntil;

class _PinSwitchDialogState extends ConsumerState<PinSwitchDialog> {
  List<UserEntity>? _users;
  UserEntity? _selected;
  final _pin = TextEditingController();
  final _focus = FocusNode();
  String? _error;
  bool _checking = false;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    () async {
      final auth = ref.read(authServiceProvider);
      final open = await auth.localSignInMode() == 'open';
      final u =
          open
              ? (await auth.listUsers()).where((user) => user.isActive).toList()
              : await auth.pinUsers();
      if (!mounted) return;
      setState(() {
        _open = open;
        _users = u;
        if (u.length == 1) _selected = u.first;
      });
    }();
  }

  @override
  void dispose() {
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final t = AppLocalizations.of(context);
    final user = _selected;
    if (user == null || _checking || (!_open && _pin.text.length < 4)) return;
    if (_open) {
      setState(() => _checking = true);
      final session = await ref
          .read(authServiceProvider)
          .loginWithoutAuthentication(userId: user.id);
      if (!mounted) return;
      if (session != null) {
        Navigator.pop(context, session);
      } else {
        setState(() => _checking = false);
      }
      return;
    }
    final lock = _lockedUntil;
    if (lock != null && DateTime.now().isBefore(lock)) {
      setState(() => _error = t.tr('pinLocked'));
      return;
    }
    setState(() => _checking = true);
    final session = await ref
        .read(authServiceProvider)
        .loginWithPin(user.id, _pin.text);
    if (!mounted) return;
    if (session != null) {
      _failures = 0;
      Navigator.pop(context, session);
      return;
    }
    _failures++;
    if (_failures >= 5) {
      _failures = 0;
      _lockedUntil = DateTime.now().add(const Duration(seconds: 30));
    }
    setState(() {
      _checking = false;
      _pin.clear();
      _error = t.tr(
        _lockedUntil != null && DateTime.now().isBefore(_lockedUntil!)
            ? 'pinLocked'
            : 'pinWrong',
      );
    });
    _focus.requestFocus();
  }

  void _press(String key) {
    if (key == '⌫') {
      if (_pin.text.isNotEmpty) {
        _pin.text = _pin.text.substring(0, _pin.text.length - 1);
      }
    } else if (_pin.text.length < 6) {
      _pin.text += key;
    }
    setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final users = _users;
    return AlertDialog(
      title: Text(t.tr('switchUser')),
      content: SizedBox(
        width: 380,
        child:
            users == null
                ? const SizedBox(
                  height: 120,
                  child: Center(child: CircularProgressIndicator()),
                )
                : users.isEmpty
                ? Text(t.tr('pinNoneYet'))
                : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (users.length > 1)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final u in users)
                            ChoiceChip(
                              avatar: CircleAvatar(
                                child: Text(
                                  u.displayName.isEmpty
                                      ? '?'
                                      : u.displayName.characters.first
                                          .toUpperCase(),
                                ),
                              ),
                              label: Text(
                                '${u.displayName} · ${roleLabel(t, u.role)}',
                              ),
                              selected: _selected?.id == u.id,
                              onSelected: (_) {
                                setState(() {
                                  _selected = u;
                                  _error = null;
                                  _pin.clear();
                                });
                                _focus.requestFocus();
                              },
                            ),
                        ],
                      ),
                    if (_open) ...[
                      const SizedBox(height: 12),
                      Text(t.tr('localOpenSelectionBody')),
                      FilledButton(
                        onPressed:
                            _selected == null || _checking ? null : _submit,
                        child: Text(t.tr('localSelectUser')),
                      ),
                    ],
                    if (_selected != null && !_open) ...[
                      const SizedBox(height: 16),
                      TextField(
                        controller: _pin,
                        focusNode: _focus,
                        autofocus: true,
                        obscureText: true,
                        textAlign: TextAlign.center,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        style: const TextStyle(fontSize: 24, letterSpacing: 8),
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(
                          labelText: t.tr('pinEnter'),
                          errorText: _error,
                          counterText: '',
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() => _error = null),
                        onSubmitted: (_) => _submit(),
                      ),
                      const SizedBox(height: 12),
                      // A number pad for touch screens.
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: GridView.count(
                          crossAxisCount: 3,
                          shrinkWrap: true,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          childAspectRatio: 2.2,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            for (final k in [
                              '1', '2', '3', '4', '5', '6', '7', '8', '9', //
                              '⌫', '0', '✓',
                            ])
                              k == '✓'
                                  ? FilledButton(
                                    onPressed: _checking ? null : _submit,
                                    child: const Icon(Icons.login),
                                  )
                                  : OutlinedButton(
                                    onPressed: () => _press(k),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: cs.onSurface,
                                      textStyle: const TextStyle(fontSize: 20),
                                    ),
                                    child: Text(k),
                                  ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
      ],
    );
  }
}
