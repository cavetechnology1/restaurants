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
                'Settings could not be read. Refresh to check them again; availability is unknown.',
                'تعذّر قراءة الإعدادات. حدّث الحالة للتحقّق مجددًا؛ الإتاحة غير معروفة.',
              ),
        );
      }
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  String route(LocalPrintRole role) {
    if (snapshot == null) {
      return t('Printer setup: unknown', 'إعداد الطابعة: غير معروف');
    }
    if (!snapshot!.routes.containsKey(role)) {
      return t('No printer configured', 'لم تُعيّن طابعة');
    }
    final destination = snapshot!.routes[role];
    return destination == null
        ? t(
          'Kitchen printing is off for new orders',
          'طباعة طلبات المطبخ الجديدة متوقفة',
        )
        : '${t('Selected printer', 'الطابعة المختارة')}: $destination';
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
              t('Cave Restaurants setup', 'إعداد مطاعم كهف'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(
              t(
                'Manage sales, kitchen orders and receipts on this computer.',
                'أدر المبيعات وطلبات المطبخ والإيصالات على هذا الجهاز.',
              ),
            ),
            node(
              Icons.point_of_sale,
              t('Sales and checkout', 'المبيعات والدفع'),
              t(
                'Record sales and payments here. Track kitchen preparation separately.',
                'سجّل المبيعات والمدفوعات هنا، وتابع تحضير المطبخ بشكل منفصل.',
              ),
            ),
            node(
              Icons.restaurant,
              t('Kitchen orders', 'طلبات المطبخ'),
              t(
                'Send orders to the kitchen board, then track preparation on this computer. Works without internet.',
                'أرسل الطلبات إلى لوحة المطبخ ثم تابع تحضيرها على هذا الجهاز. تعمل دون إنترنت.',
              ),
            ),
            node(
              Icons.monitor,
              t('Separate kitchen window', 'نافذة مستقلة للمطبخ'),
              supported
                  ? t(
                    'You can open a separate kitchen window on this computer. Check any extra screen before service.',
                    'يمكنك فتح نافذة مستقلة للمطبخ على هذا الجهاز. تحقّق من أي شاشة إضافية قبل بدء الخدمة.',
                  )
                  : t(
                    'Use the kitchen board here. A separate kitchen window is not available on this device.',
                    'استخدم لوحة المطبخ هنا. النافذة المستقلة غير متاحة على هذا الجهاز.',
                  ),
            ),
            node(
              Icons.print,
              t('Optional kitchen printer', 'طابعة مطبخ اختيارية'),
              '${route(LocalPrintRole.kitchen)}\n${t('Connection not checked. Review pending print jobs and check for a printed ticket before retrying. Changing the printer does not move existing jobs.', 'لم يُفحص الاتصال بالطابعة. راجع مهام الطباعة المعلّقة وتحقّق مما طُبع قبل إعادة المحاولة. تغيير الطابعة لا ينقل المهام السابقة.')}',
            ),
            node(
              Icons.receipt_long,
              t('Customer receipts', 'إيصالات الزبائن'),
              t(
                'Manage customer receipts in Receipt settings. Choose the printer and receipt layout there.',
                'أدر إيصالات الزبائن من إعدادات الإيصالات، واختر الطابعة وتصميم الإيصال هناك.',
              ),
            ),
            node(
              Icons.inventory_2,
              t('Recipe ingredients', 'مكونات الوصفات'),
              '${capable ? t('Ingredient deduction is available. Review the ingredient setting before using it.', 'خصم المكونات متاح. راجع إعداد المكونات قبل استخدامه.') : t('Unavailable in this version. Ingredients are not deducted automatically.', 'غير متاح في هذا الإصدار. لا تُخصم المكونات تلقائيًا.')}\n${snapshot?.ingredientRequested == null
                  ? t('Ingredient setting: unknown', 'إعداد المكونات: غير معروف')
                  : snapshot!.ingredientRequested!
                  ? t('Saved setting: on — confirm readiness before use', 'الإعداد المحفوظ: تشغيل — تحقّق من الجاهزية قبل الاستخدام')
                  : t('Saved setting: off', 'الإعداد المحفوظ: إيقاف')}',
            ),
            Text(
              t(
                'Use the separate Cloud controls for online services. This setup summary does not sign in, buy plans, find devices or print automatically.',
                'استخدم أدوات سحابة كهف المنفصلة للخدمات عبر الإنترنت. لا يسجّل ملخّص الإعداد هذا الدخول أو يشتري خططًا أو يبحث عن أجهزة أو يبدأ الطباعة تلقائيًا.',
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
                  child: Text(t('Refresh setup', 'تحديث الإعداد')),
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
