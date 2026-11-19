import 'dart:async';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';

/// Cloud identity opens in the system browser; local staff/PIN access stays independent.
class CentralBrowserSignIn extends ConsumerStatefulWidget {
  const CentralBrowserSignIn({
    super.key,
    required this.onSignedIn,
    this.enabled = true,
  });
  final Future<void> Function() onSignedIn;
  final bool enabled;
  @override
  ConsumerState<CentralBrowserSignIn> createState() =>
      _CentralBrowserSignInState();
}

class _CentralBrowserSignInState extends ConsumerState<CentralBrowserSignIn> {
  bool _busy = false,
      _cancelling = false,
      _cancelled = false,
      _finishing = false,
      _detailsPending = false;
  int _attempt = 0;
  late final CloudSyncService _cloud;
  String? _error;
  @override
  void initState() {
    super.initState();
    _cloud = ref.read(cloudSyncServiceProvider);
  }

  @override
  void dispose() {
    _attempt++;
    if (_busy && !_finishing) {
      unawaited(_cloud.cancelAccountsSignIn().catchError((Object _) {}));
    }
    super.dispose();
  }

  Future<void> _start() async {
    if (_busy || !widget.enabled) return;
    final language = AppLocalizations.of(context).locale.languageCode;
    final attempt = ++_attempt;
    setState(() {
      _busy = true;
      _error = null;
      _cancelled = false;
    });
    if (_detailsPending) {
      await _finish(attempt);
      return;
    }
    bool success;
    try {
      success = (await _cloud.signInWithAccounts(language: language)).success;
    } catch (_) {
      success = false;
    }
    if (!mounted || attempt != _attempt) return;
    if (success) {
      await _finish(attempt);
    } else {
      setState(() {
        _busy = false;
        _error = 'centralAccountSignInFailed';
      });
    }
  }

  Future<void> _finish(int attempt) async {
    setState(() => _finishing = true);
    try {
      await widget.onSignedIn();
      _detailsPending = false;
    } catch (_) {
      if (mounted && attempt == _attempt) {
        setState(() {
          _detailsPending = true;
          _error = 'centralAccountDetailsFailed';
        });
      }
    }
    if (mounted && attempt == _attempt) {
      setState(() {
        _busy = false;
        _finishing = false;
      });
    }
  }

  Future<void> _cancel() async {
    if (!_busy || _cancelling) return;
    _attempt++;
    setState(() => _cancelling = true);
    try {
      await _cloud.cancelAccountsSignIn();
    } catch (_) {
      /* Generation fencing still refuses this cancelled attempt. */
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _cancelling = false;
        _cancelled = true;
        _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Image.asset(
                'assets/images/cave_restaurants_logo.png',
                width: 80,
                height: 80,
                fit: BoxFit.contain,
                excludeFromSemantics: true,
                errorBuilder:
                    (_, __, ___) => const Icon(Icons.point_of_sale, size: 56),
              ),
            ),
            const SizedBox(height: 12),
            Semantics(
              header: true,
              child: Text(
                t.tr('centralAccountProductName'),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(t.tr('centralAccountEntryBody'), textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 52),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
              onPressed: widget.enabled && !_busy ? _start : null,
              icon:
                  _busy
                      ? const ExcludeSemantics(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                      : const Icon(Icons.open_in_browser),
              label: Text(
                t.tr(
                  _detailsPending
                      ? 'centralAccountRefresh'
                      : _error == null
                      ? 'accountContinueWithCave'
                      : 'centralAccountRetry',
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                t.tr(
                  _busy
                      ? (_finishing
                          ? 'centralAccountFinishing'
                          : _cancelling
                          ? 'centralAccountCancelling'
                          : 'centralAccountBrowserWaiting')
                      : _cancelled
                      ? 'centralAccountCancelled'
                      : 'centralAccountSessionHint',
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (_busy && !_finishing)
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _cancelling ? null : _cancel,
                child: Text(t.tr('centralAccountCancel')),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    t.tr(_error!),
                    key: const Key('central-sign-in-error'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              t.tr(
                widget.enabled
                    ? 'centralAccountOfflineHint'
                    : 'accountNeedsInternet',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
