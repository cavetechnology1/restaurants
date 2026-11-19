import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/powered_by_cave.dart';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/recovery_key_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/auth/first_run_setup_card.dart';
import 'package:cave_restaurants/features/auth/pin_switch_dialog.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';
import 'package:cave_restaurants/app/theme.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  List<UserEntity> _employees = [];
  UserEntity? _selectedEmployee;
  final _passwordCtrl = TextEditingController();
  bool _loading = false;
  bool _checkingBypass = true;
  bool _setupRequired = false;
  String? _error;
  String _appVersion = 'v-';
  String _signInMode = 'password';
  static int _failures = 0;
  static DateTime? _lockedUntil;

  @override
  void initState() {
    super.initState();
    _loadVersion();
    _checkAuthBypass();
  }

  Future<void> _loadVersion() async {
    final value = await AppInfoService.versionLabel();
    if (!mounted) return;
    setState(() => _appVersion = value);
  }

  Future<void> _onSetupDone(UserSession session) async {
    ref.read(currentUserProvider.notifier).state = session;
    final t = AppLocalizations.of(context);

    // Local setup is already complete. Offer online setup only when that
    // product capability is actually composed; free use needs no extra choice.
    final nativeServices = CloudNativeSetupPolicy.enabled;
    if (!nativeServices && !PosProductBoundary.legacyShopsEnabled) {
      Navigator.of(context).pushReplacementNamed(Routes.dashboard);
      return;
    }
    final connectCloud = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (ctx) => SimpleDialog(
            title: Text(t.tr('firstRunChoiceTitle')),
            contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 16),
            children: [
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, false),
                child: ListTile(
                  leading: const Icon(Icons.cloud_off_outlined),
                  title: Text(t.tr('firstRunOffline')),
                  subtitle: Text(t.tr('firstRunOfflineDesc')),
                ),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, true),
                child: ListTile(
                  leading: const Icon(Icons.cloud_outlined),
                  title: Text(
                    t.tr(nativeServices ? 'firstRunServices' : 'firstRunCloud'),
                  ),
                  subtitle: Text(
                    t.tr(
                      nativeServices
                          ? 'firstRunServicesDesc'
                          : 'firstRunCloudDesc',
                    ),
                  ),
                ),
              ),
            ],
          ),
    );
    if (!mounted) return;

    if (connectCloud == true) {
      Navigator.of(context).pushReplacementNamed(
        Routes.settings,
        arguments: nativeServices ? 'posServices' : 'account',
      );
    } else {
      Navigator.of(context).pushReplacementNamed(Routes.dashboard);
    }
  }

  Future<void> _checkAuthBypass() async {
    // A fresh install must create its own owner account before anything
    // else - even ahead of the auth-bypass shortcut, which would otherwise
    // drop straight into the factory account.
    if (await ref.read(authServiceProvider).isFirstRunSetupRequired()) {
      if (!mounted) return;
      setState(() {
        _setupRequired = true;
        _checkingBypass = false;
      });
      return;
    }

    final mode = await ref.read(authServiceProvider).localSignInMode();
    final bypass = mode == 'open';
    if (!mounted) return;

    if (!bypass) {
      final employees =
          (await ref.read(authServiceProvider).listUsers())
              .where((user) => user.isActive && (mode != 'pin' || user.hasPin))
              .toList();
      if (!mounted) return;
      setState(() {
        _signInMode = mode;
        _employees = employees;
        if (employees.length == 1) _selectedEmployee = employees.single;
        _checkingBypass = false;
      });
      return;
    }

    final session =
        await ref.read(authServiceProvider).loginWithoutAuthentication();
    if (!mounted) return;

    if (session != null) {
      ref.read(currentUserProvider.notifier).state = session;
      Navigator.of(
        context,
      ).pushReplacementNamed(Routes.landingFor(session.role));
      return;
    }

    setState(() => _checkingBypass = false);
  }

  /// Shown from inside the recovery dialog for the case the recovery key
  /// is *also* gone: the owner reads this Install ID off to Cave support
  /// (phone/email/WhatsApp - it's not sensitive, just a random per-install
  /// id), support issues a short-lived unlock token via
  /// generateSupportUnlockToken, and the owner pastes it into the same
  /// field the recovery key goes in - see RecoveryKeyService.
  /// resetOwnerPasswordWithSupportToken's doc comment for the full flow.
  Future<void> _showInstallId(
    BuildContext dialogContext,
    AppLocalizations t,
  ) async {
    final id = await TrustedClock.instance.installId();
    if (!dialogContext.mounted) return;
    await showDialog<void>(
      context: dialogContext,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('installIdTitle')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.tr('installIdBody')),
                const SizedBox(height: 12),
                SelectableText(
                  id,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: id));
                  if (ctx.mounted) {
                    CaveToast.show(ctx, t.tr('copied'));
                  }
                },
                icon: const Icon(Icons.copy, size: 16),
                label: Text(t.tr('copy')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('close')),
              ),
            ],
          ),
    );
  }

  Future<void> _recoverWithKey() async {
    final t = AppLocalizations.of(context);
    final keyCtrl = TextEditingController();
    final newPasswordCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? inlineError;

    await showDialog<void>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder: (ctx, setDialogState) {
              return AlertDialog(
                title: Text(t.tr('recoverOwnerAccess')),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: keyCtrl,
                        decoration: InputDecoration(
                          labelText: t.tr('recoveryKeyOrSupportCode'),
                          hintText: 'CAVE-XXXX-XXXX-XXXX',
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => _showInstallId(ctx, t),
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(
                            t.tr('lostRecoveryKeyContactSupport'),
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: newPasswordCtrl,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: t.tr('newPassword'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: confirmCtrl,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: t.tr('confirmPassword'),
                        ),
                      ),
                      if (inlineError != null) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            inlineError!,
                            style: TextStyle(
                              color: Theme.of(ctx).colorScheme.error,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(t.tr('cancel')),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final providedKey = keyCtrl.text.trim();
                      final newPassword = newPasswordCtrl.text;
                      final confirm = confirmCtrl.text;

                      if (providedKey.isEmpty ||
                          newPassword.isEmpty ||
                          confirm.isEmpty) {
                        setDialogState(() {
                          inlineError = t.tr('requiredField');
                        });
                        return;
                      }
                      if (newPassword.length < 8) {
                        setDialogState(() {
                          inlineError = t.tr('passwordMinLength');
                        });
                        return;
                      }
                      if (newPassword != confirm) {
                        setDialogState(() {
                          inlineError = t.tr('passwordsDoNotMatch');
                        });
                        return;
                      }

                      final recoveryService = ref.read(
                        recoveryKeyServiceProvider,
                      );
                      var newKey = await recoveryService
                          .resetOwnerPasswordWithRecoveryKey(
                            prefs: ref.read(preferencesServiceProvider),
                            auth: ref.read(authServiceProvider),
                            providedKey: providedKey,
                            newPassword: newPassword,
                          );

                      // Not a matching recovery key - a support-issued
                      // unlock token looks structurally different (it
                      // contains a '.'), so try that path next rather than
                      // immediately failing. See RecoveryKeyService.
                      // resetOwnerPasswordWithSupportToken's doc comment.
                      if (newKey == null && providedKey.contains('.')) {
                        final outcome = await recoveryService
                            .resetOwnerPasswordWithSupportToken(
                              prefs: ref.read(preferencesServiceProvider),
                              auth: ref.read(authServiceProvider),
                              clock: TrustedClock.instance,
                              token: providedKey,
                              newPassword: newPassword,
                            );
                        if (outcome == SupportUnlockOutcome.success) {
                          newKey = await recoveryService.ensureRecoveryKey(
                            ref.read(preferencesServiceProvider),
                          );
                        } else {
                          setDialogState(() {
                            inlineError = switch (outcome) {
                              SupportUnlockOutcome.wrongDevice => t.tr(
                                'supportUnlockWrongDevice',
                              ),
                              SupportUnlockOutcome.expired => t.tr(
                                'supportUnlockExpired',
                              ),
                              SupportUnlockOutcome.alreadyUsed => t.tr(
                                'supportUnlockAlreadyUsed',
                              ),
                              SupportUnlockOutcome.noOwnerAccount => t.tr(
                                'recoveryKeyInvalid',
                              ),
                              _ => t.tr('recoveryKeyInvalid'),
                            };
                          });
                          return;
                        }
                      }

                      if (newKey == null) {
                        setDialogState(() {
                          inlineError = t.tr('recoveryKeyInvalid');
                        });
                        return;
                      }

                      final auth = ref.read(authServiceProvider);
                      final ownerId = await auth.firstActiveOwnerId();
                      final employees =
                          (await auth.listUsers())
                              .where((user) => user.isActive)
                              .toList();
                      if (!mounted) return;
                      setState(() {
                        _signInMode = 'password';
                        _employees = employees;
                        _selectedEmployee =
                            employees
                                .where((user) => user.id == ownerId)
                                .firstOrNull;
                        _passwordCtrl.clear();
                        _error = null;
                      });
                      _failures = 0;
                      _lockedUntil = null;
                      ref.invalidate(localSignInModeProvider);
                      ref.invalidate(authBypassEnabledProvider);
                      final confirmedKey = newKey;
                      ref.invalidate(ownerRecoveryKeyProvider);
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);

                      if (!mounted) return;
                      await showDialog<void>(
                        context: context,
                        builder:
                            (resultCtx) => AlertDialog(
                              title: Text(t.tr('accessRecovered')),
                              content: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(t.tr('recoveryNewKeyGenerated')),
                                  const SizedBox(height: 8),
                                  SelectableText(
                                    confirmedKey,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ],
                              ),
                              actions: [
                                TextButton.icon(
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: confirmedKey),
                                    );
                                    if (resultCtx.mounted) {
                                      CaveToast.show(resultCtx, t.tr('copied'));
                                    }
                                  },
                                  icon: const Icon(Icons.copy),
                                  label: Text(t.tr('copy')),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(resultCtx),
                                  child: Text(t.tr('close')),
                                ),
                              ],
                            ),
                      );
                    },
                    child: Text(t.tr('resetPassword')),
                  ),
                ],
              );
            },
          ),
    );
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;
    if (_lockedUntil != null && DateTime.now().isBefore(_lockedUntil!)) {
      setState(() => _error = AppLocalizations.of(context).tr('pinLocked'));
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });

    final authService = ref.read(authServiceProvider);
    final employee = _selectedEmployee;
    if (employee == null) {
      setState(() => _loading = false);
      return;
    }
    final session =
        _signInMode == 'pin'
            ? await authService.loginWithPin(employee.id, _passwordCtrl.text)
            : await authService.loginById(employee.id, _passwordCtrl.text);

    if (!mounted) return;

    if (session == null) {
      if (++_failures >= 5) {
        _failures = 0;
        _lockedUntil = DateTime.now().add(const Duration(seconds: 30));
      }
      setState(() {
        _loading = false;
        _error = AppLocalizations.of(context).tr('loginError');
      });
    } else {
      _failures = 0;
      _lockedUntil = null;
      ref.read(currentUserProvider.notifier).state = session;
      Navigator.of(
        context,
      ).pushReplacementNamed(Routes.landingFor(session.role));
    }
  }

  Future<void> _toggleLanguage() async {
    final current = ref.read(localeProvider);
    final next =
        current.languageCode == 'ar' ? const Locale('en') : const Locale('ar');
    ref.read(localeProvider.notifier).state = next;
    await ref
        .read(preferencesServiceProvider)
        .setString('locale', next.languageCode);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = AppLocalizations.of(context);
    final currentLocale = ref.watch(localeProvider);
    final isAr = currentLocale.languageCode == 'ar';

    if (_checkingBypass) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      body: Stack(
        children: [
          Center(
            child:
                _setupRequired
                    ? SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        vertical: 60,
                        horizontal: 16,
                      ),
                      child: FirstRunSetupCard(onDone: _onSetupDone),
                    )
                    : Card(
                      elevation: 4,
                      child: Container(
                        width: 400,
                        padding: const EdgeInsets.all(32),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(16),
                                child: Image.asset(
                                  'assets/images/cave_restaurants_logo.png',
                                  width: 80,
                                  height: 80,
fit: BoxFit.contain,
                                  errorBuilder:
                                      (_, __, ___) => Icon(
                                        Icons.storefront,
                                        size: 64,
                                        color: cs.primary,
                                      ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                t.tr('appTitle'),
                                style: caveDisplayStyle(
                                  context,
                                  size: 28,
                                  color: CaveTokens.title(
                                    Theme.of(context).brightness,
                                  ),
                                ),
                              ),
                              const PoweredByCave(),
                              const SizedBox(height: 24),
                              if (_employees.length > 1) ...[
                                Text(t.tr('localSelectUser')),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final employee in _employees)
                                      ChoiceChip(
                                        label: Text(employee.displayName),
                                        selected:
                                            _selectedEmployee?.id ==
                                            employee.id,
                                        onSelected:
                                            _loading
                                                ? null
                                                : (_) => setState(() {
                                                  _selectedEmployee = employee;
                                                  _passwordCtrl.clear();
                                                  _error = null;
                                                }),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                              ],
                              TextFormField(
                                controller: _passwordCtrl,
                                decoration: InputDecoration(
                                  labelText: t.tr(
                                    _signInMode == 'pin'
                                        ? 'localPin'
                                        : 'password',
                                  ),
                                  prefixIcon: const Icon(Icons.lock),
                                ),
                                obscureText: true,
                                autofocus: _employees.length == 1,
                                keyboardType:
                                    _signInMode == 'pin'
                                        ? TextInputType.number
                                        : TextInputType.text,
                                inputFormatters:
                                    _signInMode == 'pin'
                                        ? [
                                          FilteringTextInputFormatter
                                              .digitsOnly,
                                          LengthLimitingTextInputFormatter(6),
                                        ]
                                        : null,
                                textInputAction: TextInputAction.done,
                                onFieldSubmitted: (_) => _login(),
                                validator:
                                    (v) =>
                                        v == null || v.isEmpty
                                            ? t.tr('requiredField')
                                            : null,
                              ),
                              const SizedBox(height: 8),
                              if (_error != null)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    _error!,
                                    style: TextStyle(color: cs.error),
                                  ),
                                ),
                              const SizedBox(height: 16),
                              SizedBox(
                                width: double.infinity,
                                height: 48,
                                child: FilledButton(
                                  onPressed:
                                      _loading || _selectedEmployee == null
                                          ? null
                                          : _login,
                                  child:
                                      _loading
                                          ? const SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                          : Text(t.tr('loginButton')),
                                ),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: () => showPinSwitch(context, ref),
                                icon: const Icon(Icons.dialpad, size: 18),
                                label: Text(t.tr('pinSignIn')),
                              ),
                              const SizedBox(height: 4),
                              TextButton(
                                onPressed: _recoverWithKey,
                                child: Text(
                                  t.tr('forgotCredentialsUseRecoveryKey'),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '${t.tr('appVersion')}: $_appVersion',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: cs.outline),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
          ),
          // Language toggle — top-right corner
          Positioned(
            top: 16,
            right: 16,
            child: OutlinedButton.icon(
              onPressed: _toggleLanguage,
              icon: const Icon(Icons.language, size: 16),
              label: Text(isAr ? 'English' : 'العربية'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                textStyle: const TextStyle(fontSize: 13),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
