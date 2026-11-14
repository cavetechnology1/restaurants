import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../../app/desktop_workspace.dart';
import '../../app/router.dart';
import '../../core/auth/permissions.dart';
import '../../core/database/app_database.dart';
import '../../core/models/entities.dart';
import '../../core/models/restaurant_ingredient.dart';
import '../../core/providers/providers.dart';
import '../../core/services/local_print_queue.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;
import 'kitchen_window/kitchen_window_service.dart';

class RestaurantServiceSnapshot {
  const RestaurantServiceSnapshot(this.routes, this.ingredientRequested);

  /// Absent = never configured; null = explicitly disabled; string = exact OS queue.
  final Map<LocalPrintRole, String?> routes;
  final bool? ingredientRequested;
}

/// Local SQL only: no DDL, printer/monitor discovery, or cloud status request.
Future<RestaurantServiceSnapshot> readRestaurantServiceSnapshot(
  Database db,
  int actorId,
) => db.transaction((tx) async {
  final actor = await tx.query(
    'users',
    where: 'id=? AND is_active=1',
    whereArgs: [actorId],
  );
  if (actor.length != 1 ||
      !roleCan(
        actor.single['role'] as String?,
        Permission.manageShopSettings,
      )) {
    throw StateError('Service status manager required');
  }
  final tables =
      (await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN (?,?)",
        [LocalPrintQueue.routes, 'app_settings'],
      )).map((r) => r['name']).toSet();
  final routes = <LocalPrintRole, String?>{};
  if (tables.contains(LocalPrintQueue.routes)) {
    final columns =
        (await tx.rawQuery(
          'PRAGMA table_info(${LocalPrintQueue.routes})',
        )).map((r) => r['name']).toSet();
    for (final role in LocalPrintRole.values) {
      final rows = await tx.query(
        LocalPrintQueue.routes,
        where: 'role=?',
        whereArgs: [role.name],
        orderBy: 'revision DESC',
        limit: 1,
      );
      if (rows.isEmpty) continue;
      final row = rows.single;
      final enabled = columns.contains('enabled') ? row['enabled'] : 1;
      if (enabled != 0 && enabled != 1) {
        throw StateError('Invalid saved printer state');
      }
      final destination = row['destination'];
      if (destination is! String ||
          (enabled == 1 && destination.trim().isEmpty)) {
        throw StateError('Invalid saved printer identity');
      }
      routes[role] = enabled == 1 ? destination : null;
    }
  }
  bool? requested;
  if (tables.contains('app_settings')) {
    final rows = await tx.query(
      'app_settings',
      where: 'key=?',
      whereArgs: ['ingredient_checkout_requested_v1'],
    );
    if (rows.isEmpty) {
      requested = false;
    } else if (rows.length == 1 &&
        const ['0', '1'].contains(rows.single['value'])) {
      requested = rows.single['value'] == '1';
    } else {
      throw StateError('Invalid ingredient mode preference');
    }
  }
  return RestaurantServiceSnapshot(Map.unmodifiable(routes), requested);
});

final restaurantServiceSnapshotLoaderProvider =
    Provider<Future<RestaurantServiceSnapshot> Function(int)>(
      (ref) =>
          (actorId) =>
              readRestaurantServiceSnapshot(AppDatabase.instance.db, actorId),
    );
final restaurantChefWindowSupportedProvider = Provider<bool>(
  (ref) => KitchenWindowService.instance.supported,
);
final restaurantServiceIngredientCapabilityProvider = Provider<bool>(
  (ref) => RestaurantIngredientsCapability.automaticConsumptionEnabled,
);

class RestaurantServiceMap extends ConsumerWidget {
  const RestaurantServiceMap({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actor = ref.watch(currentUserProvider);
    if (actor == null || !roleCan(actor.role, Permission.manageShopSettings)) {
      return const SizedBox.shrink();
    }
    return _Map(key: ObjectKey(actor), actor: actor);
  }
}

class _Map extends ConsumerStatefulWidget {
  const _Map({super.key, required this.actor});
  final UserSession actor;
  @override
  ConsumerState<_Map> createState() => _MapState();
}

class _MapState extends ConsumerState<_Map> {
  RestaurantServiceSnapshot? snapshot;
  bool busy = false;
  String? error;
  String t(String en, String ar) => ingredientText(context, en, ar);
  bool get valid {
    if (!mounted) return false;
    try {
      return identical(widget.actor, ref.read(currentUserProvider));
    } on StateError {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!valid || busy) return;
    setState(() {
      busy = true;
      error = null;
      snapshot = null;
    });
    try {
      final value = await ref.read(restaurantServiceSnapshotLoaderProvider)(
        widget.actor.id,
      );
      if (valid) setState(() => snapshot = value);
    } catch (_) {
      if (valid) {
        setState(
          () =>
              error = t(
                'Saved status could not be read. Configuration is unknown, not disabled.',
                'تعذر قراءة الحالة المحفوظة. الإعداد غير معروف، وليس معطلاً.',
              ),
        );
      }
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  String route(LocalPrintRole role) {
    if (snapshot == null) {
      return t('Saved route: unknown', 'المسار المحفوظ: غير معروف');
    }
    if (!snapshot!.routes.containsKey(role)) {
      return t('Saved route: not configured', 'المسار المحفوظ: غير معيّن');
    }
    final destination = snapshot!.routes[role];
    return destination == null
        ? t(
          'Saved route: disabled for future jobs',
          'المسار المحفوظ: معطل للمهام القادمة',
        )
        : '${t('Configured OS queue', 'قائمة النظام المعيّنة')}: $destination';
  }

  Widget node(IconData icon, String title, String detail) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              Text(detail),
            ],
          ),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final supported = ref.watch(restaurantChefWindowSupportedProvider),
        capable = ref.watch(restaurantServiceIngredientCapabilityProvider);
    return Card(
      key: const Key('restaurant-service-map'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Cave Restaurants · service map', 'مطاعم كهف · خريطة الخدمات'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(
              t(
                'One computer, offline. These are software roles, not a claim that connected hardware is ready.',
                'جهاز واحد، دون اتصال. هذه أدوار البرنامج وليست تأكيداً لجاهزية الأجهزة المتصلة.',
              ),
            ),
            node(
              Icons.point_of_sale,
              t('Cashier → local database', 'الكاشير ← قاعدة البيانات المحلية'),
              t(
                'Sales and durable tickets stay on this computer. Payment and stock remain separate from kitchen preparation status.',
                'تبقى المبيعات والتذاكر الدائمة على هذا الجهاز. الدفع والمخزون منفصلان عن حالة تحضير المطبخ.',
              ),
            ),
            node(
              Icons.restaurant,
              t('Local kitchen board', 'لوحة المطبخ المحلية'),
              t(
                'Explicit Send creates a local ticket. Staff review preparation here; no internet or another network device is required.',
                'ينشئ الإرسال الصريح تذكرة محلية. يراجع الموظفون التحضير هنا؛ لا يلزم الإنترنت أو جهاز آخر عبر الشبكة.',
              ),
            ),
            node(
              Icons.monitor,
              t(
                'Optional chef window on the same PC',
                'نافذة طاهٍ اختيارية على الجهاز نفسه',
              ),
              supported
                  ? t(
                    'Window software supported on this platform. Monitor connection and touchscreen operation have not been checked here.',
                    'يدعم هذا النظام نافذة إضافية. لم يتم فحص توصيل الشاشة أو تشغيل اللمس هنا.',
                  )
                  : t(
                    'Separate-window support is unavailable on this platform. Use the local board.',
                    'النافذة المنفصلة غير مدعومة على هذا النظام. استخدم اللوحة المحلية.',
                  ),
            ),
            node(
              Icons.print,
              t('Optional kitchen printer', 'طابعة مطبخ اختيارية'),
              '${route(LocalPrintRole.kitchen)}\n${t('Availability not checked. Physical output untested. Existing jobs retain their original destination; unknown output needs review.', 'لم تفحص الإتاحة ولم تختبر الطباعة الفعلية. تحتفظ المهام السابقة بوجهتها الأصلية؛ النتيجة المجهولة تتطلب المراجعة.')}',
            ),
            node(
              Icons.receipt_long,
              t('Cashier receipt printing', 'طباعة إيصالات الكاشير'),
              t(
                'Existing receipt preferences remain separate. The new local queue does not replace the ordinary receipt path.',
                'تبقى تفضيلات الإيصالات الحالية منفصلة. قائمة الطباعة المحلية الجديدة لا تستبدل مسار الإيصالات المعتاد.',
              ),
            ),
            node(
              Icons.inventory_2,
              t('Recipe-based checkout', 'الدفع المرتبط بالوصفات'),
              '${capable ? t('Build capability available; saved choice still applies.', 'إمكانية البرنامج متاحة؛ يظل الخيار المحفوظ مطلوباً.') : t('Build safety gate OFF. Automatic ingredient consumption is not active.', 'بوابة أمان البرنامج مغلقة. الاستهلاك التلقائي للمكونات غير مفعل.')}\n${snapshot?.ingredientRequested == null
                  ? t('Saved choice: unknown', 'الخيار المحفوظ: غير معروف')
                  : snapshot!.ingredientRequested!
                  ? t('Saved choice: requested ON (not proof of activation)', 'الخيار المحفوظ: طلب تشغيل (لا يثبت التفعيل)')
                  : t('Saved choice: OFF', 'الخيار المحفوظ: إيقاف')}',
            ),
            Text(
              t(
                'Optional online services remain separate and pending. This page never signs in, purchases, discovers devices or starts printing.',
                'الخدمات الاختيارية عبر الإنترنت منفصلة وقيد الانتظار. لا تسجل هذه الصفحة الدخول ولا تشتري ولا تبحث عن أجهزة ولا تبدأ الطباعة.',
              ),
            ),
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Text(error!, key: const Key('service-map-error')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  key: const Key('service-map-refresh'),
                  onPressed: busy ? null : load,
                  child: Text(
                    t('Refresh saved status', 'تحديث الحالة المحفوظة'),
                  ),
                ),
                OutlinedButton(
                  key: const Key('service-map-board'),
                  onPressed: () {
                    if (valid) navigateWorkspace(context, Routes.kitchen);
                  },
                  child: Text(t('Open kitchen board', 'فتح لوحة المطبخ')),
                ),
                OutlinedButton(
                  key: const Key('service-map-printers'),
                  onPressed: () {
                    if (valid) {
                      navigateWorkspace(
                        context,
                        Routes.settings,
                        arguments: 'localPrintQueue',
                      );
                    }
                  },
                  child: Text(
                    t('Printer setup and review', 'إعداد الطابعات ومراجعتها'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
