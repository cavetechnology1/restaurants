import 'cloud_commercial_status.dart';
import 'package:http/http.dart' as http;
import 'cloud_accounts_session_provider.dart';
import 'cloud_native_accounts_broker.dart';
import 'cloud_plan_http_gateway.dart';
import 'cloud_plan_journey.dart';
import 'cloud_installation_intent_store.dart';

/// Opt-in native setup composition. No default app mount or automatic network IO.
class CloudWorkspaceAccess {
  CloudWorkspaceAccess({
    required this.product,
    required CloudAccountsBroker broker,
    required http.Client httpClient,
    required this.prepareIntent,
    this.prepareOrganizationIntent,
    this.rotateCanceledIntent,
    CloudEnrollmentAttempt? prepareEnrollmentAttempt,
    DateTime Function()? now,
  }) {
    if (!{'pos', 'restaurants'}.contains(product)) {
      throw ArgumentError('Unsupported product');
    }
    sessions = AccountsCloudSessionProvider(
      broker: broker,
      audience: NativeCloudAccountsBroker.audience,
      clientId: 'cave-$product-native',
      now: now,
      timeout: const Duration(minutes: 2),
    );
    gateway = HttpCloudPlanGateway(
      origin: Uri.parse(NativeCloudAccountsBroker.audience),
      accountsAudience: NativeCloudAccountsBroker.audience,
      accountsClientId: 'cave-$product-native',
      sessions: sessions,
      httpClient: httpClient,
      prepareEnrollmentAttempt: prepareEnrollmentAttempt,
      now: now,
    );
  }
  final String product;
  final Future<CloudInstallationIntent> Function(String organization)
  prepareIntent;
  final Future<CloudOrganizationIntent> Function(String name)?
  prepareOrganizationIntent;
  final Future<CloudInstallationIntent> Function(CloudProductBinding binding)?
  rotateCanceledIntent;
  late final AccountsCloudSessionProvider sessions;
  late final HttpCloudPlanGateway gateway;
  CloudPlanJourney? plans;
  String? boundOrganization, boundOrganizationName;
  void clearPlans() {
    _generation++;
    plans?.dispose();
    plans = null;
    boundOrganization = null;
    boundOrganizationName = null;
  }

  List<Map<String, Object?>> organizations = [];
  String availability = 'unavailable';
  int _generation = 0;
  bool _busy = false;
  String? _loadedSession;
  bool get connected => sessions.currentSessionKey != null;
  bool get offlineAvailable => true;
  void clear() {
    _generation++;
    organizations = [];
    availability = 'unavailable';
    _loadedSession = null;
    clearPlans();
  }

  Future<bool> connect() async {
    clear();
    return sessions.connect();
  }

  Future<bool> disconnect() {
    clear();
    return sessions.signOut();
  }

  void cancelConnect() {
    clear();
    sessions.invalidate();
  }

  bool get currentWorkspace =>
      _loadedSession != null && _loadedSession == sessions.currentSessionKey;
  Future<void> discover() async {
    if (_busy) return;
    _busy = true;
    clear();
    final generation = _generation, session = sessions.currentSessionKey;
    bool current() =>
        generation == _generation &&
        session != null &&
        session == sessions.currentSessionKey;
    try {
      final rows = <Map<String, Object?>>[], ids = <String>{};
      int? revision;
      var offset = 0;
      while (true) {
        final page = await gateway.organizations(
          product,
          revision: revision,
          offset: offset,
          isCurrent: current,
        );
        if (!current()) return;
        if (page['availability'] != 'indexed') {
          availability = page['availability'] as String;
          return;
        }
        for (final row in page['organizations'] as List) {
          final value = Map<String, Object?>.from(row as Map);
          if (!ids.add(value['organization'] as String)) {
            throw StateError('Repeated membership hint');
          }
          rows.add(value);
        }
        if (rows.length > 100) throw StateError('Too many memberships');
        final next = page['next'];
        if (next == null) break;
        revision = (next as Map)['revision'] as int;
        offset = next['offset'] as int;
      }
      if (current()) {
        organizations = List.unmodifiable(rows);
        availability = 'indexed';
        _loadedSession = session;
      }
    } finally {
      _busy = false;
    }
  }

  Future<bool> repairKnownOrganizations(
    List<String> knownIds, {
    required bool acknowledged,
  }) async {
    if (_busy ||
        !acknowledged ||
        !connected ||
        !HttpCloudPlanGateway.validKnownOrganizations(knownIds)) {
      return false;
    }
    final ids = List<String>.unmodifiable(knownIds);
    _busy = true;
    clear();
    final generation = _generation, session = sessions.currentSessionKey;
    bool current() =>
        generation == _generation &&
        session != null &&
        session == sessions.currentSessionKey;
    try {
      // Fresh revision only; no inferred IDs or automatic repair/retry.
      final page = await gateway.organizations(product, isCurrent: current);
      if (!current()) return false;
      await gateway.reconcileOrganizations(
        product: product,
        organizations: ids,
        expectedRevision: page['revision'] as int?,
        acknowledged: true,
        isCurrent: current,
      );
      return current();
    } finally {
      _busy = false;
    }
  }

  Future<bool> bind(String organization, {required bool acknowledged}) async {
    if (_busy || !acknowledged || !currentWorkspace) return false;
    final allowed = organizations.any(
      (r) =>
          r['organization'] == organization &&
          {'owner', 'billing'}.contains(r['role']),
    );
    if (!allowed) return false;
    _busy = true;
    final generation = _generation, session = sessions.currentSessionKey;
    bool current() =>
        generation == _generation &&
        session != null &&
        session == sessions.currentSessionKey;
    try {
      final intent = await prepareIntent(
        organization,
      ).timeout(const Duration(seconds: 8));
      if (!current() ||
          intent.binding.product != product ||
          intent.binding.organization != organization) {
        return false;
      }
      await gateway.bindInstallation(
        product: product,
        organization: organization,
        instance: intent.binding.instance,
        key: intent.key,
        acknowledged: true,
        isCurrent: current,
      );
      if (!current()) return false;
      plans?.dispose();
      plans = CloudPlanJourney(binding: intent.binding, gateway: gateway);
      boundOrganization = organization;
      boundOrganizationName =
          organizations.firstWhere(
                (r) => r['organization'] == organization,
              )['name']
              as String;
      return true;
    } finally {
      _busy = false;
    }
  }

  Future<bool> createOrganization(
    String name, {
    required bool acknowledged,
  }) async {
    final prepare = prepareOrganizationIntent;
    if (_busy || !acknowledged || !connected || prepare == null) return false;
    _busy = true;
    final generation = _generation, session = sessions.currentSessionKey;
    bool current() =>
        generation == _generation &&
        session != null &&
        session == sessions.currentSessionKey;
    try {
      final intent = await prepare(name).timeout(const Duration(seconds: 8));
      if (!current() || intent.name != name) return false;
      await gateway.createOrganization(
        product: product,
        organization: intent.organization,
        name: intent.name,
        key: intent.key,
        acknowledged: true,
        isCurrent: current,
      );
      return current();
    } finally {
      _busy = false;
    }
  }

  Future<bool> startNewRequest({required bool acknowledged}) async {
    final old = plans, rotate = rotateCanceledIntent;
    if (_busy ||
        !acknowledged ||
        !currentWorkspace ||
        old == null ||
        old.busy ||
        !old.canceled ||
        rotate == null) {
      return false;
    }
    _busy = true;
    final generation = _generation, session = sessions.currentSessionKey;
    bool current() =>
        generation == _generation &&
        session != null &&
        session == sessions.currentSessionKey &&
        identical(plans, old);
    try {
      await old.refreshEnrollment();
      if (!current() || !old.canceled || old.failed) return false;
      final intent = await rotate(
        old.binding,
      ).timeout(const Duration(seconds: 8));
      if (!current() ||
          intent.binding.product != old.binding.product ||
          intent.binding.organization != old.binding.organization ||
          intent.binding.instance != old.binding.instance ||
          intent.binding.subscription == old.binding.subscription) {
        return false;
      }
      old.dispose();
      plans = CloudPlanJourney(binding: intent.binding, gateway: gateway);
      return true;
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    clear();
    sessions.dispose();
  }
}
