import 'table_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/ingredient_checkout_mode.dart';
import '../sales/pos_screen.dart';
import 'ingredient_cashier_bridge.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;

final ingredientCheckoutModeServiceProvider = Provider<IngredientCheckoutMode>(
  (ref) => IngredientCheckoutMode(AppDatabase.instance.db),
);

/// Saved intent is not release approval and cannot bypass the build safety gate.
class IngredientCheckoutSettingsScreen extends ConsumerWidget {
  const IngredientCheckoutSettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actor = ref.watch(currentUserProvider);
    if (actor == null || !roleCan(actor.role, Permission.manageCatalog)) {
      return Center(
        child: Text(
          ingredientText(
            context,
            'Owner or manager access required',
            'يلزم حساب المالك أو المدير',
          ),
        ),
      );
    }
    return _Settings(key: ObjectKey(actor), actor: actor);
  }
}

class _Settings extends ConsumerStatefulWidget {
  const _Settings({super.key, required this.actor});
  final UserSession actor;
  @override
  ConsumerState<_Settings> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<_Settings> {
  bool busy = false;
  bool? requested, unresolved;
  String? error;
  bool get same => identical(widget.actor, ref.read(currentUserProvider));
  String t(String en, String ar) => ingredientText(context, en, ar);
  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted || !same || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final service = ref.read(ingredientCheckoutModeServiceProvider);
      final saved = await service.requested();
      final pending = await service.hasUnresolved();
      if (!mounted || !same) return;
      setState(() {
        requested = saved;
        unresolved = pending;
      });
    } catch (_) {
      if (mounted && same) {
        setState(
          () =>
              error = t(
                'Unable to verify saved state. Changes remain blocked.',
                'تعذر التحقق من الحالة المحفوظة. تبقى التغييرات محظورة.',
              ),
        );
      }
    } finally {
      if (mounted && same) setState(() => busy = false);
    }
  }

  Future<void> change() async {
    if (busy ||
        requested == null ||
        unresolved != false ||
        !same ||
        ref.read(tableCheckoutBusyProvider)) {
      return;
    }
    final target = !requested!;
    if (target && !ref.read(ingredientCashierCapabilityProvider)) return;
    setState(() => busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    var ownsLease = false;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => Consumer(
              builder: (ctx, r, _) {
                if (!identical(widget.actor, r.watch(currentUserProvider))) {
                  return AlertDialog(
                    content: Text(
                      ingredientText(
                        ctx,
                        'Session changed. Close and review again.',
                        'تغيرت الجلسة. أغلق وراجع مجدداً.',
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(ingredientText(ctx, 'Close', 'إغلاق')),
                      ),
                    ],
                  );
                }
                return AlertDialog(
                  title: Text(
                    ingredientText(
                      ctx,
                      'Save checkout preference?',
                      'حفظ تفضيل الدفع؟',
                    ),
                  ),
                  content: SingleChildScrollView(
                    child: Text(
                      ingredientText(
                        ctx,
                        target
                            ? 'Enable ingredient checkout in this qualified build. Supported scope is cash, manual card, manual Whish and customer due. Manual card and Whish record verified external payments; they do not process or retry them. Pending recovery requires the original operator. Changed accounting base or precision, or stock shortages, can block completion. Refunds do not restore ingredients; waste and stock adjustments require separate review.'
                            : 'Remove the request for ingredient checkout. Existing unresolved requests must still be reviewed; this never deletes or cancels them.',
                        target
                            ? 'فعّل دفع المكونات في هذا الإصدار المؤهل. النطاق المدعوم هو النقد والبطاقة اليدوية وويش اليدوي ودين العميل. البطاقة وويش يسجلان دفعات خارجية مؤكدة ولا يعالجانها أو يعيدانها. تتطلب مراجعة المعلّق الموظف الأصلي. قد يمنع تغيير العملة الأساسية أو الدقة أو نقص المخزون إكمال العملية. لا تعيد المبالغ المستردة المكونات؛ يلزم تدقيق منفصل للهدر وتعديلات المخزون.'
                            : 'أزل طلب دفع المكونات. تبقى العمليات غير المحسومة بحاجة للمراجعة؛ لن يحذفها أو يلغيها هذا الإجراء.',
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                    ),
                    FilledButton(
                      key: const Key('confirm-checkout-preference'),
                      onPressed:
                          r.watch(tableCheckoutBusyProvider)
                              ? null
                              : () => Navigator.pop(ctx, true),
                      child: Text(
                        ingredientText(ctx, 'Save preference', 'حفظ التفضيل'),
                      ),
                    ),
                  ],
                );
              },
            ),
      );
      if (confirmed != true ||
          !mounted ||
          !same ||
          ref.read(tableCheckoutBusyProvider) ||
          (target && !ref.read(ingredientCashierCapabilityProvider))) {
        return;
      }
      lease.state = true;
      ownsLease = true;
      await ref
          .read(ingredientCheckoutModeServiceProvider)
          .setRequested(actorId: widget.actor.id, enabled: target);
      // The durable write belongs to the register, not this screen/session.
      // The non-auto-disposed lease also tells us whether its scope survived.
      if (lease.mounted) {
        container.invalidate(ingredientCashierRequestedProvider);
      }
      if (!mounted || !same) return;
      setState(() => requested = target);
    } catch (_) {
      if (mounted && same) {
        setState(
          () =>
              error = t(
                'Preference not changed. Check permissions and resolve any pending checkout first.',
                'لم يتغير التفضيل. تحقق من الصلاحيات وراجع أي عملية معلقة أولاً.',
              ),
        );
      }
    } finally {
      if (ownsLease && lease.mounted) lease.state = false;
      if (mounted && same) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = ref.watch(ingredientCashierCapabilityProvider);
    final checkoutBusy = ref.watch(tableCheckoutBusyProvider);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('Ingredient checkout preference', 'تفضيل دفع المكونات'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        Text(
          t(
            'Saved request: ${requested == null
                ? 'not verified'
                : requested!
                ? 'ON'
                : 'OFF'}',
            'الطلب المحفوظ: ${requested == null
                ? 'غير متحقق'
                : requested!
                ? 'مفعّل'
                : 'معطّل'}',
          ),
        ),
        Text(
          available
              ? t('Build availability: qualified', 'توفر الإصدار: مؤهل')
              : t('Build availability: not enabled', 'توفر الإصدار: غير مفعّل'),
        ),
        Text(
          available && requested == true
              ? t(
                'Requested for this qualified build. Pending recovery still takes priority.',
                'مطلوب لهذا الإصدار المؤهل. تبقى مراجعة المعلّق أولوية.',
              )
              : t(
                'Ingredient checkout is not active. Saving a request cannot bypass release checks.',
                'دفع المكونات غير نشط. حفظ الطلب لا يتجاوز فحوص الإصدار.',
              ),
        ),
        const SizedBox(height: 12),
        Text(
          t(
            'Managed scope: cash, manual card, manual Whish, and customer due. Manual card and Whish only record payments verified outside this app; no provider charges or retries occur. No automatic refunds or ingredient restocking.',
            'نطاق وضع المكونات: نقد وبطاقة يدوية وويش يدوي ودين العميل. البطاقة وويش يسجلان دفعات تم التحقق منها خارج التطبيق؛ لا خصم أو إعادة محاولة عبر مزوّد. لا استرداد أو إعادة تخزين مكونات تلقائية.',
          ),
        ),
        if (unresolved == true)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              t(
                'Pending checkout requires review. Mode changes are blocked even when OFF.',
                'عملية معلقة تحتاج مراجعة. تغيير الوضع محظور حتى عند التعطيل.',
              ),
            ),
          ),
        if (error != null)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              key: const Key('change-checkout-preference'),
              onPressed:
                  busy ||
                          checkoutBusy ||
                          error != null ||
                          requested == null ||
                          unresolved != false ||
                          (!available && requested != true)
                      ? null
                      : change,
              child: Text(
                requested == true
                    ? t('Remove saved request', 'إزالة الطلب المحفوظ')
                    : t('Enable ingredient checkout', 'تفعيل دفع المكونات'),
              ),
            ),
            TextButton(
              onPressed: busy ? null : load,
              child: Text(t('Refresh', 'تحديث')),
            ),
            OutlinedButton(
              key: const Key('open-checkout-recovery'),
              onPressed:
                  busy
                      ? null
                      : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const PosScreen(),
                        ),
                      ),
              child: Text(t('Open cashier / recovery', 'فتح الدفع / المراجعة')),
            ),
          ],
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.all(16),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }
}
