import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/permissions.dart';
import '../../../core/models/entities.dart';
import '../../../core/providers/providers.dart';
import '../../../core/services/restaurants_plan_status.dart';
import '../../restaurant/ingredient_inventory_screen.dart' show ingredientText;

/// No production adapter is configured. This provider performs no IO.
final restaurantsPlanStatusSourceProvider =
    Provider<RestaurantsPlanStatusSource?>((ref) => null);

class RestaurantsPlanStatusCard extends ConsumerWidget {
  const RestaurantsPlanStatusCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actor = ref.watch(currentUserProvider);
    if (actor == null ||
        !roleCan(actor.role, Permission.manageAccountAndCloud)) {
      return Text(
        ingredientText(context, 'Owner access required', 'يلزم حساب المالك'),
      );
    }
    final source = ref.watch(restaurantsPlanStatusSourceProvider);
    return _Status(key: ObjectKey(actor), actor: actor, source: source);
  }
}

class _Status extends ConsumerStatefulWidget {
  const _Status({super.key, required this.actor, required this.source});
  final UserSession actor;
  final RestaurantsPlanStatusSource? source;
  @override
  ConsumerState<_Status> createState() => _StatusState();
}

class _StatusState extends ConsumerState<_Status> {
  bool busy = false, unavailable = false;
  RestaurantsPlanStatus? status;
  Timer? expiry;
  int generation = 0;
  String t(String en, String ar) => ingredientText(context, en, ar);
  @override
  void didUpdateWidget(covariant _Status oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source)) {
      generation++;
      expiry?.cancel();
      status = null;
      busy = false;
      unavailable = false;
    }
  }

  @override
  void dispose() {
    generation++;
    expiry?.cancel();
    super.dispose();
  }

  bool get sameActor => identical(widget.actor, ref.read(currentUserProvider));

  Future<void> check() async {
    final source = widget.source;
    if (busy || source == null || !sameActor) return;
    final run = ++generation;
    expiry?.cancel();
    setState(() {
      busy = true;
      status = null;
      unavailable = false;
    });
    try {
      final result = await source
          .read(localActorId: widget.actor.id)
          .timeout(const Duration(seconds: 15));
      if (!mounted || run != generation || !sameActor) return;
      result.validate(widget.actor.id, DateTime.now());
      setState(() {
        status = result;
      });
      expiry = Timer(result.validUntil.difference(DateTime.now()), () {
        if (mounted && run == generation && sameActor) {
          setState(() {
            status = null;
            unavailable = true;
          });
        }
      });
    } catch (_) {
      if (mounted && run == generation && sameActor) {
        setState(() {
          unavailable = true;
        });
      }
    } finally {
      if (mounted && run == generation && sameActor) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    var current = status;
    var stale = unavailable;
    if (current != null) {
      try {
        current.validate(widget.actor.id, DateTime.now());
      } catch (_) {
        current = null;
        stale = true;
      }
    }
    final ar = Localizations.localeOf(context).languageCode == 'ar';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Cave Restaurants plans', 'خطط كهف للمطاعم'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Free offline operation remains available. No account is required.',
                'يبقى العمل دون اتصال متاحاً مجاناً ولا يتطلب حساباً.',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              busy
                  ? t('Checking status…', 'جارٍ التحقق من الحالة…')
                  : widget.source == null
                  ? t(
                    'Online plan checks are not configured.',
                    'التحقق من الخطط عبر الإنترنت غير مهيأ.',
                  )
                  : stale
                  ? t(
                    'Status expired or unavailable. Continue offline.',
                    'الحالة منتهية أو غير متاحة. تابع دون اتصال.',
                  )
                  : current == null
                  ? t(
                    'Online status has not been checked.',
                    'لم يتم التحقق من الحالة عبر الإنترنت.',
                  )
                  : current.planId == null
                  ? t(
                    'Server reports no active online plan.',
                    'لا توجد خطة نشطة عبر الإنترنت حسب الخادم.',
                  )
                  : t(
                    'Verified server status: ${ar ? current.nameAr : current.nameEn}',
                    'حالة مؤكدة من الخادم: ${current.nameAr}',
                  ),
            ),
            if (current != null)
              Text(
                t(
                  'Status freshness ends ${MaterialLocalizations.of(context).formatCompactDate(current.validUntil.toLocal())} ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(current.validUntil.toLocal()))}',
                  'تنتهي صلاحية التحقق ${MaterialLocalizations.of(context).formatCompactDate(current.validUntil.toLocal())} ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(current.validUntil.toLocal()))}',
                ),
              ),
            const SizedBox(height: 12),
            Text(
              t(
                'Informational only. This screen does not grant permissions or activate paid features.',
                'للعرض فقط. لا تمنح هذه الشاشة صلاحيات ولا تفعّل ميزات مدفوعة.',
              ),
            ),
            const SizedBox(height: 12),
            if (widget.source != null)
              OutlinedButton(
                key: const Key('restaurants-check-plan'),
                onPressed: busy || widget.source == null ? null : check,
                child: Text(t('Check plan status', 'تحقق من حالة الخطة')),
              ),
          ],
        ),
      ),
    );
  }
}
