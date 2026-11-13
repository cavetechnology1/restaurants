import 'central_browser_sign_in.dart';

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// "Continue with Google" for the desktop POS. Desktop has no Firebase Auth
/// SDK (Windows/Linux aren't supported by it), so instead of a native Google
/// popup this reuses the web app's Google sign-in: it starts a pairing code,
/// opens disabled.invalid/link-device with that code pre-filled, and
/// polls until the browser session vouches for it. Works for any way the
/// account signs in on the web (Google or password).
class CaveBrowserSignIn extends ConsumerStatefulWidget {
  const CaveBrowserSignIn({
    super.key,
    required this.onSignedIn,
    this.enabled = true,
  });

  /// Called once the session has been stored (tokens + email).
  final Future<void> Function() onSignedIn;
  final bool enabled;

  static const linkPageBase = 'https://disabled.invalid';

  @override
  ConsumerState<CaveBrowserSignIn> createState() => _CaveBrowserSignInState();
}

class _CaveBrowserSignInState extends ConsumerState<CaveBrowserSignIn> {
  bool _starting = false;
  String? _code;
  Timer? _pollTimer, _expiryTimer;
  bool _polling = false;

  Uri get _linkUri => Uri.parse(
    _code == null
        ? CaveBrowserSignIn.linkPageBase
        : '${CaveBrowserSignIn.linkPageBase}?code=$_code',
  );

  @override
  void dispose() {
    _pollTimer?.cancel();
    _expiryTimer?.cancel();
    _code = null;
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    CaveToast.show(context, message, success: !(error));
  }

  Future<void> _start(AppLocalizations t, {bool create = false}) async {
    setState(() => _starting = true);
    final result = await ref
        .read(cloudSyncServiceProvider)
        .startDevicePairing();
    if (!mounted) return;
    setState(() => _starting = false);

    if (!result.success || result.code == null) {
      _snack(cloudErrorText(t, result.error), error: true);
      return;
    }

    setState(() => _code = result.code);
    final destination =
        create
            ? Uri.https('disabled.invalid', '/register', {
              'returnTo': _linkUri.toString().replaceFirst(
                'https://disabled.invalid',
                '',
              ),
            })
            : _linkUri;
    try {
      if (!await launchUrl(destination, mode: LaunchMode.externalApplication)) {
        _snack(t.tr('browserOpenFailed'), error: true);
      }
    } catch (_) {
      _snack(t.tr('browserOpenFailed'), error: true);
    }
    if (!mounted || _code != result.code) return;
    _expiryTimer?.cancel();
    _expiryTimer = Timer(const Duration(minutes: 10), () {
      _reset();
      _snack(t.tr('accountDeviceCodeExpired'), error: true);
    });
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _poll(t));
  }

  Future<void> _poll(AppLocalizations t) async {
    final code = _code;
    if (code == null || _polling) return;
    _polling = true;
    try {
      final result = await ref
          .read(cloudSyncServiceProvider)
          .pollDevicePairing(
            code,
            shouldAccept: () => mounted && _code == code,
          );
      if (!mounted || _code != code) return;

      if (result.status == 'completed') {
        _reset();
        _snack(t.tr('accountDeviceCodeLinked'));
        await widget.onSignedIn();
      } else if (result.status == 'expired') {
        _reset();
        _snack(t.tr('accountDeviceCodeExpired'), error: true);
      }
    } finally {
      _polling = false;
    }
  }

  void _reset() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (mounted) setState(() => _code = null);
  }

  @override
  Widget build(BuildContext context) {
    if (CloudSyncService.useCentralAccounts) {
      return CentralBrowserSignIn(
        onSignedIn: widget.onSignedIn,
        enabled: widget.enabled,
      );
    }
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    if (_starting) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_code == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            onPressed: widget.enabled ? () => _start(t) : null,
            icon: Image.asset(
              'assets/images/cave_logo.png',
              width: 24,
              height: 24,
            ),
            label: Text(t.tr('signInWithCave')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: widget.enabled ? () => _start(t, create: true) : null,
            icon: const Icon(Icons.person_add_outlined),
            label: Text(t.tr('createCaveAccount')),
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.tr('caveBrowserInstructions'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          Center(
            child: SelectableText(
              _code!,
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                letterSpacing: 4,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  t.tr('googleSignInWaiting'),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                onPressed: () =>
                    launchUrl(_linkUri, mode: LaunchMode.externalApplication),
                child: Text(t.tr('googleSignInOpenBrowser')),
              ),
              TextButton(onPressed: _reset, child: Text(t.tr('cancel'))),
            ],
          ),
        ],
      ),
    );
  }
}
