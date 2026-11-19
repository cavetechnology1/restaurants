import 'cloud_commercial_status.dart';
import 'cloud_native_profile.dart';
import 'cloud_commercial_gateway.dart';
import 'cloud_commercial_journey.dart';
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
    this.profile = const CloudNativeProfile.development(),
    required CloudAccountsBroker broker,
    required http.Client httpClient,
    required this.prepareIntent,
    this.prepareOrganizationIntent,
    this.rotateCanceledIntent,
    this.commercialIntents,
    CloudEnrollmentAttempt? prepareEnrollmentAttempt,
    DateTime Function()? now,
  }) {
    if (!{'pos', 'restaurants'}.contains(product)) {
      throw ArgumentError('Unsupported product');
    }
    if (profile.mode == CloudNativeMode.disabled) {
      throw StateError('Cloud composition is disabled');
    }
    final target = profile.target;
    final audience = target?.publicOrigin ?? NativeCloudAccountsBroker.audience;
    final origin = Uri.parse(
      target?.publicOrigin ?? NativeCloudAccountsBroker.audience,
    );
    final issuer =
        target?.accountsOrigin ?? HttpCloudPlanGateway.accountsIssuer;
    sessions = AccountsCloudSessionProvider(
      broker: broker,
      audience: audience,
      trustedIssuer: issuer,
      clientId: 'cave-$product-native',
      now: now,
      timeout: const Duration(minutes: 2),
    );
    _now = now ?? DateTime.now;
    gateway = HttpCloudPlanGateway(
      origin: origin,
      expectedTargetBinding: profile.targetBinding,
      trustedAccountsIssuer: issuer,
      accountsAudience: audience,
      accountsClientId: 'cave-$product-native',
      sessions: sessions,
      httpClient: httpClient,
      prepareEnrollmentAttempt: prepareEnrollmentAttempt,
      now: now,
    );
    if (commercialIntents != null) {
      _commercialGateway = HttpCloudCommercialGateway(
        origin: origin,
        expectedTargetBinding: profile.targetBinding,
        trustedAccountsIssuer: issuer,
        accountsAudience: audience,
        accountsClientId: 'cave-$product-native',
        sessions: sessions,
        httpClient: httpClient,
        now: now,
      );
    }
  }
  final String product;
  final CloudNativeProfile profile;
  final Future<CloudInstallationIntent> Function(String organization)
  prepareIntent;
  final Future<CloudOrganizationIntent> Function(String name)?
  prepareOrganizationIntent;
  final Future<CloudInstallationIntent> Function(CloudProductBinding binding)?
  rotateCanceledIntent;
  final Future<CloudCommercialIntentStore> Function(CloudCommercialScope scope)?
  commercialIntents;
  late final DateTime Function() _now;
  HttpCloudCommercialGateway? _commercialGateway;
  CloudCommercialJourney? commercial;
  String? boundActor, boundRole;
  late final AccountsCloudSessionProvider sessions;
  late final HttpCloudPlanGateway gateway;
  CloudPlanJourney? plans;
  String? boundOrganization, boundOrganizationName;
  void clearPlans() {
    _generation++;
    plans?.dispose();
    plans = null;
    commercial?.dispose();
    commercial = null;
    boundActor = null;
    boundRole = null;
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
          (commercialIntents != null
                  ? {'owner', 'billing', 'viewer'}
                  : {'owner', 'billing'})
              .contains(r['role']),
    );
    if (!allowed) return false;
    _busy = true;
    clearPlans();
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
      Map<String, Object?>? context;
      if (commercialIntents != null) {
        context = await gateway.installationContext(
          product: product,
          organization: organization,
          instance: intent.binding.instance,
          isCurrent: current,
        );
        if (!current() || context['state'] == 'revoked') return false;
      }
      if (context == null || context['state'] == 'unbound') {
        if (context != null && context['role'] == 'viewer') return false;
        final originalActor = context?['actor'];
        await gateway.bindInstallation(
          product: product,
          organization: organization,
          instance: intent.binding.instance,
          key: intent.key,
          acknowledged: true,
          isCurrent: current,
        );
        if (!current()) return false;
        if (context != null) {
          context = await gateway.installationContext(
            product: product,
            organization: organization,
            instance: intent.binding.instance,
            isCurrent: current,
          );
          if (!current() ||
              context['actor'] != originalActor ||
              context['state'] != 'bound') {
            return false;
          }
        }
      }
      if (!current()) return false;
      final store = commercialIntents;
      CloudCommercialJourney? nextCommercial;
      if (store != null && context != null) {
        if (context['state'] != 'bound') return false;
        final scope = CloudCommercialScope(
          actor: context['actor'] as String,
          targetBinding: profile.targetBinding,
          role: context['role'] as String,
          organization: organization,
          product: product,
          instance: intent.binding.instance,
        );
        final intents = await store(scope).timeout(const Duration(seconds: 8));
        if (!current()) return false;
        nextCommercial = CloudCommercialJourney(
          scope: scope,
          gateway: _commercialGateway!,
          intents: intents,
          now: _now,
        );
      }
      if (!current()) {
        nextCommercial?.dispose();
        return false;
      }
      plans = CloudPlanJourney(binding: intent.binding, gateway: gateway);
      commercial = nextCommercial;
      boundActor = context?['actor'] as String?;
      boundRole =
          context?['role'] as String? ??
          organizations.firstWhere(
                (r) => r['organization'] == organization,
              )['role']
              as String;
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
