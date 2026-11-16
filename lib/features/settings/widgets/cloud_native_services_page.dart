import 'package:flutter/material.dart';
import '../../../core/services/cloud_native_runtime.dart';
import 'pos_services_page.dart';

/// Actual settings route, with a default-off development composition.
class CloudNativeServicesPage extends StatefulWidget {
  const CloudNativeServicesPage({super.key});
  @override
  State<CloudNativeServicesPage> createState() =>
      _CloudNativeServicesPageState();
}

class _CloudNativeServicesPageState extends State<CloudNativeServicesPage> {
  CloudNativeRuntime? runtime;
  @override
  void initState() {
    super.initState();
    if (CloudNativeSetupPolicy.enabled) {
      runtime = CloudNativeRuntime(product: 'restaurants');
    }
  }

  @override
  void dispose() {
    runtime?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PosServicesPage(cloudWorkspace: runtime?.access);
}
