import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../../core/services/cloud_commercial_models.dart';
import '../../../core/services/cloud_paid_management.dart';
import '../../../core/services/cloud_paid_management_models.dart';
import '../../../core/services/cloud_paid_lease_v3.dart';
import '../../../core/services/cloud_workspace_access.dart';

/// Explicit authenticated navigation/revocation. No device proof, local key
/// reset, operational-data transfer or employee grant is performed by this UI.
class CloudPaidManagementCard extends StatefulWidget {
  const CloudPaidManagementCard({
    super.key,
    required this.manager,
    required this.access,
    required this.organization,
    this.organizationName,
    this.localContextCurrent,
    this.localContextKey,
    this.onScopeChanged,
  });
  final CloudPaidManagement manager;
  final CloudWorkspaceAccess access;
  final String organization;
  final String? organizationName;
  final bool Function()? localContextCurrent;
  final Object? localContextKey;
  final VoidCallback? onScopeChanged;
  @override
  State<CloudPaidManagementCard> createState() =>
      _CloudPaidManagementCardState();
}

class _CloudPaidManagementCardState extends State<CloudPaidManagementCard> {
  int generation = 0;
  bool working = false, confirming = false, failed = false;
  String? feedback, renderedScope;
  Object? renderedJourney;
  final known = TextEditingController(), keys = <String, String>{};
  CloudPaidInstallationsPage? page;
  List<CloudPaidInstallationRow> installations = [];
  CloudPaidDevices? registered;
  CloudPaidLocalDevice localDevice = const CloudPaidLocalDevice(
    unavailable: true,
  );
  CloudPaidManagementStatus recovery = const CloudPaidManagementStatus();
  String t(String en, String ar) =>
      Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
  String date(int? value) {
    if (value == null) return t('Not listed', 'غير مدرج');
    if (value.abs() > 8640000000000000) {
      return t('Date cannot be displayed', 'لا يمكن عرض التاريخ');
    }
    try {
      return '${DateFormat('d MMM y, HH:mm', Localizations.localeOf(context).languageCode).format(DateTime.fromMillisecondsSinceEpoch(value, isUtc: true))} UTC';
    } catch (_) {
      return t('Date cannot be displayed', 'لا يمكن عرض التاريخ');
    }
  }

  String offlineSnapshot(CloudPaidDeviceRow row) =>
      row.offlineUntil == null
          ? t(
            'No offline allowance was listed when this registration was loaded.',
            'لم يكن هناك عدد موظفين دون اتصال مدرج عند تحميل هذا التسجيل.',
          )
          : t(
            'Last loaded offline expiry: ${date(row.offlineUntil)}. A newer refresh may have a later expiry.',
            'انتهاء الصلاحية دون اتصال حسب آخر تحميل: ${date(row.offlineUntil)}. قد يكون لتجديد أحدث موعد انتهاء لاحق.',
          );
  bool get localCurrent {
    try {
      return widget.localContextCurrent?.call() == true;
    } catch (_) {
      return false;
    }
  }

  bool get allowed =>
      localCurrent &&
      widget.access.currentWorkspace &&
      widget.access.connected &&
      (widget.access.boundOrganization != widget.organization ||
          {'owner', 'billing'}.contains(widget.access.boundRole)) &&
      (widget.access.commercial?.scope.organization != widget.organization ||
          {
            'owner',
            'billing',
          }.contains(widget.access.commercial?.scope.role)) &&
      widget.access.organizations.any(
        (r) =>
            r['organization'] == widget.organization &&
            {'owner', 'billing'}.contains(r['role']),
      );
  bool get busy => working || confirming || widget.manager.busy;
  CloudCommercialScope? get scope {
    final j = widget.access.commercial;
    return widget.access.currentWorkspace &&
            j?.connected == true &&
            j!.scope.organization == widget.organization
        ? j.scope
        : null;
  }

  String? get scopeKey =>
      scope == null
          ? null
          : paidCanonicalJson({
            ...scope!.toStorage(),
            'role': scope!.role,
            'boundRole': widget.access.boundRole,
          });
  bool current(int stamp, Object? session, {CloudCommercialScope? target}) =>
      mounted &&
      generation == stamp &&
      allowed &&
      widget.access.sessions.currentSessionKey == session &&
      (target == null ||
          (scope?.matches(target) == true &&
              scope?.role == target.role &&
              identical(renderedJourney, widget.access.commercial)));
  @override
  void initState() {
    super.initState();
    renderedScope = scopeKey;
    renderedJourney = widget.access.commercial;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) readRecovery();
    });
  }

  @override
  void didUpdateWidget(covariant CloudPaidManagementCard old) {
    super.didUpdateWidget(old);
    if (!identical(old.manager, widget.manager) ||
        !identical(old.access, widget.access) ||
        old.organization != widget.organization ||
        !identical(old.localContextKey, widget.localContextKey) ||
        renderedScope != scopeKey ||
        !identical(renderedJourney, widget.access.commercial)) {
      generation++;
      working = confirming = failed = false;
      feedback = null;
      page = null;
      installations = [];
      registered = null;
      recovery = const CloudPaidManagementStatus();
      localDevice = const CloudPaidLocalDevice(unavailable: true);
      renderedScope = scopeKey;
      renderedJourney = widget.access.commercial;
      keys.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) readRecovery();
      });
    }
  }

  @override
  void dispose() {
    generation++;
    known.dispose();
    super.dispose();
  }

  Future<void> readRecovery() async {
    final target = scope;
    if (target == null || !allowed) return;
    final stamp = generation,
        session = widget.access.sessions.currentSessionKey;
    try {
      final value = await widget.manager
          .inspect(target)
          .timeout(const Duration(seconds: 5));
      if (current(stamp, session, target: target)) {
        setState(() => recovery = value);
      }
    } catch (_) {
      if (current(stamp, session, target: target)) {
        setState(
          () => recovery = const CloudPaidManagementStatus(unavailable: true),
        );
      }
    }
  }

  Future<void> run(
    Future<bool> Function(bool Function()) action, {
    CloudCommercialScope? target,
    String? success,
    bool changedScope = false,
  }) async {
    if (busy || !allowed) return;
    final stamp = generation,
        session = widget.access.sessions.currentSessionKey;
    setState(() {
      working = true;
      failed = false;
      feedback = null;
    });
    bool result = false;
    try {
      result = await action(
        () => current(stamp, session, target: target),
      ).timeout(const Duration(seconds: 15));
    } catch (_) {}
    if (!current(stamp, session, target: changedScope ? null : target)) return;
    setState(() {
      // Keep actions held until their durable recovery state has been reread.
      working = !changedScope;
      failed = !result;
      feedback =
          result
              ? success
              : t(
                'The result is not confirmed. Review the exact saved action before retrying; no replacement was started.',
                'النتيجة غير مؤكدة. راجع الإجراء المحفوظ نفسه قبل إعادة المحاولة؛ لم يبدأ أي بديل.',
              );
    });
    if (changedScope && result) {
      widget.onScopeChanged?.call();
      return;
    }
    await readRecovery();
    if (current(stamp, session, target: target)) {
      setState(() => working = false);
    }
  }

  Future<bool> confirm(String title, List<String> details) async {
    if (busy || !allowed) return false;
    final stamp = generation,
        session = widget.access.sessions.currentSessionKey;
    setState(() => confirming = true);
    bool accepted = false;
    try {
      accepted =
          await showDialog<bool>(
            context: context,
            builder: (dialog) {
              bool checked = false;
              return StatefulBuilder(
                builder:
                    (dialog, update) => AlertDialog(
                      title: Text(title),
                      content: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 540),
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.organizationName ?? widget.organization,
                              ),
                              for (final line in details)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: SelectableText(line),
                                ),
                              CheckboxListTile(
                                key: const Key('devices-confirm-ack'),
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: checked,
                                onChanged:
                                    (v) => update(() => checked = v == true),
                                title: Text(
                                  t(
                                    'I reviewed this exact installation and action.',
                                    'راجعت هذا التثبيت والإجراء نفسيهما.',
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
                          key: const Key('devices-confirm-submit'),
                          onPressed:
                              checked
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
    return accepted && current(stamp, session);
  }

  List<String>? knownIds() {
    try {
      final values =
          known.text
              .trim()
              .split(RegExp(r'[\s,]+'))
              .where((v) => v.isNotEmpty)
              .toList();
      if (values.isEmpty ||
          values.length > 16 ||
          values.toSet().length != values.length) {
        return null;
      }
      for (final value in values) {
        commercialId(value);
      }
      return values;
    } catch (_) {
      return null;
    }
  }

  Future<void> load({bool more = false}) => run((live) async {
    final value = await widget.manager.installations(
      widget.organization,
      cursor: more ? page?.next : null,
      isCurrent: live,
    );
    if (value == null) return false;
    final combined =
        more ? [...installations, ...value.installations] : value.installations;
    if (combined.map((r) => r.instance).toSet().length != combined.length) {
      return false;
    }
    if (!live()) return false;
    setState(() {
      page = value;
      installations = combined;
    });
    return true;
  });
  Future<void> open(String org, String instance) async {
    if (!await confirm(
      t('Open this existing installation?', 'فتح هذا التثبيت الموجود؟'),
      [
        t('Organization: $org', 'المؤسسة: $org'),
        t('Installation: $instance', 'التثبيت: $instance'),
        t(
          'This selects the same logical installation for billing and device management. It does not transfer sales, customers, keys or a plan to a new installation. Any saved original request remains unchanged.',
          'يحدد هذا التثبيت المنطقي نفسه للفوترة وإدارة الأجهزة. لا ينقل المبيعات أو العملاء أو المفاتيح أو الخطة إلى تثبيت جديد. يبقى أي طلب أصلي محفوظ كما هو.',
        ),
      ],
    )) {
      return;
    }
    await run(
      (live) => widget.manager.openExisting(
        org,
        instance,
        acknowledged: true,
        isCurrent: live,
      ),
      changedScope: true,
      success: t(
        'Existing installation opened. Load its billing or registered computers.',
        'فُتح التثبيت الموجود. حمّل فوترته أو أجهزة الكمبيوتر المسجلة له.',
      ),
    );
  }

  Future<void> reconcile() async {
    final ids = knownIds();
    if (ids == null) {
      setState(() {
        failed = true;
        feedback = t(
          'Enter valid exact installation references, with no duplicates.',
          'أدخل مراجع تثبيت دقيقة وصحيحة دون تكرار.',
        );
      });
      return;
    }
    if (!await confirm(
      t('Find these known installations?', 'إظهار هذه التثبيتات المعروفة؟'),
      [
        ...ids,
        t(
          'Only verified existing records are added to the list. No installation, device, plan or payment is created.',
          'تُضاف السجلات الموجودة الموثّقة فقط إلى القائمة. لا يُنشأ أي تثبيت أو جهاز أو خطة أو دفعة.',
        ),
      ],
    )) {
      return;
    }
    await run(
      (live) async {
        final fresh = await widget.manager.installations(
          widget.organization,
          isCurrent: live,
        );
        if (fresh == null || !live()) return false;
        final result = await widget.manager.reconcile(
          widget.organization,
          instances: ids,
          expectedRevision: fresh.revision,
          acknowledged: true,
          isCurrent: live,
        );
        if (result == null || !live()) return false;
        final value = await widget.manager.installations(
          widget.organization,
          isCurrent: live,
        );
        if (value == null || !live()) return false;
        setState(() {
          page = value;
          installations = value.installations;
        });
        return true;
      },
      success: t(
        'Known installations checked. Only verified records are listed.',
        'تم التحقق من التثبيتات المعروفة. تظهر السجلات الموثّقة فقط.',
      ),
    );
  }

  Future<void> loadDevices() => run((live) async {
    final target = scope;
    if (target == null) return false;
    final rows = await widget.manager.devices(target, isCurrent: live);
    if (rows == null || !live()) return false;
    final local = await widget.manager
        .localDevice(target)
        .timeout(const Duration(seconds: 5));
    if (!live()) return false;
    setState(() {
      registered = rows;
      localDevice = local;
    });
    return true;
  }, target: scope);
  Future<void> revoke(CloudPaidDeviceRow row) async {
    final target = scope;
    if (target == null ||
        recovery.unavailable ||
        recovery.pendingIntent != null ||
        row.device == localDevice.device) {
      return;
    }
    if (!await confirm(
      t(
        'Permanently revoke this device registration?',
        'إلغاء تسجيل هذا الجهاز نهائياً؟',
      ),
      [
        t('Installation: ${target.instance}', 'التثبيت: ${target.instance}'),
        t('Device reference: ${row.device}', 'مرجع الجهاز: ${row.device}'),
        t(
          'Registration revision: ${row.deviceRevision}',
          'إصدار التسجيل: ${row.deviceRevision}',
        ),
        if (localDevice.unavailable)
          t(
            'This computer could not be identified. Verify the full reference belongs to the device you intend to revoke.',
            'تعذّر تحديد هوية هذا الكمبيوتر. تحقّق من أن المرجع الكامل يخص الجهاز الذي تريد إلغاءه.',
          ),
        offlineSnapshot(row),
        t(
          'Its key will be permanently revoked and its slot released. New activations for that key are blocked. Previously installed additional employee allowance may remain usable offline until its own expiry; a newer refresh before revocation may have extended it. Existing active staff, records and free offline work remain available. No payment is refunded.',
          'سيُلغى مفتاحه نهائياً ويُتاح مكانه لجهاز آخر، ويُمنع أي تفعيل جديد لذلك المفتاح. قد يبقى العدد الإضافي للموظفين المثبّت سابقاً متاحاً دون اتصال حتى انتهاء مدته الخاصة؛ قد يكون تجديد أحدث قبل الإلغاء قد مدّدها. يبقى الموظفون النشطون والسجلات والعمل المجاني دون اتصال متاحين. لا تُسترد أي دفعة.',
        ),
      ],
    )) {
      return;
    }
    await run(
      (live) async {
        final key = keys.putIfAbsent(
          '${paidCanonicalJson(target.toStorage())}:${row.device}:${row.deviceRevision}',
          () => const Uuid().v4(),
        );
        final result = await widget.manager.revoke(
          target,
          request: key,
          device: row.device,
          expectedRevision: row.deviceRevision,
          acknowledged: true,
          isCurrent: live,
        );
        if (result == null || !live()) return false;
        final rows = await widget.manager.devices(target, isCurrent: live);
        if (live()) setState(() => registered = rows);
        return true;
      },
      target: target,
      success: t(
        'Device revocation recorded. New activations for that key are blocked. Previously installed additional employee allowance may remain usable offline until its own expiry, which may be later than the last loaded date after a refresh. Existing active staff, records and free offline work remain available.',
        'سُجّل إلغاء الجهاز ومُنع أي تفعيل جديد لذلك المفتاح. يبقى العدد الإضافي المثبّت سابقاً حتى انتهاء مدته الخاصة، وقد تكون بعد التاريخ المحمّل الأخير بسبب تجديد أحدث. يبقى الموظفون النشطون والسجلات والعمل المجاني دون اتصال متاحين.',
      ),
    );
  }

  Future<void> recover({required bool resolve}) async {
    final target = scope, intent = recovery.pendingIntent;
    if (target == null ||
        intent == null ||
        recovery.heldForAnotherScope ||
        recovery.unavailable) {
      return;
    }
    if (!await confirm(
      resolve
          ? t(
            'Resolve this exact saved device action?',
            'حسم إجراء الجهاز المحفوظ نفسه؟',
          )
          : t(
            'Retry this exact saved device action?',
            'إعادة إجراء الجهاز المحفوظ نفسه؟',
          ),
      [
        t('Installation: ${target.instance}', 'التثبيت: ${target.instance}'),
        t(
          'Device reference: ${intent['device']}',
          'مرجع الجهاز: ${intent['device']}',
        ),
        t(
          'Original request: ${intent['request']}',
          'الطلب الأصلي: ${intent['request']}',
        ),
        t(
          'Reviewed revision: ${intent['expectedRevision']}',
          'الإصدار الذي تمت مراجعته: ${intent['expectedRevision']}',
        ),
        resolve
            ? t(
              'The server confirms a committed result or permanently closes this exact request before a later commit. No local key or history is erased and no replacement starts automatically.',
              'يؤكد الخادم النتيجة المسجلة أو يغلق هذا الطلب نفسه نهائياً قبل تنفيذ لاحق. لا يُمحى أي مفتاح محلي أو سجل ولا يبدأ بديل تلقائياً.',
            )
            : t(
              'Only the original saved request is retried; current permissions are checked again.',
              'تُعاد محاولة الطلب الأصلي المحفوظ فقط، وتُراجع الصلاحيات الحالية مجدداً.',
            ),
      ],
    )) {
      return;
    }
    await run(
      (live) async {
        if (!resolve) {
          final result = await widget.manager.resume(target, isCurrent: live);
          if (result != null && live()) setState(() => registered = null);
          return result != null;
        }
        final result = await widget.manager.resolveSaved(
          target,
          acknowledged: true,
          isCurrent: live,
        );
        if (result?.status == CloudPaidResolutionStatus.closedWithoutCommit) {
          keys.remove(
            '${paidCanonicalJson(target.toStorage())}:${intent['device']}:${intent['expectedRevision']}',
          );
        }
        if (result != null && live()) setState(() => registered = null);
        return result != null;
      },
      target: target,
      success: t(
        'Saved device action reviewed. Check its recorded result and refresh the list before another change.',
        'رُوجع إجراء الجهاز المحفوظ. تحقّق من نتيجته المسجلة وحدّث القائمة قبل تغيير آخر.',
      ),
    );
  }

  CloudPaidResolution? get resolution {
    try {
      final receipt = recovery.receipt,
          raw = receipt?['resolution'],
          intent = receipt?['intent'],
          target = scope;
      if (raw == null || intent is! Map || target == null) return null;
      return CloudPaidResolution.parse(
        raw,
        scope: CloudPaidScope(
          targetBinding: widget.manager.targetBinding,
          organization: target.organization,
          product: target.product,
          instance: target.instance,
        ),
        actor: target.actor,
        intent: Map<String, Object?>.from(intent),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final target = scope,
        canWrite =
            allowed &&
            !busy &&
            !recovery.unavailable &&
            recovery.pendingIntent == null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Registered computers', 'أجهزة الكمبيوتر المسجلة'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(widget.organizationName ?? widget.organization),
            Text(
              t(
                'Use an existing installation when replacing a lost computer. Local sales, customers and backups stay on their own computer; opening an installation does not move them.',
                'استخدم التثبيت الموجود عند استبدال كمبيوتر مفقود. تبقى المبيعات والعملاء والنسخ الاحتياطية المحلية على الكمبيوتر الخاص بها؛ فتح التثبيت لا ينقلها.',
              ),
            ),
            if (working) const LinearProgressIndicator(),
            if (failed)
              Text(
                t(
                  'This step could not be confirmed. Keep the saved action and check the same target before retrying.',
                  'تعذّر تأكيد هذه الخطوة. احتفظ بالإجراء المحفوظ وتحقّق من الهدف نفسه قبل إعادة المحاولة.',
                ),
              ),
            if (feedback != null)
              Text(feedback!, key: const Key('devices-feedback')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  key: const Key('devices-load-installations'),
                  onPressed: allowed && !busy ? () => load() : null,
                  child: Text(
                    t(
                      'Load existing installations',
                      'تحميل التثبيتات الموجودة',
                    ),
                  ),
                ),
                if (page?.next != null)
                  TextButton(
                    key: const Key('devices-more-installations'),
                    onPressed: allowed && !busy ? () => load(more: true) : null,
                    child: Text(t('More installations', 'المزيد من التثبيتات')),
                  ),
              ],
            ),
            if (page != null &&
                page!.availability != CloudPaidDirectoryAvailability.indexed)
              Text(
                t(
                  'The installation list is unavailable or needs verification. Existing records may still exist. Use an exact known reference below.',
                  'قائمة التثبيتات غير متاحة أو تحتاج تحققاً. قد تبقى السجلات الموجودة محفوظة. استخدم مرجعاً معروفاً دقيقاً أدناه.',
                ),
              ),
            if (page?.availability == CloudPaidDirectoryAvailability.indexed)
              Text(
                t(
                  'Only previously registered installations are listed; this may not be the complete organization history.',
                  'تظهر التثبيتات المسجلة سابقاً فقط؛ قد لا تمثل سجل المؤسسة كاملاً.',
                ),
              ),
            if (page?.availability == CloudPaidDirectoryAvailability.indexed &&
                installations.isEmpty)
              Text(
                t(
                  'No registered installation is listed.',
                  'لا يوجد تثبيت مسجل في القائمة.',
                ),
              ),
            for (final row in installations)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(row.instance),
                subtitle: Text(
                  '${row.state == 'revoked' ? t('Revoked installation', 'تثبيت ملغى') : t('${row.activeDeviceCount} registered computers', '${row.activeDeviceCount} أجهزة كمبيوتر مسجلة')} · ${date(row.createdAt)}',
                ),
                trailing: OutlinedButton(
                  key: Key('devices-open-${row.instance}'),
                  onPressed:
                      allowed && !busy && row.state == 'bound'
                          ? () => open(widget.organization, row.instance)
                          : null,
                  child: Text(t('Open', 'فتح')),
                ),
              ),
            TextField(
              key: const Key('devices-known-reference'),
              controller: known,
              enabled: allowed && !busy,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: t(
                  'Known installation reference(s)',
                  'مراجع التثبيتات المعروفة',
                ),
                helperText: t(
                  'Exact references from an existing workspace; one per line.',
                  'مراجع دقيقة من مساحة عمل موجودة؛ مرجع في كل سطر.',
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  key: const Key('devices-open-known'),
                  onPressed:
                      allowed && !busy
                          ? () {
                            final ids = knownIds();
                            if (ids?.length == 1) {
                              open(widget.organization, ids!.single);
                            } else {
                              setState(() => failed = true);
                            }
                          }
                          : null,
                  child: Text(
                    t(
                      'Open this known installation',
                      'فتح هذا التثبيت المعروف',
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('devices-find-known'),
                  onPressed: allowed && !busy ? reconcile : null,
                  child: Text(
                    t('Find known installations', 'إظهار التثبيتات المعروفة'),
                  ),
                ),
              ],
            ),
            if (target != null) ...[
              const Divider(),
              SelectableText(
                t(
                  'Selected installation: ${target.instance}',
                  'التثبيت المحدد: ${target.instance}',
                ),
              ),
              OutlinedButton(
                key: const Key('devices-load'),
                onPressed: allowed && !busy ? loadDevices : null,
                child: Text(
                  t(
                    'Load registered computers',
                    'تحميل أجهزة الكمبيوتر المسجلة',
                  ),
                ),
              ),
              Text(
                t(
                  'This list shows active registrations, not proof of paid allowance on a computer. Revoked registrations are omitted and their records are retained.',
                  'تعرض هذه القائمة التسجيلات السارية، ولا تثبت تفعيل عدد موظفين مدفوع على الكمبيوتر. لا تظهر التسجيلات الملغاة وتبقى سجلاتها محفوظة.',
                ),
              ),
              if (localDevice.unavailable && registered != null)
                Text(
                  t(
                    'This computer’s device reference could not be checked. Review exact references before revoking any registration.',
                    'تعذّر التحقق من مرجع جهاز هذا الكمبيوتر. راجع المراجع الدقيقة قبل إلغاء أي تسجيل.',
                  ),
                ),
              if (registered != null && registered!.devices.isEmpty)
                Text(
                  t(
                    'No active registration is listed for this installation.',
                    'لا يوجد تسجيل سارٍ مدرج لهذا التثبيت.',
                  ),
                ),
              if (recovery.unavailable)
                Text(
                  t(
                    'Saved device actions could not be read. Changes are held until the original saved actions can be reviewed; their details are retained.',
                    'تعذّرت قراءة إجراءات الأجهزة المحفوظة. تبقى التغييرات معلّقة حتى يمكن مراجعتها، وتبقى تفاصيلها الأصلية محفوظة.',
                  ),
                ),
              if (recovery.pendingIntent != null) ...[
                Text(
                  recovery.heldForAnotherScope
                      ? t(
                        'A saved device action belongs to another workspace. Reopen its original installation before reviewing it.',
                        'إجراء جهاز محفوظ يخص مساحة عمل أخرى. أعد فتح تثبيته الأصلي قبل مراجعته.',
                      )
                      : t(
                        'A saved device action needs review. Its result may already be recorded; use only this exact saved request.',
                        'يحتاج إجراء جهاز محفوظ إلى مراجعة. قد تكون نتيجته مسجلة بالفعل؛ استخدم الطلب المحفوظ نفسه فقط.',
                      ),
                ),
                if (recovery.pendingScope case final original?) ...[
                  SelectableText(
                    t(
                      'Saved organization: ${original.organization} · Installation: ${original.instance}',
                      'المؤسسة المحفوظة: ${original.organization} · التثبيت: ${original.instance}',
                    ),
                  ),
                  if (recovery.heldForAnotherScope)
                    TextButton(
                      key: const Key('devices-open-saved-target'),
                      onPressed:
                          allowed && !busy
                              ? () =>
                                  open(original.organization, original.instance)
                              : null,
                      child: Text(
                        t(
                          'Open saved action’s installation',
                          'فتح تثبيت الإجراء المحفوظ',
                        ),
                      ),
                    ),
                ],
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      key: const Key('devices-retry'),
                      onPressed:
                          allowed && !busy && !recovery.heldForAnotherScope
                              ? () => recover(resolve: false)
                              : null,
                      child: Text(
                        t('Review exact retry', 'مراجعة المحاولة نفسها'),
                      ),
                    ),
                    OutlinedButton(
                      key: const Key('devices-resolve'),
                      onPressed:
                          allowed && !busy && !recovery.heldForAnotherScope
                              ? () => recover(resolve: true)
                              : null,
                      child: Text(
                        t('Resolve saved action', 'حسم الإجراء المحفوظ'),
                      ),
                    ),
                  ],
                ),
              ],
              if (resolution case final result?)
                Text(
                  result.status == CloudPaidResolutionStatus.committed
                      ? t(
                        'The original device action was confirmed by the server.',
                        'أكد الخادم إجراء الجهاز الأصلي.',
                      )
                      : t(
                        'The original device action was closed without being applied. No replacement was started.',
                        'أُغلق إجراء الجهاز الأصلي دون تنفيذه. لم يبدأ أي بديل.',
                      ),
                  key: const Key('devices-resolution'),
                ),
              for (final row
                  in registered?.devices ?? const <CloudPaidDeviceRow>[])
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          row.device == localDevice.device
                              ? t('This computer', 'هذا الكمبيوتر')
                              : t('Registered computer', 'كمبيوتر مسجل'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        SelectableText(row.device),
                        Text(
                          t(
                            'Registered: ${date(row.createdAt)}',
                            'سُجّل في: ${date(row.createdAt)}',
                          ),
                        ),
                        Text(offlineSnapshot(row)),
                        if (row.device != localDevice.device)
                          OutlinedButton(
                            key: Key('devices-revoke-${row.device}'),
                            onPressed: canWrite ? () => revoke(row) : null,
                            child: Text(
                              t('Revoke registration', 'إلغاء التسجيل'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
