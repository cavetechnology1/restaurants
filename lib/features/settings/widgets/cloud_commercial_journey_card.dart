import '../../../core/services/cloud_paid_runtime.dart'
    show CloudPaidCapability;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../core/services/cloud_commercial_journey.dart';
import '../../shared/cave_ui.dart';

/// A scoped online commercial workspace. The caller supplies the current
/// Accounts journey and owns its lifetime. No initial request, browser opening,
/// persistent authentication, local license conversion or offline restriction.
class CloudCommercialJourneyCard extends StatefulWidget {
  const CloudCommercialJourneyCard({
    super.key,
    this.journey,
    this.sessionGeneration,
    this.organizationName,
    this.openCheckout,
    this.cancelOnDispose = true,
    this.employeeActivationSupport,
    this.localContextCurrent,
    this.localContextKey,
  });
  final CloudCommercialJourney? journey;
  final Object? sessionGeneration;
  final String? organizationName;
  final Future<bool> Function(Uri)? openCheckout;
  final bool cancelOnDispose;
  final Future<CloudPaidCapability> Function()? employeeActivationSupport;
  final bool Function()? localContextCurrent;
  final Object? localContextKey;

  @override
  State<CloudCommercialJourneyCard> createState() =>
      _CloudCommercialJourneyCardState();
}

enum _View { subscriptions, payments, history }

class _CloudCommercialJourneyCardState
    extends State<CloudCommercialJourneyCard> {
  _View view = _View.subscriptions;
  int generation = 0;
  bool working = false, confirming = false, loaded = false;
  Object? displayedSession;
  String? feedback;
  bool feedbackFailed = false;
  Timer? expiry;

  bool get arabic => Localizations.localeOf(context).languageCode == 'ar';
  String t(String en, String ar) => arabic ? ar : en;
  CloudCommercialJourney? get journey => widget.journey;
  bool get connected =>
      journey?.connected == true &&
      (widget.sessionGeneration == null ||
          journey!.sessionGeneration == widget.sessionGeneration);
  bool get showing =>
      connected && loaded && displayedSession == journey!.sessionGeneration;
  bool get busy => working || confirming || journey?.busy == true;
  bool get localCurrent {
    try {
      return widget.localContextCurrent?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  bool get writable =>
      showing &&
      localCurrent &&
      journey!.canManage &&
      !busy &&
      !snapshotsStale &&
      !journey!.failed &&
      !journey!.uncertain &&
      journey!.recovery.isEmpty;

  bool stale(CloudCommercialSubscription subscription) {
    final now = journey!.now();
    return now.isBefore(subscription.evaluatedAt) ||
        now.difference(subscription.evaluatedAt) >=
            const Duration(minutes: 5) ||
        subscription.state == 'active' &&
            subscription.paidUntil != null &&
            !subscription.paidUntil!.isAfter(now);
  }

  bool get snapshotsStale =>
      showing &&
      [
        ...journey!.subscriptions,
        if (journey!.selectedSubscription != null)
          journey!.selectedSubscription!,
      ].any(stale);
  void scheduleExpiry() {
    expiry?.cancel();
    final j = journey;
    if (j == null || !showing || snapshotsStale) return;
    final now = j.now();
    DateTime? next;
    for (final s in [
      ...j.subscriptions,
      if (j.selectedSubscription != null) j.selectedSubscription!,
    ]) {
      for (final end in [
        s.evaluatedAt.add(const Duration(minutes: 5)),
        if (s.state == 'active' && s.paidUntil != null) s.paidUntil!,
      ]) {
        if (end.isAfter(now) && (next == null || end.isBefore(next))) {
          next = end;
        }
      }
    }
    if (next != null) {
      expiry = Timer(next.difference(now), () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didUpdateWidget(covariant CloudCommercialJourneyCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged =
        oldWidget.journey != widget.journey ||
        oldWidget.sessionGeneration != widget.sessionGeneration;
    if (scopeChanged ||
        !identical(oldWidget.localContextKey, widget.localContextKey)) {
      generation++;
      expiry?.cancel();
      if (scopeChanged) {
        oldWidget.journey?.cancel();
      } else {
        oldWidget.journey?.interruptPending();
      }
      working = confirming = loaded = false;
      displayedSession = null;
      feedback = null;
      view = _View.subscriptions;
    }
  }

  @override
  void dispose() {
    generation++;
    expiry?.cancel();
    if (widget.cancelOnDispose) {
      widget.journey?.cancel();
    } else {
      widget.journey?.interruptPending();
    }
    super.dispose();
  }

  bool current(CloudCommercialJourney j, int stamp, Object? session) =>
      mounted &&
      generation == stamp &&
      identical(j, widget.journey) &&
      connected &&
      j.sessionGeneration == session &&
      localCurrent;

  Future<void> run(
    Future<void> Function(CloudCommercialJourney) action, {
    String? success,
  }) async {
    final j = journey;
    if (j == null || !connected || busy) return;
    final stamp = generation, session = j.sessionGeneration;
    setState(() {
      working = true;
      feedback = null;
      feedbackFailed = false;
    });
    try {
      await action(j);
      if (!current(j, stamp, session)) return;
      setState(() {
        loaded = true;
        displayedSession = session;
        feedbackFailed = j.failed;
        feedback =
            j.uncertain || j.recovery.isNotEmpty
                ? t(
                  'A previous request needs review. Use its saved recovery action; do not start a replacement payment.',
                  'يحتاج طلب سابق إلى المراجعة. استخدم إجراء استعادته المحفوظ؛ لا تبدأ دفعة بديلة.',
                )
                : j.failed && j.lastActionConfirmed
                ? t(
                  'The change was recorded, but current details could not be refreshed. Refresh this workspace before another change; do not prepare a replacement payment.',
                  'سُجّل التغيير، لكن تعذّر تحديث التفاصيل الحالية. حدّث مساحة العمل قبل تغيير آخر؛ لا تُعدّ دفعة بديلة.',
                )
                : j.failed
                ? t(
                  'Cloud information could not be refreshed. Your local sales and records remain available.',
                  'تعذّر تحديث معلومات السحابة. تبقى المبيعات والسجلات المحلية متاحة.',
                )
                : success;
      });
    } catch (_) {
      if (!current(j, stamp, session)) return;
      setState(() {
        loaded = true;
        displayedSession = session;
        feedbackFailed = true;
        feedback = t(
          'The request could not be confirmed. Refresh and review saved requests before trying again. Free offline use remains available.',
          'تعذّر تأكيد الطلب. حدّث وراجع الطلبات المحفوظة قبل المحاولة مجددًا. يبقى الاستخدام المجاني دون اتصال متاحًا.',
        );
      });
    } finally {
      if (mounted && stamp == generation) setState(() => working = false);
    }
  }

  String money(CloudCommercialPrice price) {
    final digits = price.amount.toString().padLeft(price.exponent + 1, '0');
    final split = digits.length - price.exponent;
    final whole = price.exponent == 0 ? digits : digits.substring(0, split);
    final grouped = whole.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (match) => '${match[1]},',
    );
    return '$grouped${price.exponent == 0 ? '' : '.${digits.substring(split)}'} ${price.currency}';
  }

  String period(String billing) => switch (billing) {
    'monthly' => t('Monthly', 'شهري'),
    'yearly' => t('Yearly', 'سنوي'),
    _ => t('One-time', 'لمرة واحدة'),
  };
  String date(DateTime? value) =>
      value == null
          ? t('Not available', 'غير متاح')
          : '${DateFormat('d MMM y, HH:mm', arabic ? 'ar' : 'en').format(value.toUtc())} UTC';
  String status(String state) => switch (state) {
    'active' => t('Active', 'نشط'),
    'pending' => t('Awaiting payment', 'بانتظار الدفع'),
    'suspended' => t('Suspended', 'معلّق'),
    'canceled' => t('Canceled', 'ملغي'),
    'expired' => t('Expired', 'منتهي'),
    'settled' => t('Payment verified', 'الدفع موثّق'),
    'held' => t('Under review', 'قيد المراجعة'),
    'refunded' => t('Refunded', 'مسترد'),
    'disputed' => t('Disputed', 'متنازع عليه'),
    _ => t('Awaiting verification', 'بانتظار التحقق'),
  };
  String provider(String state) => switch (state) {
    'success' => t('Whish reported success', 'أبلغت ويش عن النجاح'),
    'failed' => t('Whish reported failure', 'أبلغت ويش عن الفشل'),
    'pending' => t('Pending', 'قيد الانتظار'),
    _ => t('Not confirmed', 'غير مؤكدة'),
  };
  String operation(String value) => switch (value) {
    'cancel_now' => t('Cancel subscription now', 'إلغاء الاشتراك الآن'),
    'cancel_at_period_end' => t(
      'Cancel at period end',
      'إلغاء عند نهاية الفترة',
    ),
    'keep_active' => t('Keep subscription active', 'إبقاء الاشتراك نشطًا'),
    'suspend' => t('Suspend subscription', 'تعليق الاشتراك'),
    'resume' => t('Resume subscription', 'استئناف الاشتراك'),
    _ => t('Subscription updated', 'حُدّث الاشتراك'),
  };

  Widget note(String value, {bool warning = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          warning ? Icons.info_outline : Icons.check_circle_outline,
          size: 20,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(value)),
      ],
    ),
  );
  Widget row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        SelectableText(value),
      ],
    ),
  );
  Widget action(
    String key,
    String label,
    IconData icon,
    VoidCallback? onPressed, {
    bool primary = false,
  }) =>
      primary
          ? FilledButton.icon(
            key: Key(key),
            onPressed: onPressed,
            icon: Icon(icon),
            label: Text(label),
          )
          : OutlinedButton.icon(
            key: Key(key),
            onPressed: onPressed,
            icon: Icon(icon),
            label: Text(label),
          );

  String localActivationNotice(CloudPaidCapability capability) {
    final state = switch (capability) {
      CloudPaidCapability.disabled => t(
        'Additional employee activation is disabled in this edition.',
        'تفعيل الموظفين الإضافيين غير مفعّل في هذا الإصدار.',
      ),
      CloudPaidCapability.unsupported => t(
        'Additional employee activation is unsupported on this computer.',
        'تفعيل الموظفين الإضافيين غير مدعوم على هذا الكمبيوتر.',
      ),
      CloudPaidCapability.unqualified => t(
        'Local employee activation has not been qualified on this computer.',
        'لم تُعتمد إمكانية تفعيل الموظفين على هذا الكمبيوتر.',
      ),
      CloudPaidCapability.unavailable => t(
        'Local employee activation could not be checked.',
        'تعذّر التحقق من إمكانية تفعيل الموظفين على هذا الكمبيوتر.',
      ),
    };
    return '$state ${t('A payment can still collect money, but it does not enable or extend an additional employee allowance here. That requires qualified signed delivery for this exact installation. Existing staff and free offline work remain available.', 'قد يُحصّل الدفع مبلغاً، لكنه لا يفعّل العدد الإضافي للموظفين هنا ولا يمدد مدته. يتطلب ذلك تفعيلًا موثّقًا لهذا التثبيت نفسه. يبقى الموظفون الحاليون والعمل المجاني دون اتصال متاحين.')}';
  }

  Future<void> confirm({
    required String title,
    required List<String> terms,
    required String explanation,
    required bool Function() sameTarget,
    required Future<void> Function(CloudCommercialJourney) action,
    required String success,
    bool recovery = false,
    bool purchase = false,
  }) async {
    final j = journey;
    if (j == null ||
        !connected ||
        busy ||
        !sameTarget() ||
        (!recovery && !writable)) {
      return;
    }
    final stamp = generation, session = j.sessionGeneration;
    setState(() => confirming = true);
    bool accepted = false;
    var capability = CloudPaidCapability.unqualified;
    try {
      if (purchase) {
        try {
          capability = await (widget.employeeActivationSupport?.call() ??
                  Future.value(CloudPaidCapability.unqualified))
              .timeout(const Duration(seconds: 4));
        } catch (_) {
          capability = CloudPaidCapability.unavailable;
        }
        if (!mounted || !current(j, stamp, session) || !sameTarget()) return;
      }
      accepted =
          await showDialog<bool>(
            context: context,
            builder: (dialog) {
              bool checked = false, localAcknowledged = false;
              return StatefulBuilder(
                builder:
                    (dialog, update) => AlertDialog(
                      title: Text(title),
                      content: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final line in terms)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: SelectableText(line),
                                ),
                              const Divider(),
                              Text(explanation),
                              if (purchase) ...[
                                const SizedBox(height: 12),
                                Text(
                                  localActivationNotice(capability),
                                  key: const Key(
                                    'commercial-local-activation-notice',
                                  ),
                                ),
                                CheckboxListTile(
                                  key: const Key(
                                    'commercial-confirm-local-ack',
                                  ),
                                  contentPadding: EdgeInsets.zero,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  value: localAcknowledged,
                                  onChanged:
                                      (value) => update(
                                        () => localAcknowledged = value == true,
                                      ),
                                  title: Text(
                                    t(
                                      'I understand payment does not activate extra employees on this computer.',
                                      'أفهم أن الدفع لا يفعّل موظفين إضافيين على هذا الكمبيوتر.',
                                    ),
                                  ),
                                ),
                              ],
                              CheckboxListTile(
                                key: const Key('commercial-confirm-ack'),
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: checked,
                                onChanged:
                                    (value) =>
                                        update(() => checked = value == true),
                                title: Text(
                                  t(
                                    'I reviewed this exact request and its terms.',
                                    'راجعت هذا الطلب نفسه وشروطه.',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialog, false),
                          child: Text(t('Back', 'رجوع')),
                        ),
                        FilledButton(
                          key: const Key('commercial-confirm-submit'),
                          onPressed:
                              checked && (!purchase || localAcknowledged)
                                  ? () => Navigator.pop(dialog, true)
                                  : null,
                          child: Text(t('Confirm', 'تأكيد')),
                        ),
                      ],
                    ),
              );
            },
          ) ==
          true;
    } finally {
      if (mounted && generation == stamp) setState(() => confirming = false);
    }
    if (!accepted || !current(j, stamp, session) || !sameTarget()) return;
    await run(action, success: success);
  }

  List<String> subscriptionTerms(CloudCommercialSubscription s) => [
    s.planName,
    '${money(s.price)} · ${period(s.billing)}',
    '${t('Organization', 'المؤسسة')}: ${s.organization}',
    '${t('Subscription', 'الاشتراك')}: ${s.subscription}',
    '${t('Installation', 'التثبيت')}: ${s.instance}',
  ];
  List<String> paymentTerms(CloudCommercialPayment p) => [
    p.planName,
    '${money(p.price)} · ${period(p.billing)}',
    '${t('Period', 'الفترة')}: ${date(p.coverageStart)} — ${date(p.coverageEnd)}',
    '${t('Organization', 'المؤسسة')}: ${p.organization}',
    '${t('Subscription', 'الاشتراك')}: ${p.subscription}',
    '${t('Payment request', 'طلب الدفع')}: ${p.order}',
    '${t('Installation', 'التثبيت')}: ${p.instance}',
  ];
  Future<void> prepare(CloudCommercialSubscription s) => confirm(
    purchase: true,
    title: t('Prepare payment request?', 'إعداد طلب الدفع؟'),
    terms: subscriptionTerms(s),
    explanation: t(
      'Creates one payment request under the current billing policy. Review its returned amount and coverage dates before opening Whish. No payment is collected by this step.',
      'ينشئ طلب دفع واحدًا وفق سياسة الفوترة الحالية. راجع المبلغ وفترة التغطية الواردين قبل فتح ويش. لا تُحصّل أي دفعة في هذه الخطوة.',
    ),
    sameTarget: () => identical(journey?.selectedSubscription, s),
    action: (j) async {
      await j.preparePayment(acknowledged: true);
      if (j.lastActionConfirmed) view = _View.payments;
    },
    success: t(
      'Payment request prepared. Review its amount and period before continuing to Whish.',
      'أُعدّ طلب الدفع. راجع المبلغ والفترة قبل المتابعة إلى ويش.',
    ),
  );
  Future<void> mutate(CloudCommercialSubscription s, String change) => confirm(
    title: '${operation(change)}?',
    terms: [
      ...subscriptionTerms(s),
      '${t('Current control revision', 'إصدار التغيير الحالي')}: ${s.revision}',
      if (change == 'cancel_at_period_end')
        '${t('Ends at', 'ينتهي في')}: ${date(s.coverageEnd)}',
    ],
    explanation: t(
      'Changes this online subscription only. It does not refund a payment, delete records or restrict the free offline POS.',
      'يغيّر هذا الاشتراك عبر الإنترنت فقط. لا يسترد دفعة ولا يحذف سجلات ولا يقيّد نقطة المبيع المجانية دون اتصال.',
    ),
    sameTarget: () => identical(journey?.selectedSubscription, s),
    action: (j) => j.mutateSubscription(change, acknowledged: true),
    success: t('Subscription change recorded.', 'سُجّل تغيير الاشتراك.'),
  );
  Future<void> checkout(CloudCommercialPayment p) => confirm(
    purchase: true,
    title: t('Request Whish payment link?', 'طلب رابط دفع ويش؟'),
    terms: paymentTerms(p),
    explanation: t(
      'Creates or retrieves a link for this exact payment request. You will choose separately whether to open Whish. A redirect or provider success does not establish verified settlement.',
      'ينشئ أو يسترجع رابطًا لطلب الدفع نفسه. ستختار فتح ويش في خطوة منفصلة. لا تثبت إعادة التوجيه أو حالة نجاح المزوّد تسوية موثّقة.',
    ),
    sameTarget: () => identical(journey?.selectedPayment, p),
    action: (j) => j.createCheckout(acknowledged: true),
    success: t(
      'Payment request checked. Continue to Whish only with the link below, then return to reconcile this same request.',
      'تم التحقق من طلب الدفع. تابع إلى ويش عبر الرابط أدناه فقط، ثم عُد لمطابقة حالة الطلب نفسه.',
    ),
  );
  Future<void> renew(CloudCommercialPayment p) => confirm(
    purchase: true,
    title: t('Prepare the next period?', 'إعداد الفترة التالية؟'),
    terms: paymentTerms(p),
    explanation: t(
      'Prepares a separate next-period request referencing this verified payment. Its exact amount and dates must be reviewed before checkout. No automatic charge or proration is applied.',
      'يُعدّ طلبًا منفصلًا للفترة التالية مرتبطًا بهذه الدفعة الموثّقة. يجب مراجعة مبلغه وتواريخه قبل الدفع. لا يُطبّق خصم تلقائي أو احتساب نسبي.',
    ),
    sameTarget: () => identical(journey?.selectedPayment, p),
    action: (j) => j.prepareRenewal(acknowledged: true),
    success: t(
      'Next-period request prepared. Review its retained price and dates.',
      'أُعدّ طلب الفترة التالية. راجع سعره وتواريخه المحفوظة.',
    ),
  );

  Widget recovery(CloudCommercialIntent intent) {
    final command = intent.command;
    final isCheckout = command['action'] == 'payment.checkout';
    final terms = <String>[
      '${t('Organization', 'المؤسسة')}: ${intent.target['organization'] ?? intent.scope.organization}',
      '${t('Product', 'المنتج')}: ${intent.target['product'] ?? intent.scope.product}',
      if (intent.target['subscription'] != null)
        '${t('Subscription', 'الاشتراك')}: ${intent.target['subscription']}',
      if (intent.target['order'] != null)
        '${t('Payment request', 'طلب الدفع')}: ${intent.target['order']}',
      if (command['previousOrder'] != null)
        '${t('Previous request', 'الطلب السابق')}: ${command['previousOrder']}',
      if (command['operation'] is String)
        operation(command['operation'] as String),
      if (command['expectedRevision'] != null)
        '${t('Expected revision', 'الإصدار المتوقع')}: ${command['expectedRevision']}',
    ];
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t('Unconfirmed saved request', 'طلب محفوظ غير مؤكد'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final line in terms)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SelectableText(line),
              ),
            note(
              t(
                'Its original identity is retained. A denied or unavailable retry does not prove the earlier request failed.',
                'تُحفظ هويته الأصلية. رفض المحاولة أو تعذّرها لا يثبت فشل الطلب السابق.',
              ),
              warning: true,
            ),
            action(
              'commercial-recover-${intent.id}',
              isCheckout
                  ? t(
                    'Review existing payment request',
                    'مراجعة طلب الدفع الموجود',
                  )
                  : t(
                    'Review and retry saved request',
                    'مراجعة الطلب المحفوظ وإعادته',
                  ),
              Icons.history,
              busy || journey?.canManage != true
                  ? null
                  : () => confirm(
                    title:
                        isCheckout
                            ? t(
                              'Review this existing request?',
                              'مراجعة هذا الطلب الموجود؟',
                            )
                            : t(
                              'Retry the exact saved request?',
                              'إعادة الطلب المحفوظ نفسه؟',
                            ),
                    terms: terms,
                    explanation:
                        isCheckout
                            ? t(
                              'Reads the exact saved order and reconciles it when available. An uncertain provider request will not be created again. No replacement payment is prepared.',
                              'يعرض طلب الدفع المحفوظ نفسه ويطابق حالته عند توفرها. لن يُنشأ طلب مزوّد غير مؤكد مرة أخرى. لن تُعدّ دفعة بديلة.',
                            )
                            : t(
                              'Uses the same saved key, revision and payment request. Current account permissions are checked again.',
                              'يستخدم المفتاح والإصدار وطلب الدفع المحفوظة نفسها. تُفحص صلاحيات الحساب الحالية مجددًا.',
                            ),
                    sameTarget:
                        () =>
                            journey?.recovery.any(
                              (entry) => identical(entry, intent),
                            ) ==
                            true,
                    action: (j) => j.retryIntent(intent, acknowledged: true),
                    recovery: true,
                    success: t(
                      'Saved request reviewed. Payment verification remains separate.',
                      'رُوجع الطلب المحفوظ. يبقى التحقق من الدفع منفصلًا.',
                    ),
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Widget subscriptions(CloudCommercialJourney j) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (j.subscriptions.isEmpty)
        CaveEmptyState(
          icon: Icons.subscriptions_outlined,
          title: t(
            'No subscription records on this page',
            'لا توجد سجلات اشتراك في هذه الصفحة',
          ),
          message: t(
            'Choose a plan above to request enrollment. An empty list does not establish that no older records exist.',
            'اختر خطة أعلاه لطلب الاشتراك. لا تثبت القائمة الفارغة عدم وجود سجلات أقدم.',
          ),
        ),
      for (final s in j.subscriptions)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(s.planName),
          subtitle: Text(
            '${money(s.price)} · ${period(s.billing)}\n${stale(s) ? t('Status needs refresh', 'تحتاج الحالة إلى تحديث') : status(s.state)}',
          ),
          isThreeLine: true,
          trailing: TextButton(
            key: Key('commercial-subscription-${s.subscription}'),
            onPressed:
                busy
                    ? null
                    : () => run((j) => j.loadSubscription(s.subscription)),
            child: Text(t('View', 'عرض')),
          ),
        ),
      if (j.subscriptionNext != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: action(
            'commercial-more-subscriptions',
            t('More subscriptions', 'اشتراكات أخرى'),
            Icons.expand_more,
            busy ? null : () => run((j) => j.loadMoreSubscriptions()),
          ),
        ),
      if (j.selectedSubscription case final s?) ...[
        const Divider(height: 28),
        Text(s.planName, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            CaveBadge(
              stale(s)
                  ? t('Status needs refresh', 'تحتاج الحالة إلى تحديث')
                  : status(s.state),
              kind:
                  s.state == 'active' && !stale(s)
                      ? CaveToneKind.success
                      : CaveToneKind.info,
            ),
            if (s.cancelAt != null && !s.cancellationDue)
              CaveBadge(
                t('Cancellation scheduled', 'الإلغاء مجدول'),
                kind: CaveToneKind.warning,
              ),
          ],
        ),
        row(
          t('Plan price', 'سعر الخطة'),
          '${money(s.price)} · ${period(s.billing)}',
        ),
        row(
          t('Current period', 'الفترة الحالية'),
          '${date(s.coverageStart)} — ${date(s.coverageEnd)}',
        ),
        if (s.cancelAt != null)
          row(t('Scheduled end', 'النهاية المجدولة'), date(s.cancelAt)),
        row(t('Payment verification', 'توثيق الدفع'), status(s.paymentState)),
        if (s.features.isNotEmpty)
          row(t('Plan features', 'ميزات الخطة'), s.features.join(' · ')),
        if (s.limits.isNotEmpty)
          row(
            t('Plan quantities', 'كميات الخطة'),
            s.limits.entries.map((e) => '${e.key}: ${e.value}').join(' · '),
          ),
        note(
          t(
            'The plan terms describe this subscription. Current paid access is checked online; your free local POS remains available.',
            'تصف شروط الخطة هذا الاشتراك. يُفحص الوصول المدفوع الحالي عبر الإنترنت؛ تبقى نقطة المبيع المحلية المجانية متاحة.',
          ),
        ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (j.canManage &&
                s.controlState == 'open' &&
                !s.cancellationDue &&
                s.cancelAt == null &&
                s.price.amount > 0)
              action(
                'commercial-prepare',
                t('Prepare payment request', 'إعداد طلب الدفع'),
                Icons.receipt_long_outlined,
                writable ? () => prepare(s) : null,
                primary: true,
              ),
            if (j.canManage && s.controlState != 'canceled')
              action(
                'commercial-cancel-now',
                operation('cancel_now'),
                Icons.cancel_outlined,
                writable ? () => mutate(s, 'cancel_now') : null,
              ),
            if (j.canManage &&
                s.state == 'active' &&
                s.controlState == 'open' &&
                !s.cancellationDue &&
                s.cancelAt == null)
              action(
                'commercial-cancel-end',
                operation('cancel_at_period_end'),
                Icons.event_busy_outlined,
                writable ? () => mutate(s, 'cancel_at_period_end') : null,
              ),
            if (j.canManage &&
                s.controlState == 'open' &&
                s.cancelAt != null &&
                !s.cancellationDue)
              action(
                'commercial-keep-active',
                operation('keep_active'),
                Icons.event_available_outlined,
                writable ? () => mutate(s, 'keep_active') : null,
              ),
          ],
        ),
      ],
    ],
  );

  Widget payments(CloudCommercialJourney j) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (j.payments.isEmpty)
        CaveEmptyState(
          icon: Icons.receipt_long_outlined,
          title: t(
            'No payment requests on this page',
            'لا توجد طلبات دفع في هذه الصفحة',
          ),
          message: t(
            'Open an enrolled subscription to prepare its payment request. Older payments may be outside this indexed history.',
            'افتح اشتراكًا مسجلًا لإعداد طلب دفعه. قد تكون الدفعات الأقدم خارج هذا السجل المفهرس.',
          ),
        ),
      for (final p in j.payments)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('${p.planName} · ${money(p.price)}'),
          subtitle: Text(
            '${status(p.paymentState)}\n${date(p.coverageStart)} — ${date(p.coverageEnd)}',
          ),
          isThreeLine: true,
          trailing: TextButton(
            key: Key('commercial-payment-${p.order}'),
            onPressed: busy ? null : () => run((j) => j.loadPayment(p.order)),
            child: Text(t('View', 'عرض')),
          ),
        ),
      if (j.paymentNext != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: action(
            'commercial-more-payments',
            t('More payment requests', 'طلبات دفع أخرى'),
            Icons.expand_more,
            busy ? null : () => run((j) => j.loadMorePayments()),
          ),
        ),
      if (j.selectedPayment case final p?) ...[
        const Divider(height: 28),
        Text(p.planName, style: Theme.of(context).textTheme.titleMedium),
        if (p.providerEnvironment == 'sandbox')
          note(
            t(
              'Sandbox request. This does not establish a real payment.',
              'طلب تجريبي. لا يثبت إجراء دفعة حقيقية.',
            ),
            warning: true,
          ),
        row(
          t('Amount requested', 'المبلغ المطلوب'),
          '${money(p.price)} · ${period(p.billing)}',
        ),
        row(t('Period starts', 'بداية الفترة'), date(p.coverageStart)),
        row(t('Period ends', 'نهاية الفترة'), date(p.coverageEnd)),
        row(
          t('Payment link can be requested until', 'يمكن طلب رابط الدفع حتى'),
          date(p.checkoutExpiresAt),
        ),
        row(t('Payment verification', 'توثيق الدفع'), status(p.paymentState)),
        row(t('Whish status', 'حالة ويش'), provider(p.providerStatus)),
        if (['unknown', 'dispatch_claimed'].contains(p.creation))
          note(
            t(
              'A provider request may already exist. Review this same request; do not create a replacement payment.',
              'قد يوجد طلب لدى مزوّد الدفع. راجع الطلب نفسه؛ لا تُنشئ دفعة بديلة.',
            ),
            warning: true,
          ),
        if (p.providerStatus == 'success' && !p.paymentVerified)
          note(
            t(
              'Whish reported success, but verified settlement is still unconfirmed. This does not activate paid access.',
              'أبلغت ويش عن النجاح، لكن التسوية الموثّقة لم تتأكد بعد. لا يفعّل هذا وصولًا مدفوعًا.',
            ),
            warning: true,
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(t('Payment references', 'مراجع الدفع')),
          children: [
            row(t('Invoice', 'الفاتورة'), p.invoice),
            row(t('Payment request', 'طلب الدفع'), p.order),
            row(t('Subscription', 'الاشتراك'), p.subscription),
            if (p.previousOrder != null)
              row(t('Previous request', 'الطلب السابق'), p.previousOrder!),
          ],
        ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (j.canManage && p.canCheckout)
              action(
                'commercial-checkout',
                t('Get Whish payment link', 'الحصول على رابط دفع ويش'),
                Icons.open_in_new,
                writable ? () => checkout(p) : null,
                primary: true,
              ),
            action(
              'commercial-payment-status',
              t('Refresh payment status', 'تحديث حالة الدفع'),
              Icons.refresh,
              busy ? null : () => run((j) => j.checkStatus()),
            ),
            if (j.canManage && p.canReconcile)
              action(
                'commercial-reconcile',
                t('Reconcile with Whish', 'مطابقة الحالة مع ويش'),
                Icons.sync,
                writable
                    ? () => run(
                      (j) => j.reconcilePayment(),
                      success: t(
                        'Payment status refreshed. Verified settlement remains separate from provider status.',
                        'حُدّثت حالة الدفع. تبقى التسوية الموثّقة منفصلة عن حالة المزوّد.',
                      ),
                    )
                    : null,
              ),
            if (j.canManage && p.paymentVerified && p.paymentState == 'settled')
              action(
                'commercial-renew',
                t('Prepare next period', 'إعداد الفترة التالية'),
                Icons.event_repeat,
                writable ? () => renew(p) : null,
              ),
          ],
        ),
        if (j.lastCheckout case final checkout?)
          if (j.canManage &&
              checkout.order == p.order &&
              checkout.checkoutUrl != null &&
              !checkout.paymentVerified &&
              !['success', 'failed'].contains(checkout.status))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t(
                      'Complete payment on Whish, then return here to reconcile this request.',
                      'أكمل الدفع على ويش، ثم عُد لمطابقة حالة هذا الطلب.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (widget.openCheckout != null)
                    action(
                      'commercial-open-whish',
                      t('Continue to Whish', 'المتابعة إلى ويش'),
                      Icons.open_in_new,
                      busy
                          ? null
                          : () => openWhish(checkout.checkoutUrl!, p.order),
                      primary: true,
                    )
                  else
                    SelectableText(checkout.checkoutUrl!.toString()),
                ],
              ),
            ),
      ],
    ],
  );

  Future<void> openWhish(Uri url, String order) async {
    final j = journey, open = widget.openCheckout;
    if (j == null ||
        open == null ||
        busy ||
        !showing ||
        snapshotsStale ||
        j.selectedPayment?.order != order ||
        j.lastCheckout?.order != order ||
        j.lastCheckout?.checkoutUrl != url) {
      return;
    }
    final stamp = generation, session = j.sessionGeneration;
    setState(() => working = true);
    bool opened = false;
    try {
      opened = await open(url);
    } catch (_) {}
    if (!current(j, stamp, session)) return;
    setState(() {
      working = false;
      feedbackFailed = !opened;
      feedback =
          opened
              ? t(
                'Whish opened. Return here to reconcile this same request after payment.',
                'فُتحت ويش. عُد لمطابقة حالة الطلب نفسه بعد الدفع.',
              )
              : t(
                'Whish could not be opened. The existing request is retained; try opening the same link again.',
                'تعذّر فتح ويش. يُحفظ الطلب الموجود؛ حاول فتح الرابط نفسه مجددًا.',
              );
    });
  }

  Widget history(CloudCommercialJourney j) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (j.selectedSubscription == null)
        Text(
          t(
            'Open a subscription to review its changes.',
            'افتح اشتراكًا لمراجعة تغييراته.',
          ),
        ),
      if (j.selectedSubscription != null && j.history.isEmpty)
        Text(
          t(
            'No recorded changes for this subscription.',
            'لا توجد تغييرات مسجلة لهذا الاشتراك.',
          ),
        ),
      for (final event in j.history)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.history),
          title: Text(operation(event['operation'] as String? ?? '')),
          subtitle: Text(
            '${event['at'] is int ? date(DateTime.fromMillisecondsSinceEpoch(event['at'] as int, isUtc: true)) : t('Time unavailable', 'الوقت غير متاح')}\n${t('Revision', 'الإصدار')}: ${(event['next'] as Map?)?['revision'] ?? '—'}',
          ),
        ),
      if (j.historyNext != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: action(
            'commercial-more-history',
            t('More changes', 'تغييرات أخرى'),
            Icons.expand_more,
            busy ? null : () => run((j) => j.loadMoreHistory()),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    scheduleExpiry();
    final j = journey;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.cloud_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    t('Subscription & payments', 'الاشتراك والمدفوعات'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Free offline POS stays available without an account, internet or subscription.',
                'تبقى نقطة المبيع المجانية دون اتصال متاحة من دون حساب أو إنترنت أو اشتراك.',
              ),
            ),
            if (!connected) ...[
              const SizedBox(height: 12),
              Text(
                t(
                  'Connect Cave Accounts and choose an organization above to manage optional online services.',
                  'اربط حسابات كهف واختر مؤسسة أعلاه لإدارة الخدمات الاختيارية عبر الإنترنت.',
                ),
              ),
            ] else ...[
              if (widget.organizationName?.isNotEmpty == true)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(widget.organizationName!),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: action(
                  'commercial-refresh',
                  showing
                      ? t(
                        'Refresh subscriptions & payments',
                        'تحديث الاشتراكات والمدفوعات',
                      )
                      : t(
                        'Load subscriptions & payments',
                        'عرض الاشتراكات والمدفوعات',
                      ),
                  Icons.refresh,
                  busy ? null : () => run((j) => j.refresh()),
                ),
              ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: LinearProgressIndicator(),
                ),
              if (feedback != null)
                Semantics(
                  liveRegion: true,
                  child: note(
                    feedback!,
                    warning: feedbackFailed || j!.uncertain,
                  ),
                ),
              if (showing) ...[
                if (snapshotsStale)
                  note(
                    t(
                      'The online status is out of date. Refresh before relying on current subscription status or making another change. Free offline use remains available.',
                      'الحالة عبر الإنترنت قديمة. حدّث قبل الاعتماد على حالة الاشتراك الحالية أو إجراء تغيير آخر. يبقى الاستخدام المجاني دون اتصال متاحًا.',
                    ),
                    warning: true,
                  ),
                if (!j!.canManage)
                  note(
                    t(
                      'Your current membership allows viewing. An owner or billing member manages payments and subscription changes.',
                      'تسمح عضويتك الحالية بالعرض. يدير المالك أو عضو الفوترة المدفوعات وتغييرات الاشتراك.',
                    ),
                    warning: true,
                  ),
                for (final intent in j.recovery) recovery(intent),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in _View.values)
                      ChoiceChip(
                        key: Key('commercial-tab-${item.name}'),
                        label: Text(switch (item) {
                          _View.subscriptions => t(
                            'Subscriptions',
                            'الاشتراكات',
                          ),
                          _View.payments => t('Payments', 'المدفوعات'),
                          _View.history => t('Change history', 'سجل التغييرات'),
                        }),
                        selected: item == view,
                        onSelected:
                            busy ? null : (_) => setState(() => view = item),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                switch (view) {
                  _View.subscriptions => subscriptions(j),
                  _View.payments => payments(j),
                  _View.history => history(j),
                },
              ],
            ],
          ],
        ),
      ),
    );
  }
}
