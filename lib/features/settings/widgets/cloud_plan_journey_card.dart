import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../core/services/cloud_paid_lease_v3.dart';
import '../../../core/services/cloud_plan_journey.dart';

/// Caller owns trusted Accounts session wiring. No production gateway is defaulted.
class CloudPlanJourneyCard extends StatefulWidget {
  const CloudPlanJourneyCard({
    super.key,
    this.journey,
    this.sessionGeneration,
    this.onNewRequest,
    this.readOnly = false,
    this.now,
  });
  final CloudPlanJourney? journey;
  final Future<void> Function()? onNewRequest;
  final Object? sessionGeneration;
  final bool readOnly;
  final DateTime Function()? now;
  @override
  State<CloudPlanJourneyCard> createState() => _CloudPlanJourneyCardState();
}

class _CloudPlanJourneyCardState extends State<CloudPlanJourneyCard> {
  int generation = 0;
  bool dialogOpen = false, newRequestRunning = false;
  Timer? expiry;
  DateTime get now => widget.now?.call() ?? DateTime.now();
  String t(String en, String ar) =>
      Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
  @override
  void didUpdateWidget(covariant CloudPlanJourneyCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.journey != widget.journey ||
        oldWidget.sessionGeneration != widget.sessionGeneration ||
        oldWidget.readOnly != widget.readOnly) {
      generation++;
      expiry?.cancel();
      oldWidget.journey?.cancel();
      widget.journey?.cancel();
    }
  }

  @override
  void dispose() {
    generation++;
    expiry?.cancel();
    widget.journey?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    final j = widget.journey;
    if (j == null || !j.connected || j.busy) return;
    final run = generation;
    final task = j.load();
    setState(() {});
    await task;
    if (mounted && run == generation) setState(() {});
  }

  String price(CloudCatalogPlan p) {
    final raw = p.amount.toString().padLeft(p.exponent + 1, '0');
    final amount =
        p.exponent == 0
            ? raw
            : '${raw.substring(0, raw.length - p.exponent)}.${raw.substring(raw.length - p.exponent)}';
    final period = switch (p.billing) {
      'monthly' => t('monthly', 'شهرياً'),
      'yearly' => t('yearly', 'سنوياً'),
      _ => t('one-time', 'مرة واحدة'),
    };
    return '$amount ${p.currency} · $period';
  }

  String commercialState(String value) => switch (value) {
    'active' => t('Online subscription active', 'الاشتراك عبر الإنترنت نشط'),
    'pending' => t(
      'Online subscription awaiting payment',
      'الاشتراك عبر الإنترنت بانتظار الدفع',
    ),
    'expired' => t(
      'Online subscription expired',
      'انتهى الاشتراك عبر الإنترنت',
    ),
    'canceled' => t(
      'Online subscription canceled',
      'أُلغي الاشتراك عبر الإنترنت',
    ),
    'suspended' => t(
      'Online subscription suspended',
      'عُلّق الاشتراك عبر الإنترنت',
    ),
    'held' => t('Payment under review', 'الدفع قيد المراجعة'),
    'refunded' => t('Payment refunded', 'أُعيدت الدفعة'),
    'disputed' => t('Payment disputed', 'الدفعة متنازع عليها'),
    _ => t('Online status unavailable', 'الحالة عبر الإنترنت غير متاحة'),
  };

  Future<void> request(CloudCatalogPlan plan) async {
    final j = widget.journey;
    if (widget.readOnly ||
        plan.syncUnavailable ||
        j == null ||
        !j.connected ||
        j.busy ||
        j.pending ||
        j.enrollmentUncertain ||
        j.canceled ||
        j.cancellationUncertain ||
        dialogOpen) {
      return;
    }
    final run = generation;
    final session = j.gateway?.sessionGeneration;
    final catalog = j.catalog;
    dialogOpen = true;
    bool? accepted;
    try {
      accepted = await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: Text(t('Request this plan?', 'طلب هذه الخطة؟')),
              content: SingleChildScrollView(
                child: Text(
                  '${plan.name}\n${price(plan)}\n${t('Organization', 'المؤسسة')}: ${j.binding.organization}\n${t('Product', 'المنتج')}: ${j.binding.product}\n${t('Installation', 'التثبيت')}: ${j.binding.instance}\n${t('Catalog version', 'إصدار الخطط')}: ${catalog!.revision}\n${t('Plan reference', 'مرجع الخطة')}: ${plan.id}\n${plan.limits.entries.map((e) => '${e.key}: ${e.value} ${plan.limitUnits[e.key]}').join('\n')}\n\n${t('This sends a pending enrollment request only. No payment is collected and no paid features are activated.', 'يُرسل طلب اشتراك قيد الانتظار فقط. لن يُحصّل أي مبلغ ولن تُفعّل ميزات مدفوعة.')}',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('Cancel', 'إلغاء')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(t('Request plan', 'طلب الخطة')),
                ),
              ],
            ),
      );
    } finally {
      dialogOpen = false;
    }
    if (!mounted ||
        run != generation ||
        accepted != true ||
        !j.connected ||
        session != j.gateway?.sessionGeneration ||
        !identical(catalog, j.catalog)) {
      return;
    }
    final task = j.requestPending(plan.id);
    setState(() {});
    await task;
    if (mounted && run == generation) setState(() {});
  }

  Future<void> refreshEnrollment() async {
    final j = widget.journey;
    if (j == null || !j.connected || j.busy) return;
    final run = generation;
    final task = j.refreshEnrollment();
    setState(() {});
    await task;
    if (mounted && run == generation) setState(() {});
  }

  Future<void> cancelEnrollment() async {
    final j = widget.journey;
    if (widget.readOnly || j == null || !j.canCancelPending || dialogOpen) {
      return;
    }
    final run = generation, session = j.gateway?.sessionGeneration;
    dialogOpen = true;
    bool? accepted;
    try {
      accepted = await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: Text(
                t('Cancel pending enrollment?', 'إلغاء طلب الاشتراك المعلق؟'),
              ),
              content: Text(
                '${j.binding.organization} / ${j.binding.product} / ${j.binding.subscription}\n\n${t('This cancels only the pending request. It does not cancel a payment, issue a refund or change offline access.', 'يلغي الطلب المعلق فقط. لا يلغي دفعة أو يصدر استرداداً ولا يغير العمل دون اتصال.')}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('Keep request', 'الاحتفاظ بالطلب')),
                ),
                FilledButton(
                  key: const Key('cloud-confirm-cancel-pending'),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    t('Cancel pending request', 'إلغاء الطلب المعلق'),
                  ),
                ),
              ],
            ),
      );
    } finally {
      dialogOpen = false;
    }
    if (!mounted ||
        run != generation ||
        widget.journey != j ||
        accepted != true ||
        session != j.gateway?.sessionGeneration ||
        !j.canCancelPending) {
      return;
    }
    final task = j.cancelPendingEnrollment();
    setState(() {});
    await task;
    if (mounted && run == generation) setState(() {});
  }

  Future<void> newRequest() async {
    final j = widget.journey, action = widget.onNewRequest;
    if (widget.readOnly ||
        j == null ||
        action == null ||
        !j.connected ||
        !j.canceled ||
        j.busy ||
        dialogOpen ||
        newRequestRunning) {
      return;
    }
    final run = generation, session = j.gateway?.sessionGeneration;
    dialogOpen = true;
    bool? accepted;
    try {
      accepted = await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: Text(
                t('Prepare a new plan request?', 'تحضير طلب خطة جديد؟'),
              ),
              content: Text(
                '${j.binding.organization} / ${j.binding.product}\n\n${t('Rechecks the canceled request and saves a new request identity for this installation. No enrollment or payment is sent.', 'يعيد التحقق من الطلب الملغى ويحفظ هوية طلب جديدة لهذا التثبيت. لا يُرسل اشتراك أو دفع.')}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('Cancel', 'إلغاء')),
                ),
                FilledButton(
                  key: const Key('cloud-confirm-new-request'),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(t('Prepare new request', 'تحضير طلب جديد')),
                ),
              ],
            ),
      );
    } finally {
      dialogOpen = false;
    }
    if (!mounted ||
        accepted != true ||
        run != generation ||
        widget.journey != j ||
        session != j.gateway?.sessionGeneration ||
        !j.canceled) {
      return;
    }
    setState(() => newRequestRunning = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => newRequestRunning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final j = widget.journey;
    expiry?.cancel();
    final online = j?.commercialStatus;
    var outdated = false;
    if (j?.commerciallyManaged == true && online != null) {
      var end = online.evaluatedAt.add(const Duration(minutes: 5));
      if (online.reason == 'active' &&
          online.paidUntil != null &&
          online.paidUntil!.isBefore(end)) {
        end = online.paidUntil!;
      }
      outdated = online.evaluatedAt.isAfter(now) || !end.isAfter(now);
      if (!outdated) {
        expiry = Timer(end.difference(now), () {
          if (mounted) setState(() {});
        });
      }
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Plans', 'الخطط'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(
              t('Local restaurant operations', 'تشغيل المطعم محلياً'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Text(
              t(
                'Tables, the local kitchen and checkout work without a Cave account.',
                'تعمل الطاولات والمطبخ المحلي والصندوق دون حساب كهف.',
              ),
            ),
            const SizedBox(height: 16),
            if (j == null || !j.connected)
              Text(
                t(
                  'Online plans will be available after a secure Cave Accounts connection is configured.',
                  'ستتوفر الخطط عبر الإنترنت بعد تهيئة اتصال آمن بحسابات كهف.',
                ),
              )
            else ...[
              if (widget.readOnly)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    t(
                      'Your current membership is read-only. You can review plans and enrollment status; an owner or billing member manages requests.',
                      'عضويتك الحالية للعرض فقط. يمكنك مراجعة الخطط وحالة الاشتراك؛ يدير المالك أو عضو الفوترة الطلبات.',
                    ),
                  ),
                ),
              if (j.commerciallyManaged) ...[
                Text(
                  outdated
                      ? t(
                        'Online status needs refresh',
                        'تحتاج الحالة عبر الإنترنت إلى تحديث',
                      )
                      : commercialState(j.commercialStatus!.reason),
                ),
                if (j.commercialStatus!.paidUntil case final end?)
                  Text(
                    '${t('Reported paid coverage ends', 'تنتهي التغطية المدفوعة المبلّغ عنها')}: ${DateFormat('d MMM y, HH:mm', Localizations.localeOf(context).languageCode).format(end.toUtc())} UTC',
                  ),
                const SizedBox(height: 8),
                Text(
                  t(
                    'Manage this subscription and its payments below. This online status never replaces the free offline POS.',
                    'أدر هذا الاشتراك ومدفوعاته أدناه. لا تحل هذه الحالة عبر الإنترنت محل نقطة المبيع المجانية دون اتصال.',
                  ),
                ),
              ] else if (j.cancellationUncertain)
                Text(
                  t(
                    'Cancellation status is uncertain. Refresh status or retry the same request; no payment cancellation is confirmed.',
                    'حالة الإلغاء غير مؤكدة. حدّث الحالة أو أعد الطلب نفسه؛ لم يتم تأكيد إلغاء أي دفعة.',
                  ),
                )
              else if (j.canceled)
                Text(
                  t(
                    'Pending request canceled. No payment or refund was performed. A new enrollment needs a new request identity.',
                    'أُلغي الطلب المعلق. لم يتم دفع أو استرداد أي مبلغ. طلب اشتراك جديد يحتاج هوية طلب جديدة.',
                  ),
                )
              else if (j.pending)
                Text(
                  t(
                    'Plan request pending. No payment or paid activation.',
                    'طلب الخطة قيد الانتظار. لا دفع أو تفعيل مدفوع.',
                  ),
                )
              else if (j.enrollmentUncertain)
                Text(
                  t(
                    'Request status is uncertain. Check Cloud before trying another plan. Free offline remains available.',
                    'حالة الطلب غير مؤكدة. تحقق من السحابة قبل طلب خطة أخرى. يبقى العمل المجاني دون اتصال متاحاً.',
                  ),
                )
              else if (j.failed)
                Text(
                  t(
                    'Cloud unavailable. Continue offline and try again later.',
                    'السحابة غير متاحة. تابع دون اتصال وحاول لاحقاً.',
                  ),
                ),
              if (j.catalog != null && !j.catalog!.published)
                Text(
                  t(
                    'No online plans are published yet. Free offline remains available.',
                    'لم تُنشر خطط عبر الإنترنت بعد. يبقى العمل المجاني دون اتصال متاحاً.',
                  ),
                ),
              if (j.catalog?.published == true && j.catalog!.plans.isEmpty)
                Text(
                  t(
                    'No plans are available for this organization in this catalog version. Refresh later or contact your administrator. Free offline remains available.',
                    'لا توجد خطط متاحة لهذه المؤسسة في هذا الإصدار. حدّث لاحقاً أو تواصل مع المسؤول. يبقى العمل المجاني دون اتصال متاحاً.',
                  ),
                ),
              if (j.busy) const LinearProgressIndicator(),
              if (!widget.readOnly && j.canceled && widget.onNewRequest != null)
                TextButton(
                  key: const Key('cloud-new-request'),
                  onPressed: newRequestRunning || j.busy ? null : newRequest,
                  child: Text(
                    t('Prepare new plan request', 'تحضير طلب خطة جديد'),
                  ),
                ),
              if (j.supportsLifecycle)
                TextButton(
                  key: const Key('cloud-refresh-enrollment'),
                  onPressed: j.busy ? null : refreshEnrollment,
                  child: Text(
                    t('Refresh enrollment status', 'تحديث حالة الاشتراك'),
                  ),
                ),
              if (!widget.readOnly && j.canCancelPending)
                TextButton(
                  key: const Key('cloud-cancel-pending'),
                  onPressed: cancelEnrollment,
                  child: Text(
                    t('Cancel pending request', 'إلغاء الطلب المعلق'),
                  ),
                ),
              OutlinedButton(
                key: const Key('cloud-load-plans'),
                onPressed:
                    j.busy ||
                            !widget.readOnly &&
                                (j.pending ||
                                    j.enrollmentUncertain ||
                                    j.canceled ||
                                    j.cancellationUncertain)
                        ? null
                        : load,
                child: Text(t('View plans', 'عرض الخطط')),
              ),
              for (final p in j.catalog?.plans ?? <CloudCatalogPlan>[])
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        p.name,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      if (p.syncUnavailable)
                        Text(
                          t(
                            'Planned: local restaurant tools plus data sync when connected.',
                            'مخطط لها: أدوات تشغيل المطعم محلياً مع مزامنة البيانات عند الاتصال.',
                          ),
                        )
                      else if (p.id == 'offline' &&
                          p.features.contains(cloudFullOfflineCapability))
                        Text(
                          t(
                            'Lifetime analytics and the listed employee allowance work offline after activation on this computer.',
                            'تعمل التحليلات الشاملة وعدد الموظفين المحدد دون اتصال بعد التفعيل على هذا الكمبيوتر.',
                          ),
                        ),
                      if (p.syncUnavailable)
                        Text(
                          t('Sync is in preparation', 'المزامنة قيد الإعداد'),
                          key: Key('cloud-unavailable-${p.id}'),
                        )
                      else ...[
                        Text(price(p)),
                        for (final feature in p.features)
                          if (feature != cloudFullOfflineCapability)
                            Text(feature),
                        for (final limit in p.limits.entries)
                          Text(
                            limit.key == 'cashiers'
                                ? t(
                                  '${limit.value} total employees · primary owner separate',
                                  '${limit.value} موظفين إجمالاً · المالك الأساسي منفصل',
                                )
                                : '${limit.key}: ${limit.value} ${p.limitUnits[limit.key]}',
                          ),
                      ],
                      if (!p.syncUnavailable &&
                          !widget.readOnly &&
                          !j.commerciallyManaged)
                        OutlinedButton(
                          key: Key('cloud-request-${p.id}'),
                          onPressed:
                              j.busy ||
                                      j.pending ||
                                      j.enrollmentUncertain ||
                                      j.canceled ||
                                      j.cancellationUncertain
                                  ? null
                                  : () => request(p),
                          child: Text(t('Request plan', 'طلب الخطة')),
                        ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
