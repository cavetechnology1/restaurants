import 'package:http/http.dart' as http;
import 'cloud_accounts_session_provider.dart';
import 'cloud_commercial_status.dart';
import 'cloud_plan_http_gateway.dart';
import 'cloud_plan_journey.dart';
import 'cloud_native_accounts_broker.dart';

/// Explicit composition only. No globals, endpoints, browser credentials or
/// automatic authentication. Native broker registration is separately qualified.
class CloudProductAccess {
  /// Explicit opt-in composition only; production registration/admission is not
  /// enabled by constructing this object. No service credentials are required.
  factory CloudProductAccess.native({required CloudProductBinding binding,
    required http.Client httpClient, required Future<bool> Function(Uri) openSystemBrowser,
    DateTime Function()? now}) {
    final broker = NativeCloudAccountsBroker(product: binding.product,
      httpClient: httpClient, openSystemBrowser: openSystemBrowser, now: now);
    return CloudProductAccess(broker: broker, origin: Uri.parse(NativeCloudAccountsBroker.audience),
      accountsClientId: broker.clientId, binding: binding, httpClient: httpClient, now: now);
  }

  CloudProductAccess({
    required CloudAccountsBroker broker,
    required Uri origin,
    required String accountsClientId,
    required CloudProductBinding binding,
    required http.Client httpClient,
    DateTime Function()? now,
  }) {
    if (!{'pos', 'restaurants'}.contains(binding.product)) {
      throw ArgumentError('Unsupported native Cloud product');
    }
    sessions = AccountsCloudSessionProvider(
      broker: broker,
      audience: origin.origin,
      clientId: accountsClientId,
      now: now,
      timeout: const Duration(minutes: 2),
    );
    gateway = HttpCloudPlanGateway(
      origin: origin,
      accountsAudience: origin.origin,
      accountsClientId: accountsClientId,
      sessions: sessions,
      httpClient: httpClient,
      now: now,
    );
    plans = CloudPlanJourney(binding: binding, gateway: gateway);
  }
  late final AccountsCloudSessionProvider sessions;
  late final HttpCloudPlanGateway gateway;
  late final CloudPlanJourney plans;
  bool get offlineAvailable => true;
  bool get connected => sessions.currentSessionKey != null;
  Future<bool> connect() async {
    plans.cancel();
    return sessions.connect();
  }

  Future<bool> disconnect() {
    // Cancel stale catalog/request work synchronously before any remote operation.
    plans.cancel();
    return sessions.signOut();
  }

  void cancelConnecting() {
    sessions.invalidate();
    plans.cancel();
  }

  /// Local cleanup only. Explicit disconnect is required for remote revocation.
  /// The caller retains ownership of the shared HTTP client.
  void dispose() {
    plans.dispose();
    sessions.dispose();
  }
}
