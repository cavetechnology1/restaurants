import '../../../core/auth/permissions.dart';
import 'cloud_paid_benefits_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/providers.dart';
import 'pos_services_page.dart';

/// Optional Cloud session belongs to the application, not a Settings route.
/// Default builds still construct no runtime and perform no Cloud/custody IO.
class CloudNativeServicesPage extends ConsumerWidget {
  const CloudNativeServicesPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runtime = ref.read(cloudNativeRuntimeProvider);
    final paid = ref.read(cloudPaidRuntimeProvider);
    final auth = ref.read(authServiceProvider);
    final local = ref.watch(currentUserProvider);
    bool localCurrent() {
      try {
        return identical(local, ref.read(currentUserProvider)) &&
            roleCan(local?.role, Permission.manageAccountAndCloud);
      } catch (_) {
        return false;
      }
    }

    return PosServicesPage(
      cloudWorkspace: runtime?.access,
      openCloudCheckout: runtime?.openCheckout,
      preserveCloudSession: true,
      paidAuthority: paid.authority,
      paidDelivery: runtime?.paidDelivery,
      employeeCount: () => countActiveLocalEmployees(auth),
      paidContextCurrent: localCurrent,
      paidContextKey: local,
      employeeActivationSupport: paid.support,
      paidManagement: runtime?.paidManagement,
    );
  }
}
