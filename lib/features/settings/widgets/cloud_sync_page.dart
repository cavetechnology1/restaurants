import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/features/settings/account_cloud_state.dart';
import 'cloud_sync_tab.dart';
import 'settings_shared.dart';
import 'package:cave_restaurants/features/shared/cloud_sync_feedback.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/pending_order_review.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

/// Settings > Cloud Sync: the plain-language status card ("everything is
/// synced", "no internet - 4 changes waiting"...) above the shop link and
/// sync settings. Needs a signed-in Cave account; the POS itself works
/// fully offline without any of this.
class CloudSyncPage extends ConsumerStatefulWidget {
  const CloudSyncPage({super.key, this.showSettings = true});

  /// The sync settings below the card read the real database; widget tests
  /// turn them off to check the card on its own.
  final bool showSettings;

  @override
  ConsumerState<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends ConsumerState<CloudSyncPage> {
  bool _isSyncing = false;
  int _syncStep = 0;
  int _syncTotal = 0;
  String _syncLabel = 'syncInProgress';
  bool _reviewing = false;

  Future<void> _reviewOrders() async {
    if (_reviewing) return;
    final user = ref.read(currentUserProvider);
    if (user == null || user.role != 'owner') return;
    setState(() => _reviewing = true);
    try {
      final cloud = ref.read(cloudSyncServiceProvider);
      final review = await PendingOrderReviewService().load(
        localOwnerId: user.id,
        currentActor: await cloud.cachedCloudActorForIntent(),
        currentShop: await cloud.getLinkedShopId(),
      );
      if (!mounted) return;
      final current = ref.read(currentUserProvider);
      if (current?.id != user.id || current?.role != 'owner') return;
      await showDialog<void>(
        context: context,
        builder:
            (_) =>
                PendingOrderReviewDialog(review: review, localOwnerId: user.id),
      );
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('pendingOrderReviewUnavailable'),
          success: false,
        );
      }
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<void> _syncNow(AppLocalizations t) async {
    if (_isSyncing) return;
    setState(() {
      _isSyncing = true;
      _syncStep = 0;
      _syncTotal = 0;
      _syncLabel = 'syncInProgress';
    });
    CloudSyncResult result;
    try {
      result = await ref
          .read(cloudSyncServiceProvider)
          .fullSync(
            onStepProgress: (current, total, label) {
              if (mounted) {
                setState(() {
                  _syncStep = current;
                  _syncTotal = total;
                  _syncLabel = label;
                });
              }
            },
          );
    } catch (e) {
      result = CloudSyncResult(success: false, error: e.toString());
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
    if (!mounted) return;

    ProductService.invalidateGlobalCache();
    ref.invalidate(cloudSyncSyncStatusProvider);
    ref.invalidate(cloudSyncPendingCountProvider);
    ref.invalidate(cloudCapacityProvider);
    ref.invalidate(productListProvider);
    ref.invalidate(localCustomerDataProvider);
    ref.invalidate(currencyListProvider);
    ref.invalidate(categoryListProvider);
    ref.invalidate(brandListProvider);
    ref.invalidate(localOrderDataProvider);
    ref.invalidate(shopProfileProvider);
    ref.invalidate(whishSettingsProvider);
    ref.invalidate(licenseStatusProvider);
    ref.invalidate(cloudSyncPosSyncEnabledProvider);
    ref.invalidate(cloudSyncEnabledProvider);

    CaveToast.show(
      context,
      cloudSyncResultText(t, result),
      success: result.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    final activity = ref.watch(cloudSyncActivityProvider).valueOrNull;
    final t = AppLocalizations.of(context);
    final email = ref.watch(cloudSyncLinkedEmailProvider).valueOrNull;
    final shopId = ref.watch(cloudSyncLinkedShopIdProvider).valueOrNull;
    final shopName = ref.watch(cloudSyncLinkedShopNameProvider).valueOrNull;
    // Nothing is assumed while still loading: an unknown state never reads
    // as "synced".
    final posSync =
        ref.watch(cloudSyncPosSyncEnabledProvider).valueOrNull ?? false;
    final syncOn = ref.watch(cloudSyncEnabledProvider).valueOrNull ?? false;
    final online = ref.watch(isOnlineProvider).valueOrNull ?? false;
    final pending = ref.watch(cloudSyncPendingCountProvider).valueOrNull ?? 0;
    final status = ref.watch(cloudSyncSyncStatusProvider).valueOrNull;
    final signedIn = email != null && email.isNotEmpty;
    final capacity =
        widget.showSettings
            ? ref.watch(cloudCapacityProvider).valueOrNull
            : null;
    final quota = capacity?['orders'] as Map?;

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SyncStatusCard(
                kind: computeSyncCardKind(
                  signedIn: signedIn,
                  shopLinked: shopId != null && shopId.isNotEmpty,
                  posSyncEnabled: posSync,
                  syncOn: syncOn,
                  online: online,
                  pendingCount: pending,
                  lastSync: latestSync(status),
                  syncIncomplete:
                      (status?.failures.isNotEmpty ?? false) ||
                      (status?.hasOrderReview ?? false),
                ),
                email: email,
                shopName: shopName,
                pendingCount: pending,
                lastSync: latestSync(status),
                isSyncing: _isSyncing || (activity?.running ?? false),
                syncStep:
                    activity?.running == true ? activity!.step : _syncStep,
                syncTotal:
                    activity?.running == true ? activity!.total : _syncTotal,
                syncLabel: t.tr(
                  activity?.running == true ? activity!.label : _syncLabel,
                ),
                failureDetail:
                    status?.hasOrderReview == true &&
                            (status?.failures.isEmpty ?? true)
                        ? t.tr('syncOrderReviewRequired')
                        : cloudSyncFailureText(t, status?.failures ?? {}),
                onSyncNow: () => _syncNow(t),
              ),
              if (widget.showSettings &&
                  ref.watch(currentUserProvider)?.role == 'owner') ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _reviewing ? null : _reviewOrders,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: Text(t.tr('pendingOrderReviewOpen')),
                ),
              ],
              if (quota != null && quota['limit'] != null) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t
                              .tr('cloudOrderUsage')
                              .replaceAll('{used}', '${quota['used']}')
                              .replaceAll('{limit}', '${quota['limit']}'),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          quota['blocked'] == true || quota['warning'] == true
                              ? t.tr('cloudOrderLimitWarning')
                              : t.tr('cloudOrderReset'),
                        ),
                        if (!online)
                          Text(
                            t
                                .tr('cloudUsageCached')
                                .replaceAll(
                                  '{date}',
                                  '${capacity?['checkedAt'] ?? ''}',
                                ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              if (!signedIn)
                const SignInFirstCard()
              else if (widget.showSettings)
                const CloudSyncTab(embedded: true),
            ],
          ),
        ),
      ),
    );
  }
}

/// Read-only local evidence. No action here retries or changes money or records.
class PendingOrderReviewDialog extends ConsumerStatefulWidget {
  const PendingOrderReviewDialog({
    super.key,
    required this.review,
    required this.localOwnerId,
  });
  final PendingOrderReview review;
  final int localOwnerId;

  @override
  ConsumerState<PendingOrderReviewDialog> createState() =>
      _PendingOrderReviewDialogState();
}

class _PendingOrderReviewDialogState
    extends ConsumerState<PendingOrderReviewDialog> {
  late PendingOrderReview review = widget.review;
  bool loading = false;
  bool failed = false;

  Future<void> _page(int offset) async {
    if (loading) return;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final cloud = ref.read(cloudSyncServiceProvider);
      final next = await PendingOrderReviewService().load(
        localOwnerId: widget.localOwnerId,
        currentActor: await cloud.cachedCloudActorForIntent(),
        currentShop: await cloud.getLinkedShopId(),
        offset: offset,
      );
      if (!mounted) return;
      final user = ref.read(currentUserProvider);
      if (user?.id == widget.localOwnerId && user?.role == 'owner') {
        setState(() => review = next);
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final user = ref.watch(currentUserProvider);
    if (user?.id != widget.localOwnerId || user?.role != 'owner') {
      return AlertDialog(
        content: Text(t.tr('pendingOrderReviewUnavailable')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t.tr('close')),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(t.tr('pendingOrderReviewTitle')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.tr('pendingOrderReviewExplanation')),
              const SizedBox(height: 8),
              Text(t.tr('pendingOrderReviewSteps')),
              const SizedBox(height: 12),
              if (review.orders.isEmpty)
                Text(t.tr('pendingOrderReviewEmpty'))
              else
                SizedBox(
                  height: MediaQuery.sizeOf(context).height * 0.35,
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: review.orders.length,
                    itemBuilder: (context, index) {
                      final item = review.orders[index];
                      final identity = switch (item.identity) {
                        'missing' => 'pendingOrderReviewMissing',
                        'different' => 'pendingOrderReviewDifferent',
                        'unavailable' => 'pendingOrderReviewUnavailableContext',
                        'notApplicable' =>
                          'pendingOrderReviewNoPendingIdentity',
                        'matching' => 'pendingOrderReviewMatching',
                        _ => 'pendingOrderReviewUnavailableContext',
                      };
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.receipt,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(item.createdAt),
                              if (item.cloudOrderReference != null)
                                SelectableText(
                                  t
                                      .tr('pendingOrderReviewCloudReference')
                                      .replaceAll(
                                        '{reference}',
                                        item.cloudOrderReference!,
                                      ),
                                ),
                              Text(t.tr(identity)),
                              if (item.hasConflict)
                                Text(t.tr('pendingOrderReviewConflict')),
                              if (item.requiresManualReview)
                                Text(t.tr('pendingOrderReviewManualHold'))
                              else if (item.hasRefreshHold)
                                Text(t.tr('pendingOrderReviewRefreshHold')),
                              Text(
                                t
                                    .tr('pendingOrderReviewDue')
                                    .replaceAll('{currency}', item.currency)
                                    .replaceAll(
                                      '{amount}',
                                      item.due.toString(),
                                    ),
                              ),
                              for (final payment in item.payments)
                                Text(
                                  t
                                      .tr('pendingOrderReviewPayment')
                                      .replaceAll(
                                        '{amount}',
                                        payment.amount.toString(),
                                      )
                                      .replaceAll('{currency}', item.currency)
                                      .replaceAll('{method}', payment.method)
                                      .replaceAll('{time}', payment.paidAt)
                                      .replaceAll(
                                        '{reference}',
                                        payment.reference ??
                                            t.tr(
                                              'pendingOrderReviewNoReference',
                                            ),
                                      ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              if (failed) Text(t.tr('pendingOrderReviewUnavailable')),
              if (review.offset > 0 || review.hasMore)
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed:
                          loading || review.offset == 0
                              ? null
                              : () => _page(
                                (review.offset - 100).clamp(0, review.offset),
                              ),
                      child: Text(t.tr('pendingOrderReviewPrevious')),
                    ),
                    OutlinedButton(
                      onPressed:
                          loading || !review.hasMore
                              ? null
                              : () => _page(review.offset + 100),
                      child: Text(t.tr('pendingOrderReviewNext')),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('close')),
        ),
      ],
    );
  }
}

/// Shown on Subscription and Cloud Sync while no Cave account is signed in.
class SignInFirstCard extends StatelessWidget {
  const SignInFirstCard({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t.tr('stepNeedsSignIn'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(t.tr('signInFirstBody')),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.login),
              label: Text(t.tr('goToAccount')),
              onPressed:
                  () => Navigator.of(
                    context,
                  ).pushReplacementNamed(Routes.settings, arguments: 'account'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The plain-language "am I safe / synced?" card at the top.
class SyncStatusCard extends StatelessWidget {
  const SyncStatusCard({
    super.key,
    required this.kind,
    required this.email,
    required this.shopName,
    required this.pendingCount,
    required this.lastSync,
    required this.isSyncing,
    required this.syncStep,
    required this.syncTotal,
    required this.onSyncNow,
    this.syncLabel = '',
    this.failureDetail = '',
  });

  final SyncCardKind kind;
  final String? email;
  final String? shopName;
  final int pendingCount;
  final DateTime? lastSync;
  final bool isSyncing;
  final int syncStep;
  final int syncTotal;
  final VoidCallback onSyncNow;
  final String syncLabel;
  final String failureDetail;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    late final IconData icon;
    late final Color accent;
    late final String title;
    late final String body;

    switch (kind) {
      case SyncCardKind.incomplete:
        icon = Icons.sync_problem;
        accent = cs.error;
        title = t.tr('syncIncompleteTitle');
        body =
            failureDetail.isEmpty ? t.tr('syncIncompleteBody') : failureDetail;
      case SyncCardKind.offlineMode:
        icon = Icons.cloud_off_outlined;
        accent = cs.outline;
        title = t.tr('syncCardOfflineTitle');
        body = t.tr('syncCardOfflineBody');
      case SyncCardKind.signedInNoShop:
        icon = Icons.person_outline;
        accent = cs.primary;
        title = t
            .tr('syncCardSignedInTitle')
            .replaceAll('{email}', email ?? '');
        body = t.tr('syncCardSignedInBody');
      case SyncCardKind.planLacksSync:
        icon = Icons.lock_outline;
        accent = cs.error;
        title = t.tr('syncCardPlanTitle');
        body = t.tr('syncCardPlanBody');
      case SyncCardKind.syncOff:
        icon = Icons.sync_disabled;
        accent = cs.outline;
        title = t.tr('syncCardOffTitle');
        body = t.tr('syncCardOffBody').replaceAll('{shop}', shopName ?? '');
      case SyncCardKind.neverSynced:
        icon = Icons.cloud_queue;
        accent = cs.primary;
        title = t.tr('syncCardNeverTitle');
        body = t.tr('syncCardNeverBody').replaceAll('{shop}', shopName ?? '');
      case SyncCardKind.noInternet:
        icon = Icons.wifi_off;
        accent = CaveStatus.warning;
        title = t.tr('syncCardNoInternetTitle');
        body =
            pendingCount > 0
                ? t
                    .tr('syncCardNoInternetBody')
                    .replaceAll('{n}', '$pendingCount')
                : t.tr('syncCardNoInternetNothing');
      case SyncCardKind.uploading:
        icon = Icons.cloud_upload_outlined;
        accent = cs.primary;
        title = t
            .tr('syncCardUploadingTitle')
            .replaceAll('{n}', '$pendingCount');
        body = t.tr('syncCardUploadingBody');
      case SyncCardKind.synced:
        icon = Icons.cloud_done_outlined;
        accent = CaveStatus.success;
        title = t.tr('syncCardSyncedTitle');
        body = t
            .tr('syncCardSyncedBody')
            .replaceAll('{shop}', shopName ?? '')
            .replaceAll('{when}', formatSyncAgo(t, lastSync, DateTime.now()));
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: accent, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isSyncing ? t.tr('syncInProgress') : title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(body, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              if (canSyncNow(kind) || isSyncing) ...[
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: isSyncing ? null : onSyncNow,
                  icon:
                      isSyncing
                          ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                          : const Icon(Icons.sync, size: 18),
                  label: Text(t.tr(isSyncing ? 'syncInProgress' : 'syncNow')),
                ),
              ],
            ],
          ),
          if (isSyncing) ...[
            const SizedBox(height: 12),
            if (syncLabel.isNotEmpty) ...[
              Text(syncLabel, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 4),
            ],
            LinearProgressIndicator(
              value: syncTotal > 0 ? syncStep / syncTotal : null,
            ),
            const SizedBox(height: 4),
            Text(
              syncTotal == 0
                  ? t.tr('syncInProgress')
                  : t
                      .tr('syncingProgress')
                      .replaceAll('{step}', '$syncStep')
                      .replaceAll('{total}', '$syncTotal'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}
