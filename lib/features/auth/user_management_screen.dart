import 'dart:async';
import 'dart:math' as math;
import '../../core/services/cloud_paid_authority.dart';
import '../settings/widgets/cloud_paid_benefits_card.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/features/settings/widgets/settings_shared.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Settings > Users & Roles: who can sign in on this computer.
///
/// The first local owner is protected from removal, disabling or demotion.
/// Local staff and credentials remain independent of online Accounts identity.
class UserManagementScreen extends ConsumerStatefulWidget {
  const UserManagementScreen({super.key});

  @override
  ConsumerState<UserManagementScreen> createState() =>
      _UserManagementScreenState();
}

String roleLabel(AppLocalizations t, String role) => switch (role) {
  'owner' => t.tr(
    PosProductBoundary.legacyShopsEnabled ? 'adminRole' : 'localOwner',
  ),
  'manager' => t.tr(
    PosProductBoundary.legacyShopsEnabled
        ? 'shopAdminRole'
        : 'localRoleManager',
  ),
  'cashier' => t.tr('cashier'),
  'waiter' => t.tr('roleWaiter'),
  'kitchen' => t.tr('roleKitchen'),
  _ => role,
};

class _UserManagementScreenState extends ConsumerState<UserManagementScreen> {
  List<UserEntity> _users = [];
  int? _mainOwnerId;
  bool _loading = true;
  CloudPaidStatus? _paidStatus;
  bool _paidStale = true;
  Timer? _paidExpiry;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final auth = ref.read(authServiceProvider);
    final local = ref.read(currentUserProvider);
    final authority = ref.read(cloudPaidRuntimeProvider).authority;
    final users = await auth.listUsers();
    final mainOwner = await auth.mainOwner();
    final paid = authority.enabled ? await authority.inspect() : null;
    if (!mounted || !identical(local, ref.read(currentUserProvider))) return;
    _paidExpiry?.cancel();
    setState(() {
      _paidStatus = paid;
      _paidStale =
          paid?.state == CloudPaidAccessState.active &&
          (paid?.validForMs == null || paid!.validForMs! <= 0);
      _users = users;
      _mainOwnerId = mainOwner?.id;
      _loading = false;
    });
    if (paid?.state == CloudPaidAccessState.active &&
        (paid?.validForMs ?? 0) > 0) {
      _paidExpiry = Timer(
        Duration(milliseconds: math.min(paid!.validForMs!, 300000)),
        () {
          if (mounted) {
            setState(() => _paidStale = true);
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _paidExpiry?.cancel();
    super.dispose();
  }

  void _snack(String text, {bool error = false}) {
    CaveToast.show(context, text, success: !(error));
  }

  void _openLocalOwner() => Navigator.of(
    context,
  ).pushReplacementNamed(Routes.settings, arguments: 'localOwner');

  void _openAccount() => Navigator.of(
    context,
  ).pushReplacementNamed(Routes.settings, arguments: 'account');

  void _openServices() => Navigator.of(
    context,
  ).pushReplacementNamed(Routes.settings, arguments: 'posServices');

  Future<void> _edit([UserEntity? user]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _UserDialog(user: user),
    );
    if (saved == true && mounted) {
      final t = AppLocalizations.of(context);
      _snack(t.tr(user == null ? 'userCreated' : 'userSaved'));
      await _load();
    }
  }

  Future<void> _setActive(UserEntity user, bool active) async {
    try {
      await ref.read(authServiceProvider).updateUser(user.id, isActive: active);
      await _load();
    } catch (e) {
      if (mounted) {
        _snack(
          e.toString().contains('CASHIER_LIMIT_REACHED')
              ? AppLocalizations.of(context).tr(
                PosProductBoundary.legacyShopsEnabled
                    ? 'cashierLimitReached'
                    : 'localEmployeeLimitReached',
              )
              : '$e',
          error: true,
        );
      }
    }
  }

  Future<void> _delete(UserEntity user) async {
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('deleteUser')),
            content: Text(
              t
                  .tr('deleteUserConfirmNamed')
                  .replaceAll('{name}', user.displayName),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('delete')),
              ),
            ],
          ),
    );
    if (confirmed != true) return;
    final result = await ref.read(authServiceProvider).deleteUser(user.id);
    if (!mounted) return;
    _snack(switch (result) {
      DeleteUserResult.deleted => t.tr('userDeleted'),
      DeleteUserResult.deactivated => t.tr('userDeactivatedDueToReferences'),
      DeleteUserResult.blockedLastOwner => t.tr('cannotDeleteLastOwner'),
    }, error: result == DeleteUserResult.blockedLastOwner);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    final currentUser = ref.watch(currentUserProvider);
    const legacy = PosProductBoundary.legacyShopsEnabled;
    final email =
        legacy ? ref.watch(cloudSyncLinkedEmailProvider).valueOrNull : null;
    final signedIn = email != null && email.isNotEmpty;
    final paidEnabled = ref.watch(cloudPaidRuntimeProvider).authority.enabled;
    final capacityState = paidEnabled ? null : ref.watch(localCapacityProvider);
    final capacity = capacityState?.valueOrNull;
    final limit = capacity?['cashiers'];
    final activeEmployees =
        _users.where((user) => user.isActive && user.id != _mainOwnerId).length;
    final canOpenAccount = roleCan(
      currentUser?.role,
      Permission.manageAccountAndCloud,
    );

    return settingsTabBody(
      embedded: false,
      maxWidth: 760,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionCard(
            icon: Icons.group_outlined,
            title: t.tr('usersAndRoles'),
            subtitle: [
              t.tr('usersIntro'),
              if (capacity != null)
                t
                    .tr(
                      limit == null || limit <= 0
                          ? (legacy
                              ? 'employeeAllowanceUnlimited'
                              : 'localEmployeeAllowanceUnlimited')
                          : 'employeeAllowance',
                    )
                    .replaceAll('{used}', '$activeEmployees')
                    .replaceAll('{limit}', '$limit'),
              if (legacy && limit != null && limit > 0 && limit <= 3)
                t.tr('employeeFreeAllowanceBody'),
              if (!legacy && !paidEnabled && capacity == null)
                t.tr(
                  capacityState!.hasError
                      ? 'localEmployeeAllowanceUnavailable'
                      : 'localEmployeeAllowanceLoading',
                ),
              if (!legacy && !paidEnabled) t.tr('localEmployeeAllowanceBody'),
            ].join('\n'),
            trailing: FilledButton.icon(
              onPressed: () => _edit(),
              icon: const Icon(Icons.person_add_alt_1, size: 18),
              label: Text(t.tr('addUser')),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (paidEnabled) ...[
                  CloudEmployeeAllowanceSummary(
                    status:
                        _paidStatus ??
                        const CloudPaidStatus(CloudPaidAccessState.unavailable),
                    used: activeEmployees,
                    stale: _paidStale,
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _load,
                      child: Text(
                        t.isRtl
                            ? 'التحقق من صلاحية الموظفين'
                            : 'Check employee allowance',
                      ),
                    ),
                  ),
                  const Divider(),
                ],
                for (final u in _users) ...[
                  _UserTile(
                    user: u,
                    isMainOwner: u.id == _mainOwnerId,
                    isYou: u.id == currentUser?.id,
                    cloudEmail: u.id == _mainOwnerId ? email : null,
                    showLegacyAccountStatus: legacy,
                    onEdit:
                        u.id == _mainOwnerId
                            ? (canOpenAccount ? _openLocalOwner : null)
                            : () => _edit(u),
                    onDelete:
                        u.id == _mainOwnerId || u.id == currentUser?.id
                            ? null
                            : () => _delete(u),
                    onActive:
                        u.id == _mainOwnerId || u.id == currentUser?.id
                            ? null
                            : (v) => _setActive(u, v),
                  ),
                  if (u != _users.last) const Divider(height: 1),
                ],
              ],
            ),
          ),
          kSettingsSectionGap,
          SettingsSectionCard(
            icon: Icons.admin_panel_settings_outlined,
            title: t.tr('rolesTitle'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final role in staffRoleNames)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 130,
                          child: Text(
                            roleLabel(t, role),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            t.tr(
                              legacy ? 'roleHelp_$role' : 'localRoleHelp_$role',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (legacy && !signedIn && canOpenAccount) ...[
            kSettingsSectionGap,
            SettingsSectionCard(
              icon: Icons.cloud_outlined,
              title: t.tr('usersCaveAccountTitle'),
              child: Row(
                children: [
                  Expanded(child: Text(t.tr('usersCaveAccountBody'))),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: _openAccount,
                    child: Text(t.tr('goToAccount')),
                  ),
                ],
              ),
            ),
          ],
          if (!legacy && canOpenAccount && CloudNativeSetupPolicy.enabled) ...[
            kSettingsSectionGap,
            SettingsSectionCard(
              icon: Icons.cloud_outlined,
              title: t.tr('localEmployeesOnlineTitle'),
              subtitle: t.tr('localEmployeesOnlineBody'),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const Key('employees-online-services'),
                  onPressed: _openServices,
                  child: Text(t.tr('localEmployeesOnlineAction')),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _UserTile extends StatelessWidget {
  const _UserTile({
    required this.user,
    required this.isMainOwner,
    required this.isYou,
    required this.cloudEmail,
    required this.showLegacyAccountStatus,
    required this.onEdit,
    required this.onDelete,
    required this.onActive,
  });

  final UserEntity user;
  final bool isMainOwner;
  final bool isYou;
  final String? cloudEmail;
  final bool showLegacyAccountStatus;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final ValueChanged<bool>? onActive;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final name =
        user.displayName.trim().isEmpty ? user.username : user.displayName;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor:
                user.isActive
                    ? cs.primaryContainer
                    : cs.surfaceContainerHighest,
            child: Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: TextStyle(color: cs.onPrimaryContainer),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: user.isActive ? null : cs.outline,
                      ),
                    ),
                    if (isMainOwner)
                      SettingsStatusChip(
                        label: t.tr('mainOwner'),
                        icon: Icons.verified_outlined,
                      ),
                    if (isYou)
                      SettingsStatusChip(
                        label: t.tr('you'),
                        icon: Icons.person_outline,
                        positive: false,
                      ),
                    if (!user.isActive)
                      SettingsStatusChip(
                        label: t.tr('disabled'),
                        icon: Icons.block,
                        positive: false,
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(children: [Text('  •  ${roleLabel(t, user.role)}')]),
                if (isMainOwner && showLegacyAccountStatus)
                  Text(
                    cloudEmail == null
                        ? t.tr('mainOwnerNoCloud')
                        : t
                            .tr('mainOwnerCloud')
                            .replaceAll('{email}', cloudEmail!),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          if (onActive != null)
            Tooltip(
              message: t.tr(
                user.isActive ? 'userCanSignIn' : 'userCannotSignIn',
              ),
              child: Switch(value: user.isActive, onChanged: onActive),
            ),
          IconButton(
            icon: Icon(
              isMainOwner
                  ? Icons.manage_accounts_outlined
                  : Icons.edit_outlined,
            ),
            tooltip: t.tr(isMainOwner ? 'localOwner' : 'edit'),
            onPressed: onEdit,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: t.tr('delete'),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// Add or edit a local sign-in. The protected main owner has a separate editor.
class _UserDialog extends ConsumerStatefulWidget {
  const _UserDialog({this.user});
  final UserEntity? user;

  @override
  ConsumerState<_UserDialog> createState() => _UserDialogState();
}

class _UserDialogState extends ConsumerState<_UserDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.user?.displayName ?? '',
  );
  late final _username = TextEditingController(
    text:
        widget.user?.username ??
        'employee_${DateTime.now().microsecondsSinceEpoch}',
  );
  final _password = TextEditingController();
  final _pin = TextEditingController();
  late bool _removePin = false;
  late String _role = widget.user?.role ?? 'cashier';
  bool _obscure = true;
  bool _saving = false;

  bool get _isNew => widget.user == null;

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    _password.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final auth = ref.read(authServiceProvider);
    final username = _username.text.trim();
    setState(() => _saving = true);
    try {
      if (_isNew) {
        await auth.createUser(
          username: username,
          displayName: _name.text.trim(),
          role: _role,
          password: _password.text,
        );
        if (_pin.text.isNotEmpty) {
          final created = (await auth.listUsers()).firstWhere(
            (u) => u.username == username,
          );
          await auth.setPin(created.id, _pin.text);
        }
      } else {
        final user = widget.user!;
        await auth.updateUser(
          user.id,
          username: username,
          displayName: _name.text.trim(),
          role: _role,
        );
        if (_password.text.isNotEmpty) {
          await auth.changePassword(user.id, _password.text);
        }
        if (_pin.text.isNotEmpty) {
          await auth.setPin(user.id, _pin.text);
        } else if (_removePin) {
          await auth.setPin(user.id, null);
        }
        final current = ref.read(currentUserProvider);
        if (current != null && current.id == user.id) {
          ref.read(currentUserProvider.notifier).state = UserSession(
            id: current.id,
            username: username,
            displayName: _name.text.trim(),
            role: _role,
          );
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      CaveToast.show(
        context,
        e.toString().contains('CASHIER_LIMIT_REACHED')
            ? t.tr(
              PosProductBoundary.legacyShopsEnabled
                  ? 'cashierLimitReached'
                  : 'localEmployeeLimitReached',
            )
            : '${t.tr('error')}: $e',
        success: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    ref.watch(localSignInModeProvider);
    final minLength = AuthService.minPasswordLength(_role);
    InputDecoration deco(
      String label,
      IconData icon, {
      String? helper,
      String? error,
      Widget? suffix,
    }) => InputDecoration(
      labelText: label,
      helperText: helper,
      errorText: error,
      prefixIcon: Icon(icon, size: 20),
      suffixIcon: suffix,
      border: const OutlineInputBorder(),
      isDense: true,
    );
    return AlertDialog(
      title: Text(t.tr(_isNew ? 'addUser' : 'editUser')),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                autofocus: _isNew,
                decoration: deco(t.tr('fullName'), Icons.badge_outlined),
                validator:
                    (v) =>
                        (v ?? '').trim().isEmpty ? t.tr('fieldRequired') : null,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _role,
                decoration: deco(
                  t.tr('role'),
                  Icons.admin_panel_settings_outlined,
                ),
                items: [
                  for (final r in staffRoleNames)
                    DropdownMenuItem(value: r, child: Text(roleLabel(t, r))),
                ],
                onChanged: (v) => setState(() => _role = v ?? _role),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                obscureText: _obscure,
                decoration: deco(
                  t.tr(
                    _isNew ? 'localPasswordOptional' : 'newPasswordOptional',
                  ),
                  Icons.lock_outline,
                  helper: t
                      .tr('passwordMinChars')
                      .replaceAll('{n}', '$minLength'),
                  suffix: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                validator: (v) {
                  final value = v ?? '';
                  if (value.isEmpty &&
                      (!_isNew ||
                          ref.read(localSignInModeProvider).valueOrNull !=
                              'password')) {
                    return null;
                  }
                  if (value.length < minLength) {
                    return t
                        .tr('passwordMinChars')
                        .replaceAll('{n}', '$minLength');
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _pin,
                obscureText: true,
                enabled: !_removePin,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: deco(
                  t.tr(
                    widget.user?.hasPin == true ? 'pinChange' : 'pinOptional',
                  ),
                  Icons.dialpad,
                  helper: t.tr('pinHelp'),
                ).copyWith(counterText: ''),
                validator: (v) {
                  final value = v ?? '';
                  if (_isNew &&
                      ref.read(localSignInModeProvider).valueOrNull == 'pin' &&
                      value.isEmpty &&
                      _password.text.isEmpty) {
                    return t.tr('localPinRequired');
                  }
                  return value.isEmpty || AuthService.isValidPin(value)
                      ? null
                      : t.tr('pinInvalid');
                },
              ),
              if (widget.user?.hasPin == true)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _removePin,
                  title: Text(t.tr('pinRemove')),
                  onChanged:
                      (v) => setState(() {
                        _removePin = v ?? false;
                        if (_removePin) _pin.clear();
                      }),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(t.tr('cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child:
              _saving
                  ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                  : Text(t.tr(_isNew ? 'create' : 'save')),
        ),
      ],
    );
  }
}
