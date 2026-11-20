import '../../../core/services/cloud_paid_management_models.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/cloud_commercial_journey.dart';
import '../../../core/services/cloud_paid_authority.dart';
import '../../../core/services/cloud_paid_delivery.dart';
import '../../../core/services/cloud_paid_lease_v3.dart';

Future<int> countActiveLocalEmployees(AuthService auth) async {
  final users = await auth.listUsers();
  final owner = await auth.mainOwner();
  return users.where((user) => user.isActive && user.id != owner?.id).length;
}

String _text(BuildContext context, String en, String ar) =>
    Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
String _date(BuildContext context, int? milliseconds) {
  if (milliseconds == null) return _text(context, 'Not available', 'غير متاح');
  if (milliseconds.abs() > 8640000000000000) {
    return _text(context, 'Date cannot be displayed', 'لا يمكن عرض التاريخ');
  }
  try {
    return '${DateFormat('d MMM y, HH:mm', Localizations.localeOf(context).languageCode).format(DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true))} UTC';
  } catch (_) {
    return _text(context, 'Date cannot be displayed', 'لا يمكن عرض التاريخ');
  }
}

String _money(CloudCommercialPrice price) {
  final digits = price.amount.toString().padLeft(price.exponent + 1, '0');
  final split = digits.length - price.exponent;
  final whole = price.exponent == 0 ? digits : digits.substring(0, split);
  final grouped = whole.replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
    (match) => '${match[1]},',
  );
  return '$grouped${price.exponent == 0 ? '' : '.${digits.substring(split)}'} ${price.currency}';
}

/// Readable local benefits. Actions independently check the signed authority.
class CloudEmployeeAllowanceSummary extends StatelessWidget {
  const CloudEmployeeAllowanceSummary({
    super.key,
    required this.status,
    this.used,
    this.stale = false,
  });
  final CloudPaidStatus status;
  final int? used;
  final bool stale;
  @override
  Widget build(BuildContext context) {
    String t(String en, String ar) => _text(context, en, ar);
    final active = status.state == CloudPaidAccessState.active && !stale;
    final title =
        stale
            ? t('Check employee allowance', 'تحقّق من عدد الموظفين المسموح')
            : switch (status.state) {
              CloudPaidAccessState.active => t(
                'Employee allowance active',
                'عدد الموظفين المسموح به نشط',
              ),
              CloudPaidAccessState.expired => t(
                'Additional employee allowance expired',
                'انتهت صلاحية العدد الإضافي للموظفين',
              ),
              CloudPaidAccessState.refreshRequired => t(
                'Check additional employee allowance online',
                'تحقّق من العدد الإضافي للموظفين عبر الإنترنت',
              ),
              CloudPaidAccessState.revoked => t(
                'Additional employee allowance revoked',
                'أُلغيت صلاحية العدد الإضافي للموظفين',
              ),
              CloudPaidAccessState.paused => t(
                'Additional employee allowance paused',
                'العدد الإضافي للموظفين متوقف مؤقتاً',
              ),
              CloudPaidAccessState.unsupported => t(
                'Additional employee activation unavailable',
                'تفعيل الموظفين الإضافيين غير متاح',
              ),
              CloudPaidAccessState.disabled => t(
                'Free local employee allowance',
                'عدد الموظفين المحلي المجاني',
              ),
              CloudPaidAccessState.undelivered => t(
                'Additional employee allowance not activated',
                'لم يُفعّل العدد الإضافي للموظفين',
              ),
              CloudPaidAccessState.unavailable => t(
                'Employee allowance could not be checked',
                'تعذّر التحقق من العدد المسموح للموظفين',
              ),
            };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          key: const Key('paid-access-status'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          active
              ? t(
                '${used ?? '—'} / ${status.effectiveTotal} active employees',
                'الموظفون النشطون: ${used ?? '—'} من ${status.effectiveTotal}',
              )
              : t(
                '${used ?? '—'} active employees · 1 permanent free employee',
                '${used ?? '—'} موظفين نشطين · موظف مجاني دائم واحد',
              ),
          key: const Key('paid-access-allowance'),
        ),
        Text(
          t(
            'This allowance controls adding or reactivating extra employees. Existing active staff can continue local work; staff records are retained. The primary local owner is separate, and the allowance is a total, not extra seats.',
            'هذا العدد يحدد إضافة الموظفين الإضافيين أو إعادة تفعيلهم. يستطيع الموظفون النشطون الحاليون متابعة العمل المحلي، وتبقى سجلات الموظفين محفوظة. المالك المحلي الأساسي منفصل، والعدد إجمالي وليس مقاعد إضافية.',
          ),
        ),
        if (active) ...[
          if (status.fullOffline)
            Text(
              t(
                'Lifetime analytics is available offline until this computer’s access expires.',
                'تتوفر التحليلات الشاملة دون اتصال حتى تنتهي صلاحية هذا الكمبيوتر.',
              ),
              key: const Key('paid-full-offline-benefits'),
            ),
          Text(
            t(
              'Online refresh due by: ${_date(context, status.expiresAt)}',
              'موعد التجديد عبر الإنترنت: ${_date(context, status.expiresAt)}',
            ),
          ),
          Text(
            t(
              'Offline access ends: ${_date(context, status.offlineUntil)}',
              'نهاية الصلاحية دون اتصال: ${_date(context, status.offlineUntil)}',
            ),
          ),
          if (status.refreshDue)
            Text(
              t(
                'Refresh this computer’s access online soon.',
                'جدّد صلاحية هذا الكمبيوتر عبر الإنترنت قريباً.',
              ),
            ),
        ],
        if (stale)
          Text(
            t(
              'Check again to see the current allowance. Saving an employee always checks access independently.',
              'تحقّق مجدداً لمعرفة العدد الحالي. تُراجع الصلاحية بشكل مستقل عند حفظ أي موظف.',
            ),
          ),
        if (status.state == CloudPaidAccessState.refreshRequired)
          Text(
            t(
              'Reconnect this computer to check access after a restart or time change. Free work remains available.',
              'أعد اتصال هذا الكمبيوتر للتحقق من الصلاحية بعد إعادة التشغيل أو تغيير الوقت. يبقى العمل المجاني متاحاً.',
            ),
          ),
      ],
    );
  }
}

/// Explicit delivery only. Billing snapshots are never accepted as local rights.
class CloudPaidBenefitsCard extends StatefulWidget {
  const CloudPaidBenefitsCard({
    super.key,
    required this.authority,
    this.delivery,
    this.journey,
    this.sessionGeneration,
    this.organizationName,
    this.employeeCount,
    this.localContextCurrent,
    this.localContextKey,
  });
  final CloudPaidAuthority authority;
  final CloudPaidDelivery? delivery;
  final CloudCommercialJourney? journey;
  final Object? sessionGeneration;
  final String? organizationName;
  final Future<int> Function()? employeeCount;
  final bool Function()? localContextCurrent;
  final Object? localContextKey;
  @override
  State<CloudPaidBenefitsCard> createState() => _CloudPaidBenefitsCardState();
}

class _CloudPaidBenefitsCardState extends State<CloudPaidBenefitsCard> {
  CloudPaidStatus? status;
  CloudPaidDeliveryStatus local = const CloudPaidDeliveryStatus();
  CloudPaidRemoteDeviceStatus? remote;
  CloudPaidEligibility? eligibility;
  int? used;
  String? selectedOrder, feedback;
  bool working = false, confirming = false, failed = false, stale = true;
  int generation = 0;
  Timer? expiry;
  final requestKeys = <String, String>{};
  String t(String en, String ar) => _text(context, en, ar);
  CloudCommercialJourney? get journey => widget.journey;
  bool get connected =>
      journey?.connected == true &&
      (widget.sessionGeneration == null ||
          journey!.sessionGeneration == widget.sessionGeneration);
  bool get localCurrent {
    try {
      return widget.localContextCurrent?.call() == true;
    } catch (_) {
      return false;
    }
  }

  bool get writable =>
      widget.authority.enabled &&
      status != null &&
      !{
        CloudPaidAccessState.disabled,
        CloudPaidAccessState.unsupported,
        CloudPaidAccessState.unavailable,
      }.contains(status!.state) &&
      connected &&
      localCurrent &&
      !working &&
      !confirming &&
      journey?.busy != true &&
      !local.unavailable &&
      !local.heldForAnotherActor;
  bool current(int stamp, CloudCommercialJourney j, Object? session) =>
      mounted &&
      stamp == generation &&
      identical(j, journey) &&
      connected &&
      j.sessionGeneration == session &&
      localCurrent;
  CloudPaidScope? get nativeScope =>
      connected && journey!.scope.targetBinding != null
          ? CloudPaidScope(
            targetBinding: journey!.scope.targetBinding!,
            organization: journey!.scope.organization,
            product: journey!.scope.product,
            instance: journey!.scope.instance,
          )
          : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        reload();
      }
    });
  }

  @override
  void didUpdateWidget(covariant CloudPaidBenefitsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.authority, widget.authority) ||
        !identical(oldWidget.delivery, widget.delivery) ||
        !identical(oldWidget.journey, widget.journey) ||
        oldWidget.sessionGeneration != widget.sessionGeneration ||
        !identical(oldWidget.localContextKey, widget.localContextKey)) {
      generation++;
      expiry?.cancel();
      status = null;
      local = const CloudPaidDeliveryStatus();
      remote = null;
      eligibility = null;
      selectedOrder = null;
      feedback = null;
      stale = true;
      working = false;
      confirming = false;
      requestKeys.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          reload();
        }
      });
    }
  }

  @override
  void dispose() {
    generation++;
    expiry?.cancel();
    super.dispose();
  }

  void scheduleExpiry(CloudPaidStatus value) {
    expiry?.cancel();
    if (value.state != CloudPaidAccessState.active ||
        value.validForMs == null ||
        value.validForMs! <= 0) {
      return;
    }
    expiry = Timer(
      Duration(milliseconds: math.min(value.validForMs!, 300000)),
      () {
        if (mounted) {
          setState(() => stale = true);
        }
      },
    );
  }

  Future<void> reload({bool online = false}) async {
    if (working || confirming) {
      return;
    }
    final stamp = ++generation, j = journey, session = j?.sessionGeneration;
    setState(() {
      working = true;
      failed = false;
      stale = true;
      eligibility = null;
    });
    try {
      final value = await widget.authority
          .inspect(scope: nativeScope)
          .timeout(const Duration(seconds: 5));
      final count = await widget.employeeCount?.call().timeout(
        const Duration(seconds: 5),
      );
      var snapshot = const CloudPaidDeliveryStatus();
      CloudPaidRemoteDeviceStatus? server;
      if (widget.authority.enabled &&
          connected &&
          j != null &&
          widget.delivery != null) {
        snapshot = await widget.delivery!
            .inspect(j.scope)
            .timeout(const Duration(seconds: 5));
        if (online && current(stamp, j, session)) {
          server = await widget.delivery!.status(
            j.scope,
            isCurrent: () => current(stamp, j, session),
          );
        }
      }
      if (!mounted ||
          stamp != generation ||
          !identical(j, journey) ||
          (j != null && j.sessionGeneration != session)) {
        return;
      }
      setState(() {
        status = value;
        used = count;
        local = snapshot;
        if (online) {
          remote = server;
        }
        stale =
            value.state == CloudPaidAccessState.active &&
            (value.validForMs == null || value.validForMs! <= 0);
      });
      scheduleExpiry(value);
    } catch (_) {
      if (mounted && stamp == generation) {
        setState(() => failed = true);
      }
    } finally {
      if (mounted && stamp == generation) {
        setState(() => working = false);
      }
    }
  }

  String request(String operation, String? order, int revision) =>
      requestKeys.putIfAbsent(
        '${nativeScope?.key}:$operation:$order:$revision',
        () => const Uuid().v4(),
      );
  Future<bool> approve(
    String title,
    List<Widget> details,
    int stamp,
    CloudCommercialJourney j,
    Object? session,
  ) async {
    confirming = true;
    final accepted = await showDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.organizationName ?? j.scope.organization),
                  Text(
                    t(
                      'Computer: ${j.scope.instance}',
                      'الكمبيوتر: ${j.scope.instance}',
                    ),
                  ),
                  const SizedBox(height: 12),
                  ...details,
                  const SizedBox(height: 12),
                  Text(
                    t(
                      'No plan is purchased or charged. Free offline work is unchanged.',
                      'لن تُشترى أي خطة ولن يُخصم أي مبلغ. يبقى العمل المجاني دون اتصال كما هو.',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(t('Cancel', 'إلغاء')),
              ),
              FilledButton(
                key: const Key('paid-access-confirm'),
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(t('Confirm', 'تأكيد')),
              ),
            ],
          ),
    );
    confirming = false;
    return accepted == true && current(stamp, j, session);
  }

  Future<void> perform(
    String title,
    List<Widget> details,
    Future<bool> Function(CloudCommercialJourney, bool Function()) action,
    String confirmed,
  ) async {
    final j = journey;
    if (!writable || j == null || widget.delivery == null) {
      return;
    }
    final stamp = generation, session = j.sessionGeneration;
    if (!await approve(title, details, stamp, j, session)) {
      return;
    }
    if (!current(stamp, j, session)) {
      return;
    }
    setState(() {
      working = true;
      feedback = null;
      failed = false;
    });
    var accepted = false;
    try {
      accepted = await action(
        j,
        () => current(stamp, j, session),
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      accepted = false;
    }
    if (!current(stamp, j, session)) {
      return;
    }
    setState(() {
      working = false;
      feedback =
          accepted
              ? confirmed
              : t(
                'The result is not confirmed. Check access and review the saved request before retrying.',
                'النتيجة غير مؤكدة. تحقّق من الصلاحية وراجع الطلب المحفوظ قبل إعادة المحاولة.',
              );
    });
    await reload(online: true);
  }

  Future<void> enroll() => perform(
    t('Register this computer?', 'تسجيل هذا الكمبيوتر؟'),
    [
      Text(
        t(
          'Register this computer for employee access in this organization. This step does not activate extra employees.',
          'سجّل هذا الكمبيوتر لصلاحية الموظفين في هذه المؤسسة. هذه الخطوة لا تفعّل موظفين إضافيين.',
        ),
      ),
    ],
    (j, current) async =>
        await widget.delivery!.enroll(
          j.scope,
          request: request('license.enroll', null, 0),
          isCurrent: current,
        ) !=
        null,
    t(
      'Computer registered. Review a settled employee plan to prepare access.',
      'تم تسجيل الكمبيوتر. راجع خطة موظفين مسددة لإعداد الصلاحية.',
    ),
  );

  bool eligible(CloudCommercialPayment p) {
    final now = journey!.now();
    return p.paymentState == 'settled' &&
        p.paymentVerified &&
        p.settlementQualified &&
        !now.isBefore(p.coverageStart) &&
        now.isBefore(p.coverageEnd);
  }

  String eligibilityMessage(CloudPaidEligibility value) => switch (value
      .reason) {
    'new_paid_period' => t(
      'This paid period is eligible for a new allowance request.',
      'هذه الفترة المسددة مؤهلة لطلب عدد موظفين جديد.',
    ),
    'refresh_ready' => t(
      'A refreshed allowance can be requested for this paid period.',
      'يمكن طلب تجديد العدد المسموح لهذه الفترة المسددة.',
    ),
    'refresh_not_due' => t(
      'A refresh is not due yet. Check again from ${_date(context, value.refreshAt)}. You may activate the existing request separately.',
      'لم يحن موعد التجديد بعد. تحقّق مجدداً بدءاً من ${_date(context, value.refreshAt)}. يمكنك تفعيل الطلب الموجود بشكل منفصل.',
    ),
    'device_not_registered' => t(
      'Register this computer for this installation first.',
      'سجّل هذا الكمبيوتر لهذا التثبيت أولاً.',
    ),
    'device_revoked' => t(
      'This computer’s registration was revoked. Its key cannot be reset here.',
      'أُلغي تسجيل هذا الكمبيوتر. لا يمكن إعادة تعيين مفتاحه هنا.',
    ),
    'device_slots_unavailable' => t(
      'No device slot is available. Review registered computers before enrolling a replacement.',
      'لا يوجد مكان متاح لجهاز آخر. راجع أجهزة الكمبيوتر المسجّلة قبل تسجيل بديل.',
    ),
    'payment_unavailable' => t(
      'This payment cannot currently provide an allowance. Review its settled period.',
      'لا يمكن لهذا الدفع توفير عدد موظفين حالياً. راجع فترته المسددة.',
    ),
    'unsupported_plan' => t(
      'This plan does not provide a supported employee allowance.',
      'هذه الخطة لا توفر عدداً مدعوماً للموظفين.',
    ),
    'coverage_superseded' => t(
      'A newer paid period is already associated with this computer. Review that period.',
      'توجد فترة مسددة أحدث مرتبطة بهذا الكمبيوتر. راجع تلك الفترة.',
    ),
    _ => t(
      'The allowance could not be checked. Keep any saved request and review it before retrying.',
      'تعذّر التحقق من العدد المسموح. احتفظ بأي طلب محفوظ وراجعه قبل إعادة المحاولة.',
    ),
  };
  Future<void> checkEligibility() async {
    final j = journey, id = selectedOrder;
    if (!writable ||
        j == null ||
        id == null ||
        widget.delivery == null ||
        local.pendingIntent != null) {
      return;
    }
    final stamp = generation, session = j.sessionGeneration;
    setState(() {
      working = true;
      failed = false;
      eligibility = null;
    });
    CloudPaidEligibility? value;
    try {
      value = await widget.delivery!
          .eligibility(
            j.scope,
            order: id,
            isCurrent: () => current(stamp, j, session),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
    if (!mounted || !current(stamp, j, session) || selectedOrder != id) return;
    setState(() {
      working = false;
      eligibility = value;
      failed = value == null;
    });
  }

  CloudPaidResolution? get recordedResolution {
    try {
      final receipt = local.receipt,
          raw = receipt?['resolution'],
          saved = receipt?['intent'];
      if (raw == null ||
          saved is! Map ||
          saved['actor'] is! String ||
          nativeScope == null) {
        return null;
      }
      final intent = Map<String, Object?>.from(saved)..remove('actor');
      return CloudPaidResolution.parse(
        raw,
        scope: nativeScope!,
        actor: saved['actor'] as String,
        intent: intent,
      );
    } catch (_) {
      return null;
    }
  }

  List<Widget> savedRequestDetails(Map<String, Object?> intent) => [
    Text(
      t(
        'Original request: ${intent['request']}',
        'الطلب الأصلي: ${intent['request']}',
      ),
    ),
    if (intent['order'] != null)
      Text(
        t(
          'Payment request: ${intent['order']}',
          'طلب الدفع: ${intent['order']}',
        ),
      ),
    Text(
      t(
        'Reviewed revision: ${intent['expectedRevision']}',
        'الإصدار الذي تمت مراجعته: ${intent['expectedRevision']}',
      ),
    ),
  ];
  bool get canRecoverSaved {
    if (!writable || widget.delivery == null) return false;
    final operation = local.pendingIntent?['operation'],
        role = journey?.scope.role;
    return operation == 'license.enroll'
        ? {'owner', 'billing'}.contains(role)
        : {'license.issue', 'license.refresh'}.contains(operation) &&
            widget.delivery!.trust.policy.consumerRoles.contains(role);
  }

  Future<void> resolveSaved() async {
    final intent = local.pendingIntent;
    if (intent == null || !canRecoverSaved) return;
    await perform(
      t('Resolve this exact saved request?', 'حسم هذا الطلب المحفوظ نفسه؟'),
      [
        Text(
          t(
            'The server will confirm its committed result or permanently close this exact request before any later commit. This does not cancel a payment, erase a device key or start a replacement request.',
            'سيؤكد الخادم نتيجته المسجلة أو يغلق هذا الطلب نفسه نهائياً قبل أي تنفيذ لاحق. لا يلغي ذلك دفعة ولا يمحو مفتاح جهاز ولا يبدأ طلباً بديلاً.',
          ),
        ),
        ...savedRequestDetails(intent),
      ],
      (j, current) async {
        final result = await widget.delivery!.resolveSaved(
          j.scope,
          acknowledged: true,
          isCurrent: current,
        );
        if (result == null) return false;
        if (result.status == CloudPaidResolutionStatus.closedWithoutCommit) {
          // The exact terminal resolution is already durable in native CAS.
          // Forget only this ephemeral UUID cache entry; no custody or journal
          // is deleted and no subsequent request is started automatically.
          requestKeys.remove(
            '${nativeScope?.key}:${intent['operation']}:${intent['order']}:${intent['expectedRevision']}',
          );
        }
        return true;
      },
      t(
        'The exact saved request was resolved. Review its recorded outcome.',
        'تم حسم الطلب المحفوظ نفسه. راجع نتيجته المسجلة.',
      ),
    );
  }

  Future<void> prepare(bool refresh) async {
    final j = journey, id = selectedOrder;
    if (!writable ||
        j == null ||
        id == null ||
        !j.payments.any(
          (payment) => payment.order == id && eligible(payment),
        ) ||
        local.pendingIntent != null ||
        eligibility?.order != id ||
        eligibility?.decision !=
            (refresh
                ? CloudPaidEligibilityDecision.refresh
                : CloudPaidEligibilityDecision.issue) ||
        widget.delivery == null) {
      return;
    }
    final stamp = generation, session = j.sessionGeneration;
    setState(() {
      working = true;
      failed = false;
    });
    late final CloudCommercialPayment payment;
    late final CloudCommercialSubscription subscription;
    CloudPaidEligibility? head;
    try {
      payment = CloudCommercialPayment.parse(
        await j.gateway
            .command(j.scope, {
              'action': 'payment.detail',
              'order': id,
            }, isCurrent: () => current(stamp, j, session))
            .timeout(const Duration(seconds: 10)),
        j.scope,
      );
      subscription = CloudCommercialSubscription.parse(
        await j.gateway
            .command(j.scope, {
              'action': 'subscription.detail',
              'subscription': payment.subscription,
            }, isCurrent: () => current(stamp, j, session))
            .timeout(const Duration(seconds: 10)),
        j.scope,
        j.now(),
      );
      head = await widget.delivery!.eligibility(
        j.scope,
        order: id,
        isCurrent: () => current(stamp, j, session),
      );
      if (!eligible(payment) ||
          subscription.paymentOrder != payment.order ||
          subscription.planId != payment.planId ||
          subscription.billing != payment.billing ||
          subscription.price.amount != payment.price.amount ||
          subscription.price.currency != payment.price.currency ||
          subscription.price.exponent != payment.price.exponent ||
          subscription.coverageStart != payment.coverageStart ||
          subscription.coverageEnd != payment.coverageEnd ||
          subscription.state != 'active' ||
          !supportsCloudPaidFeatures(subscription.features) ||
          subscription.limits.keys.toSet().difference({
            'cashiers',
          }).isNotEmpty ||
          !subscription.limits.containsKey('cashiers') ||
          head?.decision !=
              (refresh
                  ? CloudPaidEligibilityDecision.refresh
                  : CloudPaidEligibilityDecision.issue)) {
        throw const FormatException('Employee plan unavailable');
      }
    } catch (_) {
      if (current(stamp, j, session)) {
        setState(() {
          working = false;
          failed = true;
          feedback = t(
            'This payment cannot currently activate an employee allowance. Check its settled period, supported employee plan and computer registration.',
            'لا يمكن لهذا الدفع تفعيل عدد الموظفين حالياً. تحقّق من الفترة المسددة وخطة الموظفين المدعومة وتسجيل الكمبيوتر.',
          );
        });
      }
      return;
    }
    if (!mounted || !current(stamp, j, session)) {
      return;
    }
    setState(() {
      working = false;
      eligibility = head;
    });
    final revision = head!.revision,
        cap = math.max(1, subscription.limits['cashiers']!);
    await perform(
      refresh
          ? t('Refresh employee allowance?', 'تجديد صلاحية الموظفين؟')
          : t('Prepare employee access?', 'إعداد صلاحية الموظفين؟'),
      [
        Text(payment.planName),
        if (subscription.features.contains(cloudFullOfflineCapability))
          Text(
            t(
              'Includes lifetime analytics with active offline access.',
              'تتضمن التحليلات الشاملة خلال فترة صلاحية العمل دون اتصال.',
            ),
          ),
        Text(_money(payment.price)),
        Text(
          t('Payment request: ${payment.order}', 'طلب الدفع: ${payment.order}'),
        ),
        Text(
          t(
            'Paid period: ${_date(context, payment.coverageStart.millisecondsSinceEpoch)} – ${_date(context, payment.coverageEnd.millisecondsSinceEpoch)}',
            'الفترة المسددة: ${_date(context, payment.coverageStart.millisecondsSinceEpoch)} – ${_date(context, payment.coverageEnd.millisecondsSinceEpoch)}',
          ),
        ),
        Text(
          t(
            '$cap total employees; the primary owner is separate. At least one employee always remains free.',
            'عدد الموظفين الإجمالي $cap؛ المالك الأساسي منفصل. يبقى موظف واحد على الأقل مجانياً دائماً.',
          ),
        ),
      ],
      (j, current) async =>
          await widget.delivery!.issue(
            j.scope,
            request: request(
              refresh ? 'license.refresh' : 'license.issue',
              payment.order,
              revision,
            ),
            order: payment.order,
            expectedRevision: revision,
            refresh: refresh,
            isCurrent: current,
          ) !=
          null,
      t(
        'Access request recorded. Install it to check and use this computer’s allowance.',
        'تم تسجيل طلب الصلاحية. ثبّته للتحقق من العدد المتاح لهذا الكمبيوتر واستخدامه.',
      ),
    );
  }

  String? get issuance {
    if (remote?.issuance != null) {
      return remote!.issuance;
    }
    final response = local.receipt?['response'];
    return response is Map && response['issuance'] is String
        ? response['issuance'] as String
        : null;
  }

  Future<void> deliver() async {
    final id = issuance;
    if (id == null) {
      return;
    }
    await perform(
      t(
        'Activate this computer’s allowance?',
        'تفعيل العدد المسموح لهذا الكمبيوتر؟',
      ),
      [
        Text(
          t(
            'Verify and save the activation for this computer. A fresh online check is required after a reboot or an uncertain clock.',
            'تحقّق من التفعيل واحفظه لهذا الكمبيوتر. تحقّق من العدد الإضافي للموظفين عبر الإنترنت بعد إعادة التشغيل أو عند عدم التأكد من الوقت.',
          ),
        ),
      ],
      (j, current) =>
          widget.delivery!.deliver(j.scope, issuance: id, isCurrent: current),
      t(
        'Activation was verified and saved. The current allowance is shown here.',
        'تم التحقق من التفعيل وحفظه. يظهر العدد الحالي هنا.',
      ),
    );
  }

  Future<void> retry() async {
    final intent = local.pendingIntent;
    if (intent == null || !canRecoverSaved) {
      return;
    }
    await perform(
      t('Retry this saved request?', 'إعادة محاولة هذا الطلب المحفوظ؟'),
      [
        Text(
          t(
            'Review the original request. The exact saved computer, payment request and revision will be used.',
            'راجع الطلب الأصلي. سيُستخدم الكمبيوتر وطلب الدفع والإصدار المحفوظ نفسه.',
          ),
        ),
        ...savedRequestDetails(intent),
      ],
      (j, current) async =>
          await widget.delivery!.resume(j.scope, isCurrent: current) != null,
      t(
        'The saved request was confirmed. Check access before starting another action.',
        'تم تأكيد الطلب المحفوظ. تحقّق من الصلاحية قبل بدء إجراء آخر.',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final value =
        status ?? const CloudPaidStatus(CloudPaidAccessState.unavailable);
    final allowed =
        writable && local.pendingIntent == null && widget.delivery != null;
    final canConsume =
        allowed &&
        widget.delivery!.trust.policy.consumerRoles.contains(
          journey!.scope.role,
        );
    final payments =
        connected
            ? journey!.payments.where(eligible).toList()
            : <CloudCommercialPayment>[];
    final selection =
        payments.any((p) => p.order == selectedOrder) ? selectedOrder : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Employees on this computer', 'الموظفون على هذا الكمبيوتر'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            CloudEmployeeAllowanceSummary(
              status: value,
              used: used,
              stale: stale,
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Sales, products, customers, receipts and backups remain free. Restaurant tables and kitchen work remain free in Cave Restaurants.',
                'تبقى المبيعات والمنتجات والعملاء والإيصالات والنسخ الاحتياطية مجانية. وتبقى الطاولات والمطبخ مجانية في مطاعم كهف.',
              ),
            ),
            if (working)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(),
              ),
            if (failed || local.unavailable)
              Text(
                t(
                  'Access could not be fully checked. Free work and saved records remain available.',
                  'تعذّر التحقق الكامل من الصلاحية. يبقى العمل المجاني والسجلات المحفوظة متاحين.',
                ),
              ),
            if (feedback != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(feedback!, key: const Key('paid-access-feedback')),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('paid-access-check'),
                  onPressed:
                      working || confirming
                          ? null
                          : () => reload(online: connected && localCurrent),
                  icon: const Icon(Icons.refresh),
                  label: Text(t('Check access', 'التحقق من الصلاحية')),
                ),
                if (widget.authority.enabled &&
                    connected &&
                    {'owner', 'billing'}.contains(journey!.scope.role))
                  OutlinedButton(
                    key: const Key('paid-access-enroll'),
                    onPressed:
                        allowed && (remote == null || remote!.mayEnroll)
                            ? enroll
                            : null,
                    child: Text(
                      t('Register this computer', 'تسجيل هذا الكمبيوتر'),
                    ),
                  ),
              ],
            ),
            if (!widget.authority.enabled)
              Text(
                t(
                  'Additional employee activation is not enabled in this edition.',
                  'تفعيل موظفين إضافيين غير مفعّل في هذا الإصدار.',
                ),
              ),
            if (widget.authority.enabled && !connected)
              Text(
                t(
                  'Connect Cave Accounts and open the correct organization to register or update access.',
                  'اربط حسابات كهف وافتح المؤسسة الصحيحة لتسجيل الصلاحية أو تحديثها.',
                ),
              ),
            if (local.pendingIntent != null) ...[
              const Divider(),
              Text(
                local.heldForAnotherActor
                    ? t(
                      'A saved request belongs to another Cave account. Reconnect the original account to review it.',
                      'الطلب المحفوظ يخص حساب كهف آخر. أعد ربط الحساب الأصلي لمراجعته.',
                    )
                    : t(
                      'A saved request needs review. Its outcome may already be recorded. Retry only this exact request.',
                      'يحتاج الطلب المحفوظ إلى مراجعة. قد تكون نتيجته مسجلة بالفعل. أعد محاولة هذا الطلب نفسه فقط.',
                    ),
              ),
              Text(
                t(
                  'Organization: ${journey?.scope.organization ?? '—'} · Computer: ${journey?.scope.instance ?? '—'}',
                  'المؤسسة: ${journey?.scope.organization ?? '—'} · الكمبيوتر: ${journey?.scope.instance ?? '—'}',
                ),
              ),
              OutlinedButton(
                key: const Key('paid-access-retry'),
                onPressed: canRecoverSaved ? retry : null,
                child: Text(t('Review saved request', 'مراجعة الطلب المحفوظ')),
              ),
              OutlinedButton(
                key: const Key('paid-access-resolve'),
                onPressed: canRecoverSaved ? resolveSaved : null,
                child: Text(t('Resolve saved request', 'حسم الطلب المحفوظ')),
              ),
            ],
            if (recordedResolution case final resolution?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  resolution.status == CloudPaidResolutionStatus.committed
                      ? t(
                        'The server confirmed the original request. Allowance activation remains a separate verified step.',
                        'أكد الخادم الطلب الأصلي. يبقى تفعيل العدد المسموح خطوة موثّقة منفصلة.',
                      )
                      : t(
                        'The original request was closed without being applied. No payment was cancelled. Check eligibility before explicitly starting another request.',
                        'أُغلق الطلب الأصلي دون تنفيذه. لم تُلغَ أي دفعة. تحقّق من الاستحقاق قبل بدء طلب آخر صراحةً.',
                      ),
                  key: const Key('paid-access-resolution'),
                ),
              ),
            if (widget.authority.enabled && connected) ...[
              const Divider(),
              Text(
                t(
                  'Choose a settled employee plan for this computer. Preparing access does not activate it; installation verifies it separately.',
                  'اختر خطة موظفين مسددة لهذا الكمبيوتر. إعداد الصلاحية لا يفعّلها؛ يتم التحقق عند التثبيت بشكل مستقل.',
                ),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: ValueKey('paid-order:$selection'),
                initialValue: selection,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: t('Settled payment request', 'طلب دفع مسدد'),
                ),
                items: [
                  for (final p in payments)
                    DropdownMenuItem(
                      value: p.order,
                      child: Text(
                        '${p.planName} · ${p.order}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged:
                    allowed
                        ? (value) => setState(() {
                          selectedOrder = value;
                          eligibility = null;
                        })
                        : null,
              ),
              if (payments.isEmpty)
                Text(
                  t(
                    'No current settled payment is loaded. Refresh payment records, or review subscription and payment details.',
                    'لا يوجد دفع مسدد حالي محمّل. حدّث سجلات الدفع أو راجع تفاصيل الاشتراك والدفع.',
                  ),
                ),
              if (eligibility != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    eligibilityMessage(eligibility!),
                    key: const Key('paid-access-eligibility-result'),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    key: const Key('paid-access-payments'),
                    onPressed:
                        working || confirming || journey!.busy
                            ? null
                            : () async {
                              final j = journey!;
                              final stamp = generation;
                              final session = j.sessionGeneration;
                              await j.refresh();
                              if (current(stamp, j, session)) {
                                setState(() {});
                              }
                            },
                    child: Text(
                      t('Refresh payment records', 'تحديث سجلات الدفع'),
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('paid-access-eligibility'),
                    onPressed:
                        canConsume && selection != null
                            ? checkEligibility
                            : null,
                    child: Text(
                      t(
                        'Check paid-period eligibility',
                        'التحقق من استحقاق الفترة المسددة',
                      ),
                    ),
                  ),
                  FilledButton(
                    key: const Key('paid-access-issue'),
                    onPressed:
                        canConsume &&
                                selection != null &&
                                eligibility?.order == selection &&
                                eligibility?.decision ==
                                    CloudPaidEligibilityDecision.issue
                            ? () => prepare(false)
                            : null,
                    child: Text(
                      t(
                        'Prepare allowance for paid period',
                        'إعداد العدد المسموح للفترة المسددة',
                      ),
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('paid-access-refresh'),
                    onPressed:
                        canConsume &&
                                selection != null &&
                                eligibility?.order == selection &&
                                eligibility?.decision ==
                                    CloudPaidEligibilityDecision.refresh
                            ? () => prepare(true)
                            : null,
                    child: Text(
                      t('Refresh employee allowance', 'تجديد صلاحية الموظفين'),
                    ),
                  ),
                  FilledButton(
                    key: const Key('paid-access-install'),
                    onPressed: canConsume && issuance != null ? deliver : null,
                    child: Text(
                      t(
                        'Activate this computer’s allowance',
                        'تفعيل العدد المسموح لهذا الكمبيوتر',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
