import 'cloud_paid_management_card.dart';
import '../../../core/services/cloud_paid_management.dart';
import '../../../core/services/cloud_paid_runtime.dart'
    show CloudPaidCapability;
import 'dart:async';
import '../../../core/services/cloud_paid_authority.dart';
import '../../../core/services/cloud_paid_delivery.dart';
import 'cloud_paid_benefits_card.dart';
import 'package:flutter/material.dart';
import '../../../core/services/cloud_workspace_access.dart';
import 'cloud_plan_journey_card.dart';
import 'cloud_commercial_journey_card.dart';

/// Only mounted when an explicit, qualified native setup composition is supplied.
class CloudWorkspaceCard extends StatefulWidget {
  const CloudWorkspaceCard({
    super.key,
    required this.access,
    this.openCheckout,
    this.cancelOnDispose = true,
    this.paidAuthority,
    this.paidDelivery,
    this.employeeCount,
    this.paidContextCurrent,
    this.paidContextKey,
    this.employeeActivationSupport,
    this.paidManagement,
  });
  final CloudWorkspaceAccess access;
  final Future<bool> Function(Uri)? openCheckout;
  final bool cancelOnDispose;
  final CloudPaidAuthority? paidAuthority;
  final CloudPaidDelivery? paidDelivery;
  final Future<int> Function()? employeeCount;
  final bool Function()? paidContextCurrent;
  final Object? paidContextKey;
  final Future<CloudPaidCapability> Function()? employeeActivationSupport;
  final CloudPaidManagement? paidManagement;
  @override
  State<CloudWorkspaceCard> createState() => _CloudWorkspaceCardState();
}

class _CloudWorkspaceCardState extends State<CloudWorkspaceCard> {
  bool busy = false,
      failed = false,
      revocationUnknown = false,
      confirming = false;
  String? selected;
  int generation = 0;
  StreamSubscription<bool>? paidPauseSubscription;
  void observePaidPause() {
    unawaited(paidPauseSubscription?.cancel());
    final observed = widget.access;
    paidPauseSubscription = observed.paidPausePersistenceChanges.listen((_) {
      if (mounted && identical(observed, widget.access)) {
        setState(() {});
      }
    });
  }

  @override
  void initState() {
    super.initState();
    observePaidPause();
  }

  String t(String en, String ar) =>
      Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
  @override
  void didUpdateWidget(covariant CloudWorkspaceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.access != widget.access) {
      observePaidPause();
      oldWidget.access.cancelConnect();
      generation++;
      busy = false;
      failed = false;
      selected = null;
    }
  }

  @override
  void dispose() {
    generation++;
    unawaited(paidPauseSubscription?.cancel());
    if (widget.cancelOnDispose) widget.access.cancelConnect();
    super.dispose();
  }

  Future<void> run(Future<void> Function() work) async {
    if (busy) return;
    final stamp = ++generation;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await work();
    } catch (_) {
      if (mounted && stamp == generation) failed = true;
    }
    if (mounted && stamp == generation) setState(() => busy = false);
  }

  Future<void> bind() async {
    final organization = selected, access = widget.access;
    if (organization == null ||
        busy ||
        confirming ||
        !access.currentWorkspace) {
      return;
    }
    confirming = true;
    final session = access.sessions.currentSessionKey;
    final viewing = access.organizations.any(
      (r) => r['organization'] == organization && r['role'] == 'viewer',
    );
    final approve = await showDialog<bool>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Text(
              viewing
                  ? t('Open this installation?', 'فتح هذا التثبيت؟')
                  : t('Link this installation?', 'ربط هذا التثبيت؟'),
            ),
            content: Text(
              viewing
                  ? t(
                    'Review the existing installation for $organization. Your membership is read-only; no link or plan will be created.',
                    'راجع التثبيت الموجود للمؤسسة $organization. عضويتك للعرض فقط؛ لن يتم إنشاء ربط أو خطة.',
                  )
                  : t(
                    'Link this installation to $organization. It does not purchase a plan. Free offline use is unchanged.',
                    'ربط هذا التثبيت بالمؤسسة $organization دون شراء خطة. يبقى الاستخدام المجاني دون اتصال كما هو.',
                  ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(t('Cancel', 'إلغاء')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  viewing
                      ? t('Open installation', 'فتح التثبيت')
                      : t('Link installation', 'ربط التثبيت'),
                ),
              ),
            ],
          ),
    );
    confirming = false;
    if (!mounted ||
        approve != true ||
        access != widget.access ||
        session != access.sessions.currentSessionKey) {
      return;
    }
    await run(() async {
      if (!await access.bind(organization, acknowledged: true)) {
        throw StateError('Binding unavailable');
      }
    });
  }

  Future<void> createOrganization() async {
    if (busy || confirming) return;
    confirming = true;
    final access = widget.access,
        session = widget.access.sessions.currentSessionKey;
    var name = '';
    String? approved;
    try {
      approved = await showDialog<String>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              title: Text(t('Create a new organization', 'إنشاء مؤسسة جديدة')),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    t(
                      'Creates a new organization for this account. No plan is purchased or installation linked.',
                      'ينشئ مؤسسة جديدة لهذا الحساب دون شراء خطة أو ربط التثبيت.',
                    ),
                  ),
                  TextField(
                    key: const Key('workspace-new-name'),
                    onChanged: (value) => name = value,
                    maxLength: 160,
                    decoration: InputDecoration(
                      labelText: t('Organization name', 'اسم المؤسسة'),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(t('Cancel', 'إلغاء')),
                ),
                FilledButton(
                  key: const Key('workspace-create-confirm'),
                  onPressed: () => Navigator.pop(dialog, name.trim()),
                  child: Text(t('Create organization', 'إنشاء المؤسسة')),
                ),
              ],
            ),
      );
    } finally {
      confirming = false;
    }
    if (!mounted ||
        approved == null ||
        approved.isEmpty ||
        widget.access != access ||
        session != access.sessions.currentSessionKey) {
      return;
    }
    await run(() async {
      if (!await access.createOrganization(approved!, acknowledged: true)) {
        throw StateError('Organization unavailable');
      }
      selected = null;
      await access.discover();
    });
  }

  Future<void> repairOrganizations() async {
    if (busy || confirming || !widget.access.connected) return;
    confirming = true;
    final access = widget.access,
        session = widget.access.sessions.currentSessionKey,
        stamp = generation;
    var input = '';
    String? approved;
    try {
      approved = await showDialog<String>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              title: Text(
                t('Find known organizations', 'إظهار المؤسسات المعروفة'),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    t(
                      'Enter organization IDs you already know, separated by commas or spaces. This only repairs your list after checking current membership. It does not grant access, create an organization or link an installation. No automatic retry on failure.',
                      'أدخل معرفات المؤسسات التي تعرفها مفصولة بفواصل أو مسافات. يصلح هذا قائمتك بعد التحقق من العضوية الحالية دون منح صلاحيات أو إنشاء مؤسسة أو ربط التثبيت. لن تتم إعادة المحاولة تلقائياً.',
                    ),
                  ),
                  TextField(
                    key: const Key('workspace-repair-ids'),
                    maxLength: 8100,
                    maxLines: 3,
                    onChanged: (value) => input = value,
                    decoration: InputDecoration(
                      labelText: t(
                        'Known organization IDs (up to 100)',
                        'معرفات المؤسسات المعروفة (حتى ١٠٠)',
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(t('Cancel', 'إلغاء')),
                ),
                FilledButton(
                  key: const Key('workspace-repair-confirm'),
                  onPressed: () => Navigator.pop(dialog, input.trim()),
                  child: Text(t('Check and repair list', 'تحقق وأصلح القائمة')),
                ),
              ],
            ),
      );
    } finally {
      confirming = false;
    }
    if (!mounted ||
        approved == null ||
        approved.isEmpty ||
        stamp != generation ||
        widget.access != access ||
        session != access.sessions.currentSessionKey) {
      return;
    }
    final ids = approved.split(RegExp(r'[\s,]+'));
    await run(() async {
      selected = null;
      if (!await access.repairKnownOrganizations(ids, acknowledged: true)) {
        throw StateError('Repair unavailable');
      }
      await access.discover();
    });
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    final available = access.currentWorkspace;
    final rows = available ? access.organizations : <Map<String, Object?>>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('Cave Cloud connection', 'ربط سحابة كهف'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  t(
                    'Free offline use never requires an account or organization.',
                    'الاستخدام المجاني دون اتصال لا يتطلب حساباً أو مؤسسة.',
                  ),
                ),
                if (busy) const LinearProgressIndicator(),
                if (busy)
                  Text(
                    t(
                      'Stopping does not undo a request already sent. Retrying uses the same saved intent.',
                      'إيقاف الانتظار لا يلغي طلباً أُرسل بالفعل. إعادة المحاولة تستخدم الطلب المحفوظ نفسه.',
                    ),
                  ),
                if (busy)
                  TextButton(
                    key: const Key('workspace-cancel'),
                    onPressed: () {
                      generation++;
                      access.cancelConnect();
                      setState(() {
                        busy = false;
                        selected = null;
                        failed = false;
                      });
                    },
                    child: Text(
                      t(
                        'Stop waiting and continue offline',
                        'إيقاف الانتظار والمتابعة دون اتصال',
                      ),
                    ),
                  ),
                if (failed)
                  Text(
                    t(
                      'Could not complete this step. Retry retains the same installation intent; continue offline anytime.',
                      'تعذر إكمال الخطوة. إعادة المحاولة تحتفظ بطلب التثبيت نفسه ويمكن المتابعة دون اتصال.',
                    ),
                  ),
                if (access.paidPausePersistenceFailed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      t(
                        'Paid employee additions are paused in this app. Saving that pause on this computer is unconfirmed. Cached offline access may remain usable after restart until its expiry. Reconnect to review or retry; free offline work remains available.',
                        'إضافة الموظفين ضمن الخطة المدفوعة متوقفة في هذا التطبيق. لم يُؤكّد حفظ هذا الإيقاف على الكمبيوتر. قد تبقى الصلاحية المحفوظة دون اتصال قابلة للاستخدام بعد إعادة التشغيل حتى انتهاء مدتها. أعد الاتصال للمراجعة أو إعادة المحاولة؛ يبقى العمل المجاني دون اتصال متاحاً.',
                      ),
                      key: const Key('workspace-paid-pause-warning'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (revocationUnknown)
                  Text(
                    t(
                      'Disconnected locally; remote revocation is unconfirmed.',
                      'تم قطع الاتصال محلياً؛ لم يتم تأكيد الإلغاء عن بُعد.',
                    ),
                  ),
                OutlinedButton(
                  key: const Key('workspace-connect'),
                  onPressed:
                      busy
                          ? null
                          : () => run(() async {
                            selected = null;
                            final runGeneration = generation;
                            if (access.connected) {
                              revocationUnknown = !await access.disconnect();
                            } else {
                              revocationUnknown = false;
                              if (!await access.connect()) {
                                throw StateError('Unavailable');
                              }
                              if (!mounted ||
                                  generation != runGeneration ||
                                  widget.access != access ||
                                  !access.connected) {
                                return;
                              }
                              await access.discover();
                            }
                          }),
                  child: Text(
                    access.connected
                        ? t('Disconnect', 'قطع الاتصال')
                        : t('Connect Cave Accounts', 'ربط حسابات كهف'),
                  ),
                ),
                if (access.connected)
                  TextButton(
                    key: const Key('workspace-refresh'),
                    onPressed:
                        busy
                            ? null
                            : () => run(() async {
                              selected = null;
                              final runGeneration = generation;
                              if (!mounted ||
                                  generation != runGeneration ||
                                  widget.access != access ||
                                  !access.connected) {
                                return;
                              }
                              await access.discover();
                            }),
                    child: Text(t('Refresh organizations', 'تحديث المؤسسات')),
                  ),
                if (access.connected &&
                    access.prepareOrganizationIntent != null)
                  TextButton(
                    key: const Key('workspace-create'),
                    onPressed: busy ? null : createOrganization,
                    child: Text(
                      t('Create a new organization', 'إنشاء مؤسسة جديدة'),
                    ),
                  ),
                if (access.connected)
                  TextButton(
                    key: const Key('workspace-repair'),
                    onPressed: busy ? null : repairOrganizations,
                    child: Text(
                      t('Find known organizations', 'إظهار المؤسسات المعروفة'),
                    ),
                  ),
                if (available)
                  Text(
                    t(
                      'Only known memberships are listed; this may not be your complete list.',
                      'تظهر العضويات المعروفة فقط وقد لا تكون القائمة كاملة.',
                    ),
                  ),
                if (access.connected && !available)
                  Text(
                    t(
                      'Organization discovery is unavailable or needs repair. No organization will be created automatically.',
                      'اكتشاف المؤسسات غير متاح أو يحتاج إصلاحاً. لن يتم إنشاء مؤسسة تلقائياً.',
                    ),
                  ),
                if (rows.isNotEmpty)
                  DropdownButtonFormField<String>(
                    key: ValueKey(
                      'workspace-choice-${access.sessions.currentSessionKey}',
                    ),
                    initialValue:
                        rows.any((r) => r['organization'] == selected)
                            ? selected
                            : null,
                    decoration: InputDecoration(
                      labelText: t('Choose organization', 'اختر المؤسسة'),
                    ),
                    items:
                        rows
                            .map(
                              (r) => DropdownMenuItem(
                                value: r['organization'] as String,
                                enabled:
                                    access.commercialIntents != null ||
                                    {'owner', 'billing'}.contains(r['role']),
                                child: Text(r['name'] as String),
                              ),
                            )
                            .toList(),
                    onChanged:
                        busy
                            ? null
                            : (value) => setState(() {
                              access.clearPlans();
                              selected = value;
                            }),
                  ),
                if (available && selected != null)
                  FilledButton(
                    key: const Key('workspace-bind'),
                    onPressed: busy ? null : bind,
                    child: Text(
                      rows.any(
                            (r) =>
                                r['organization'] == selected &&
                                r['role'] == 'viewer',
                          )
                          ? t('Open installation', 'فتح التثبيت')
                          : t('Link installation', 'ربط التثبيت'),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (widget.paidManagement != null &&
            (selected ?? access.boundOrganization) != null &&
            access.currentWorkspace)
          CloudPaidManagementCard(
            manager: widget.paidManagement!,
            access: access,
            organization: (selected ?? access.boundOrganization)!,
            organizationName:
                access.organizations
                        .where(
                          (row) =>
                              row['organization'] ==
                              (selected ?? access.boundOrganization),
                        )
                        .firstOrNull?['name']
                    as String?,
            localContextCurrent: widget.paidContextCurrent,
            localContextKey: widget.paidContextKey,
            onScopeChanged: () {
              if (mounted) {
                setState(() {
                  generation++;
                  selected = access.boundOrganization;
                  failed = false;
                });
              }
            },
          ),
        if (access.currentWorkspace &&
            (access.plans != null || access.commercial != null))
          Text('${access.boundOrganizationName} (${access.boundOrganization})'),
        if (access.plans != null || access.commercial == null)
          CloudPlanJourneyCard(
            onNewRequest:
                access.rotateCanceledIntent == null
                    ? null
                    : () => run(() async {
                      if (!await access.startNewRequest(acknowledged: true)) {
                        throw StateError('Fresh request unavailable');
                      }
                    }),
            journey: access.currentWorkspace ? access.plans : null,
            sessionGeneration: access.sessions.currentSessionKey,
            readOnly: access.boundRole == 'viewer',
          ),
        if (access.commercialIntents != null)
          CloudCommercialJourneyCard(
            cancelOnDispose: widget.cancelOnDispose,
            employeeActivationSupport: widget.employeeActivationSupport,
            localContextCurrent: widget.paidContextCurrent,
            localContextKey: widget.paidContextKey,
            journey: access.currentWorkspace ? access.commercial : null,
            sessionGeneration: access.sessions.currentSessionKey,
            organizationName:
                access.currentWorkspace ? access.boundOrganizationName : null,
            openCheckout: widget.openCheckout,
          ),
        if (widget.paidAuthority != null)
          CloudPaidBenefitsCard(
            authority: widget.paidAuthority!,
            delivery: widget.paidDelivery,
            journey: access.currentWorkspace ? access.commercial : null,
            sessionGeneration: access.sessions.currentSessionKey,
            organizationName:
                access.currentWorkspace ? access.boundOrganizationName : null,
            employeeCount: widget.employeeCount,
            localContextCurrent: widget.paidContextCurrent,
            localContextKey: widget.paidContextKey,
          ),
      ],
    );
  }
}
