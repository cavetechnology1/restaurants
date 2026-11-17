import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'web_order_projection_client.dart';
import 'web_order_projection_session.dart';
import 'web_order_projection_store.dart';
import 'economic_order_guard.dart';
import 'package:cave_restaurants/core/utils/catalog_pricing.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';

import 'dart:async';
import 'dart:convert';
import 'sale_return_service.dart';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show ConflictAlgorithm, DatabaseExecutor;
import 'package:cave_restaurants/core/utils/cloud_image.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';
import 'package:cave_restaurants/core/services/review_link.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/core/utils/deleted_orders.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:cave_restaurants/core/utils/shop_notifications.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/services/platform_theme.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/core/models/referral.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/services/purchase_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:cave_restaurants/core/services/exact_wire_intent.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';

part 'cloud_sync_expenses.dart';
part 'cloud_sync_purchases.dart';
part 'cloud_sync_kitchen.dart';
part 'cloud_sync_notifications.dart';
part 'cloud_sync_expiry.dart';
part 'cloud_sync_addons.dart';
part 'cloud_sync_orders_reconciliation.dart';
part 'cloud_sync_stock_counts.dart';
part 'cloud_sync_billing_attempts.dart';
part 'cloud_sync_returns.dart';
part 'cloud_sync_projection.dart';

// ── Public result / status types ────────────────────────────────────────────

/// Progress callback: `onProgress(current, total)`.
typedef SyncProgressCallback = void Function(int current, int total);

/// Holds last sync timestamps and pending upload count.
class CloudSyncStatus {
  const CloudSyncStatus({
    this.lastProductSync,
    this.lastCustomerSync,
    this.lastCurrencySync,
    this.lastCategorySync,
    this.lastBrandSync,
    this.lastOrderPush,
    this.lastOrderSync,
    this.pendingCount = 0,
    this.lastFullSync,
    this.failures = const {},
    this.hasOrderReview = false,
  });

  final DateTime? lastProductSync;
  final DateTime? lastCustomerSync;
  final DateTime? lastCurrencySync;
  final DateTime? lastCategorySync;
  final DateTime? lastBrandSync;
  final DateTime? lastOrderPush;
  final DateTime? lastOrderSync;
  final int pendingCount;
  final DateTime? lastFullSync;
  final Map<String, String> failures;
  final bool hasOrderReview;
}

/// A shop the authenticated user has access to.
class CloudSyncShop {
  const CloudSyncShop({required this.shopId, required this.name, this.logoUrl});
  final String shopId;
  final String name;
  final String? logoUrl;
}

/// The linked shop's subscription (the `subscriptions` collection - the
/// same one mobile and web show). Everything is a feature of it: the
/// desktop app (DESKTOP_POS), desktop sync (DESKTOP_SYNC), the online store.
/// Cave's servers couldn't be reached at all (no internet, timeout...).
class CloudUnreachable implements Exception {
  const CloudUnreachable();
  static const code = 'NETWORK_UNAVAILABLE';
  @override
  String toString() => code;
}

/// How the signed-in Cave account signs in, and when: for the Account page.
class AccountIdentity {
  const AccountIdentity({
    this.providers = const [],
    this.emailVerified = false,
    this.createdAt,
    this.lastLoginAt,
  });

  /// "google.com", "password", ...
  final List<String> providers;
  final bool emailVerified;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;

  bool get usesGoogle => providers.contains('google.com');
  bool get usesPassword => providers.contains('password');

  static DateTime? _ms(Object? v) {
    final n = int.tryParse('${v ?? ''}');
    return n == null || n <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(n);
  }

  factory AccountIdentity.fromLookup(Map<String, dynamic> user) =>
      AccountIdentity(
        providers: [
          for (final p in (user['providerUserInfo'] as List? ?? const []))
            if (p is Map && p['providerId'] is String)
              p['providerId'] as String,
        ],
        emailVerified: user['emailVerified'] == true,
        createdAt: _ms(user['createdAt']),
        lastLoginAt: _ms(user['lastLoginAt']),
      );
}

class ShopSubscription {
  const ShopSubscription({
    required this.planId,
    required this.planName,
    required this.status,
    this.endDate,
    this.features = const [],
    this.addons = const [],
    this.entitlementVersion = 1,
  });
  final String planId;
  final String planName;
  final String status; // active | grace | expired | cancelled ...
  final DateTime? endDate;
  final List<String> features;

  /// Add-ons running on top of the plan (already part of [features]).
  final List<RunningAddon> addons;

  /// 1 for plans made before capacity profiles (they only honour product and customer limits).
  final int entitlementVersion;

  bool get isActive => status == 'active' || status == 'grace';
}

/// One payment for the linked shop's subscription.
class ShopPayment {
  const ShopPayment({
    required this.id,
    required this.amount,
    required this.currency,
    required this.status,
    required this.method,
    this.description,
    this.planId,
    this.createdAt,
    this.paidAt,
    this.originalAmount,
    this.discountAmount,
    this.discountCode,
    this.externalId,
  });
  final String id;
  final double amount;

  /// The Whish payment reference, for checking an unfinished Whish payment.
  final String? externalId;

  /// Plan price before a discount code, when one was used.
  final double? originalAmount;
  final double? discountAmount;
  final String? discountCode;
  final String currency;
  final String
  status; // pending | paid | failed | rejected | refunded | cancelled
  final String method; // whish | cash | free | admin ...
  final String? description;
  final String? planId;
  final DateTime? createdAt;
  final DateTime? paidAt;
}

/// A plan the owner can buy for their shop, from the `plans` catalog.
/// The regular price, only when it is above the price (a discount to show).
double? _regularPrice(double? regular, double price) =>
    regular != null && regular > price ? regular : null;

class ShopPlanOption {
  const ShopPlanOption({
    required this.id,
    required this.name,
    required this.price,
    required this.currency,
    required this.billingCycle,
    required this.tier,
    this.nameAr,
    this.regularPrice,
    this.features = const [],
    this.productLimit,
    this.customerLimit,
    this.isTrial = false,
    this.allowancePlan = const {},
    this.imageUrl,
    this.includedAddons = const [],
    this.featureDescriptions = const [],
    this.featureDescriptionsAr = const [],
  });

  /// The plan's own short lines (English and Arabic) for its card.
  final List<String> featureDescriptions;
  final List<String> featureDescriptionsAr;

  /// Optional artwork for the plan (an absolute https address).
  final String? imageUrl;

  /// The add-ons the plan is made of.
  final List<IncludedAddonRef> includedAddons;

  /// A one-time free trial (each shop can use it once).
  final bool isTrial;

  bool get isFree => price <= 0;

  final String id;
  final String name;
  final String? nameAr;
  final double price;

  /// The regular price a discounted plan is shown against (display only).
  final double? regularPrice;
  final String currency;
  final String billingCycle;
  final String tier;
  final List<String> features;
  final Map<String, dynamic> allowancePlan;

  /// null means unlimited (matches the 0/null/-1 = unlimited convention).
  final int? productLimit;
  final int? customerLimit;
}

/// Result of looking up (or linking/creating) the signed-in owner's shops.
class CloudSyncLinkResult {
  const CloudSyncLinkResult({required this.success, this.error, this.shops});

  final bool success;
  final String? error;

  /// Non-null when the user must select which shop to link.
  final List<CloudSyncShop>? shops;

  bool get needsShopSelection => shops != null && shops!.isNotEmpty;
}

/// Result returned by each sync / push operation.
class CloudSyncResult {
  const CloudSyncResult({
    required this.success,
    this.count = 0,
    this.error,
    this.failures = const {},
    this.pendingCount = 0,
  });
  final bool success;
  final int count;
  final String? error;
  final Map<String, String> failures;
  final int pendingCount;
}

class CloudSyncActivity {
  const CloudSyncActivity({
    this.running = false,
    this.step = 0,
    this.total = 0,
    this.label = 'syncInProgress',
    this.result,
  });
  final bool running;
  final int step;
  final int total;
  final String label;
  final CloudSyncResult? result;
}

/// Preview of what linking to a given shop would mean for this device's
/// local catalog, computed *before* actually linking (see
/// [CloudSyncService.previewLinkMigration]) so the owner can be told up
/// front - not discover it as a silent partial failure later - when their
/// local product/customer count already exceeds what the shop's plan
/// allows online.
class LinkMigrationPreview {
  const LinkMigrationPreview({
    required this.localProducts,
    required this.localCustomers,
    required this.productLimit,
    required this.customerLimit,
  });

  final int localProducts;
  final int localCustomers;

  /// null means unlimited (matches the 0/null/-1 = unlimited convention
  /// used everywhere else this session).
  final int? productLimit;
  final int? customerLimit;

  bool get productsOverLimit =>
      productLimit != null && localProducts > productLimit!;
  bool get customersOverLimit =>
      customerLimit != null && localCustomers > customerLimit!;
  bool get anyOverLimit => productsOverLimit || customersOverLimit;
}

/// Result of pushing a single product/customer to Firestore - distinguishes
/// "blocked because the shop is at its plan's limit" (a real, expected
/// outcome the caller needs to react to differently - e.g. roll back a
/// local insert and tell the cashier) from any other failure (network,
/// auth, etc., where leaving the record locally pending for a later retry
/// is the right move).
class CloudPushResult {
  const CloudPushResult._(this.success, this.limitReached, this.cloudId);
  const CloudPushResult.ok(String cloudId) : this._(true, false, cloudId);
  const CloudPushResult.limitReached() : this._(false, true, null);
  const CloudPushResult.failed() : this._(false, false, null);

  final bool success;
  final bool limitReached;
  final String? cloudId;
}

class CloudCallableException implements Exception {
  const CloudCallableException(
    this.message, {
    this.reason,
    this.details = const {},
  });
  final String message;
  final String? reason;
  final Map<String, dynamic> details;
  @override
  String toString() =>
      'Exception: ${reason == null ? '' : '$reason: '}$message';
}

// ── Service ──────────────────────────────────────────────────────────────────

/// Manages the optional cloud sync feature between the POS (SQLite) and
/// Firestore (restaurants-unconfigured project) using the Firebase REST APIs.
///
/// Cloud credentials use OS secure storage; the SQLite database and local staff unlock remain independent.
class CloudSyncService {
  Future<bool> verifyReturnProtocol() => _verifyReturnProtocol();
  Future<bool> hasVerifiedReturnProtocol() => _hasVerifiedReturnProtocol();
  Future<Map<String, dynamic>> callReturnFunction(
    String name,
    Map<String, dynamic> data,
  ) => _returnCall(name, data);
  static const useCentralAccounts = bool.fromEnvironment(
    'CAVE_ACCOUNTS_ENABLED',
    defaultValue: false,
  );
  // Source-only opt-in. Native sign-in is not approval for profile reads.
  static const useCanonicalProfiles = bool.fromEnvironment(
    'CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED',
    defaultValue: false,
  );
  CloudSyncService({
    CaveAccountsClient? accountsClient,
    bool? centralAccounts,
    bool? canonicalProfiles,
    CanonicalAccountProfileClient? canonicalProfileClient,
    SecretStore? secretStore,
  }) : _canonicalProfilesEnabled = canonicalProfiles ?? useCanonicalProfiles,
       _canonicalProfileClient = canonicalProfileClient,
       _accountsOverride = accountsClient,
       _secretsOverride = secretStore,
       _centralAccountsEnabled = centralAccounts ?? useCentralAccounts;
  final bool _canonicalProfilesEnabled;
  final CanonicalAccountProfileClient? _canonicalProfileClient;
  Stream<String> get accountProfileInvalidations =>
      CaveAccountsClient.sessionChanges;

  /// Read-only native projection. Never substitutes legacy Auth/users fields.
  Future<CanonicalAccountProfile?> fetchCanonicalAccountProfile() async {
    if (!PosProductBoundary.legacyShopsEnabled ||
        !_centralAccountsEnabled ||
        !_canonicalProfilesEnabled) {
      return null;
    }
    final generation = _accountsGeneration;
    try {
      // Profile reads do not renew tokens or extend a session. The relay and
      // fresh own-session receipt re-prove the existing product bearer.
      final revision = CaveAccountsClient.sessionRevisionFor(_projectId);
      Future<CloudSession?> current() async {
        final session = await _accounts.restore();
        if (session == null ||
            session.projectId != _projectId ||
            await _prefs.getString('cloud_central_product_uid') !=
                session.productUid) {
          return null;
        }
        final shop = await getLinkedShopId();
        if (shop != null &&
            await _prefs.getString('cloud_central_shop_id') != shop) {
          return null;
        }
        return generation == _accountsGeneration &&
                revision == CaveAccountsClient.sessionRevisionFor(_projectId)
            ? session
            : null;
      }

      return await (_canonicalProfileClient ?? CanonicalAccountProfileClient())
          .read(currentSession: current);
    } catch (_) {
      return null;
    }
  }

  final CaveAccountsClient? _accountsOverride;
  final SecretStore? _secretsOverride;
  final bool _centralAccountsEnabled;
  DateTime? _admissionExpires;
  int _accountsGeneration = 0;
  static int _legacyCredentialsGeneration = 0;
  int? _pairingCredentialsGeneration;
  int? _committedAccountsGeneration;
  late final CaveAccountsClient _accounts =
      _accountsOverride ??
      CaveAccountsClient(
        accountsOrigin: Uri.https('disabled.invalid'),
        productExchange: Uri.https(
          'disabled.invalid',
          '/api/auth/cave/native-exchange',
        ),
        clientId: 'cave-restaurants-desktop',
        productProjectId: _projectId,
        firebaseApiKey: _apiKey,
        beforeAccountSwitch: (oldUid, newUid) async {
          // Business rows currently share one local shop. Never relabel them under another owner.
          throw const CaveAuthException('account_switch_requires_review');
        },
      );

  Future<({bool success, String? error})> signInWithAccounts({
    String language = 'en',
  }) async {
    if (!PosProductBoundary.legacyShopsEnabled || !_centralAccountsEnabled) {
      return (success: false, error: 'central_sign_in_unavailable');
    }
    final generation = ++_accountsGeneration;
    final legacyGeneration = ++_legacyCredentialsGeneration;
    final legacyRevision = await _prefs.getString(
      SecretStore.credentialRevisionKey,
    );
    CloudSession? attempt;
    try {
      final priorUid = await _prefs.getString('cloud_central_product_uid');
      final linkedShop = await getLinkedShopId();
      final priorShopBinding = await _prefs.getString('cloud_central_shop_id');
      String? legacyUid;
      if ((priorUid == null || priorUid.isEmpty) && linkedShop != null) {
        // Dedicated migration proof; never use decoded JWT/email as identity,
        // and never persist a refreshed proof token to the legacy database.
        legacyUid = await _proveLegacyProductUid();
        if (legacyUid == null) {
          throw const CaveAuthException('existing_shop_requires_review');
        }
      }
      if (generation != _accountsGeneration) {
        throw const CaveAuthException('sign_in_cancelled');
      }
      attempt = await _accounts.signInDesktop(language: language);
      if (generation != _accountsGeneration) {
        throw const CaveAuthException('sign_in_cancelled');
      }
      if (priorUid != null &&
          priorUid.isNotEmpty &&
          priorUid != attempt.productUid) {
        throw const CaveAuthException('account_switch_requires_review');
      }
      if (legacyUid != null && legacyUid != attempt.productUid) {
        throw const CaveAuthException('account_switch_requires_review');
      }
      if (attempt.email == null || attempt.email!.isEmpty) {
        throw const CaveAuthException('identity_lookup_failed');
      }
      // A browser exchange alone is not proof that this product's session
      // lease is admitted. Fail before committing the local account binding.
      final lease = await _accounts.admissionLease(attempt);
      if (generation != _accountsGeneration) {
        throw const CaveAuthException('sign_in_cancelled');
      }
      if (linkedShop != null) {
        final fields = await _getDoc('shops/$linkedShop', attempt.idToken);
        final shop = fields == null ? null : decodeFirestoreFields(fields);
        final admins = shop?['adminIds'] as List? ?? [];
        if (shop == null ||
            (shop['ownerId'] != attempt.productUid &&
                !admins.contains(attempt.productUid))) {
          throw const CaveAuthException('existing_shop_requires_review');
        }
      }
      await _db.db.transaction((tx) async {
        Future<String?> value(String key) async =>
            (await tx.query(
                  'app_settings',
                  where: 'key=?',
                  whereArgs: [key],
                )).firstOrNull?['value']
                as String?;
        final currentShop = await value(_kShopId);
        if (generation != _accountsGeneration ||
            legacyGeneration != _legacyCredentialsGeneration ||
            await value(SecretStore.credentialRevisionKey) != legacyRevision ||
            await value('cloud_central_product_uid') != priorUid ||
            (currentShop?.isNotEmpty == true ? currentShop : null) !=
                linkedShop ||
            await value('cloud_central_shop_id') != priorShopBinding) {
          throw const CaveAuthException('sign_in_cancelled');
        }
        for (final entry
            in {
              'cloud_central_product_uid': attempt!.productUid,
              if (linkedShop != null) 'cloud_central_shop_id': linkedShop,
              _kEmail: attempt.email!,
              SecretStore.legacyRetiredKey: 'true',
              SecretStore.sessionDisabledKey: 'true',
              SecretStore.credentialRevisionKey: const Uuid().v4(),
            }.entries) {
          await tx.insert('app_settings', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          if (generation != _accountsGeneration ||
              legacyGeneration != _legacyCredentialsGeneration) {
            throw const CaveAuthException('sign_in_cancelled');
          }
        }
      });
      _committedAccountsGeneration = generation;
      if (generation != _accountsGeneration) {
        throw const CaveAuthException('sign_in_cancelled');
      }
      _admissionExpires =
          lease; // ID token refresh never extends the product lease.
      return (success: true, error: null);
    } catch (_) {
      if (attempt != null) await _accounts.discardSession(attempt);
      if (_committedAccountsGeneration == generation) {
        _committedAccountsGeneration = null;
      }
      return (success: false, error: 'central_sign_in_required');
    }
  }

  Future<void> cancelAccountsSignIn() async {
    _accountsGeneration++;
    await _accounts.cancelSignIn();
  }

  Future<String?> _proveLegacyProductUid() async {
    Future<String?> lookup(String token) async {
      final response = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:lookup?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'idToken': token}),
      );
      if (response.statusCode != 200) {
        if (response.statusCode == 400) return null;
        throw const CaveAuthException('legacy_identity_proof_required');
      }
      final users = (jsonDecode(response.body) as Map)['users'] as List?;
      if (users?.length != 1 || (users!.single as Map)['disabled'] == true) {
        return null;
      }
      final uid = (users.single as Map)['localId'];
      return uid is String && uid.isNotEmpty ? uid : null;
    }

    final oldId = await _secrets.migrationProof(_kIdToken);
    if (oldId?.isNotEmpty == true) {
      final uid = await lookup(oldId!);
      if (uid != null) return uid;
    }
    final refresh = await _secrets.migrationProof(_kRefreshToken);
    if (refresh?.isNotEmpty != true) return null;
    final response = await _post(
      Uri.parse(_tokenUrl),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'grant_type': 'refresh_token', 'refresh_token': refresh!},
    );
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body) as Map;
    final token = data['id_token'];
    if (token is! String || token.isEmpty) return null;
    final uid = await lookup(token);
    return uid != null && uid == data['user_id'] ? uid : null;
  }

  static final shopSettingsRevision = ValueNotifier<int>(0);
  static final activity = ValueNotifier(const CloudSyncActivity());
  static Future<CloudSyncResult>? _fullSyncInFlight;
  static bool get fullSyncRunning => _fullSyncInFlight != null;

  Future<DateTime?> getLastFullSync() async =>
      DateTime.tryParse(await _prefs.getString('cloud_last_full_sync') ?? '');

  Future<Map<String, String>> getSyncFailures() async {
    final raw = await _prefs.getString('cloud_sync_failures');
    if (raw == null || raw.isEmpty) return {};
    return Map<String, String>.from(jsonDecode(raw) as Map);
  }

  // ── Firebase REST API constants (restaurants-unconfigured project) ──────────────────────
  static const _apiKey = 'RESTAURANTS_FIREBASE_NOT_CONFIGURED';
  static const _projectId = 'restaurants-unconfigured';

  static const _authUrl =
      'https://disabled.invalid/v1/accounts:signInWithPassword?key=$_apiKey';
  static const _tokenUrl =
      'https://disabled.invalid/v1/token?key=$_apiKey';
  static const _firestoreBase =
      'https://disabled.invalid/v1/projects/$_projectId/databases/(default)/documents';
  static const _functionsBase =
      'https://disabled.invalid';

  // ── Network helpers ──────────────────────────────────────────────────────
  // Every REST call in this file goes through these instead of calling
  // package:http directly, so a hung connection fails fast instead of
  // blocking indefinitely - previously only one call site (out of ~50) had
  // its own explicit timeout.
  static const _networkTimeout = Duration(seconds: 15);

  /// The `updateMask` query for a PATCH that should change only
  /// [fieldPaths]. Without one Firestore replaces the whole document,
  /// erasing every field this app doesn't send: product photos and
  /// variations, the Arabic name, anything added on the web or mobile.
  /// A path listed here but missing from the body is deleted.
  @visibleForTesting
  static String updateMaskQuery(Iterable<String> fieldPaths) => fieldPaths
      .map((path) => 'updateMask.fieldPaths=${Uri.encodeQueryComponent(path)}')
      .join('&');

  /// Every request goes through [_send]: a timeout, and any failure to
  /// reach Cave at all (no internet, DNS, timeout, connection reset)
  /// becomes one [CloudUnreachable] - whose text, NETWORK_UNAVAILABLE, the
  /// app shows as "no internet" in the owner's language instead of a raw
  /// socket error.
  ///
  /// Where Google is blocked, [ApiRoute.route] sends each request through
  /// Cave's proxy instead (it's applied by the helpers below).
  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    Duration timeout = _networkTimeout,
  }) async {
    if (!PosProductBoundary.legacyShopsEnabled) {
      throw StateError('LEGACY_SHOPS_INTEGRATION_DISABLED');
    }
    try {
      return await request().timeout(timeout);
    } on TimeoutException {
      throw const CloudUnreachable();
    } on SocketException {
      throw const CloudUnreachable();
    } on http.ClientException {
      throw const CloudUnreachable();
    } on HandshakeException {
      throw const CloudUnreachable();
    }
  }

  Future<http.Response> _get(Uri url, {Map<String, String>? headers}) =>
      _send(() => http.get(ApiRoute.route(url), headers: headers));

  Future<http.Response> _post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _send(
    () => http.post(
      ApiRoute.route(url),
      headers: headers,
      body: body,
      encoding: encoding,
    ),
  );

  Future<http.Response> _patch(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _send(
    () => http.patch(
      ApiRoute.route(url),
      headers: headers,
      body: body,
      encoding: encoding,
    ),
  );

  Future<http.Response> _delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
  }) => _send(
    () => http.delete(
      ApiRoute.route(url),
      headers: headers,
      body: body,
      encoding: encoding,
    ),
  );

  // ── SQLite preference keys ─────────────────────────────────────────────────
  static const _kEmail = 'cloud_sync_email';
  static const _kShopId = 'cloud_sync_shop_id';
  static const _kShopName = 'cloud_sync_shop_name';
  static const _kLogoUrl = 'cloud_sync_logo_url';
  static const _kEnabled = 'cloud_sync_enabled';
  static const _kIdToken = 'cloud_sync_id_token';
  static const _kRefreshToken = 'cloud_sync_refresh_token';
  static const _kTokenExpiry = 'cloud_sync_token_expiry';
  static const _kLastProductSync = 'cloud_sync_last_product_sync';
  static const _kLastCustomerSync = 'cloud_sync_last_customer_sync';
  static const _kLastOrderPush = 'cloud_sync_last_order_push';
  static const _kLastCurrencySync = 'cloud_sync_last_currency_sync';
  static const _kLastCategorySync = 'cloud_sync_last_category_sync';
  static const _kLastBrandSync = 'cloud_sync_last_brand_sync';
  static const _kLastOrderSync = 'cloud_sync_last_order_sync';
  static const _kWalkInCustomerId = 'cloud_sync_walk_in_customer_id';

  final _db = AppDatabase.instance;
  final _prefs = PreferencesService();
  // Sign-in tokens live in the operating system's secret storage, not in the
  // database that backups copy.
  late final _secrets =
      _secretsOverride ??
      SecretStore(prefs: _prefs, allowLegacyFallback: !_centralAccountsEnabled);

  // ── Account linking ────────────────────────────────────────────────────────

  /// Signs in via Firebase Auth REST API and stores the resulting tokens.
  /// Never touches cloud_sync_enabled: signing in, and choosing a shop
  /// (linkShop), must never switch data syncing on - only enableSync does,
  /// and only when the shop's plan includes DESKTOP_SYNC.
  Future<({bool success, String? error, String? uid})>
  _authenticateAndStoreTokens(String email, String password) async {
    if ((await _prefs.getString('cloud_central_product_uid'))?.isNotEmpty ==
        true) {
      return (success: false, error: 'central_sign_in_required', uid: null);
    }
    final generation = ++_legacyCredentialsGeneration;
    final revision = await _prefs.getString(SecretStore.credentialRevisionKey);
    try {
      debugPrint('[CloudSync] auth: calling Firebase Auth REST API');

      final authRes = await _post(
        Uri.parse(_authUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'returnSecureToken': true,
        }),
      );

      debugPrint('[CloudSync] auth: status=${authRes.statusCode}');

      if (authRes.statusCode != 200) {
        final body = jsonDecode(authRes.body) as Map<String, dynamic>;
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        debugPrint('[CloudSync] auth: error code=$code');
        return (success: false, error: _friendlyAuthError(code), uid: null);
      }

      final authData = jsonDecode(authRes.body) as Map<String, dynamic>;
      final idToken = authData['idToken'] as String;
      final refreshToken = authData['refreshToken'] as String;
      final uid = authData['localId'] as String;
      final expiresIn =
          int.tryParse(authData['expiresIn'] as String? ?? '3600') ?? 3600;
      debugPrint('[CloudSync] auth: OK uid=$uid');

      final expiry = DateTime.now().add(Duration(seconds: expiresIn));
      await _secrets.storeSession(
        idToken: idToken,
        refreshToken: refreshToken,
        shouldAccept: () => generation == _legacyCredentialsGeneration,
        expectedRevision: revision,
        requireUnchangedRevision: true,
        metadata: {_kEmail: email, _kTokenExpiry: expiry.toIso8601String()},
      );

      return (success: true, error: null, uid: uid);
    } catch (e, st) {
      debugPrint('[CloudSync] auth: error $e\n$st');
      return (success: false, error: e.toString(), uid: null);
    }
  }

  /// Signs in to the owner's Cave account without choosing a shop or
  /// turning anything on - see Account > "Your shop" for the next step.
  Future<({bool success, String? error})> signIn(
    String email,
    String password,
  ) async {
    if (_centralAccountsEnabled) {
      return (success: false, error: 'central_sign_in_required');
    }
    final result = await _authenticateAndStoreTokens(email, password);
    if (result.success) {
      await ensureUserProfile();
      await refreshRegistration();
    }
    return (success: result.success, error: result.error);
  }

  /// Makes sure the signed-in account has its Cave profile (users/{uid}),
  /// created with the same defaults the web gives a new owner - so an
  /// owner who only ever signs in here is a normal Cave user everywhere.
  /// Never changes an existing profile. Best effort: sign-in doesn't fail
  /// on it.
  Future<void> ensureUserProfile() async {
    try {
      final token = await _getValidToken();
      final uid = token == null ? null : uidFromIdToken(token);
      if (token == null || uid == null) return;
      final headers = {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      };
      final existing = await _get(
        Uri.parse('$_firestoreBase/users/$uid'),
        headers: headers,
      );
      if (existing.statusCode != 404) return;
      final profile = await fetchAccountProfile();
      final email = await getLinkedEmail() ?? '';
      final now = DateTime.now();
      final data = <String, dynamic>{
        'email': email,
        'displayName':
            (profile.displayName?.isNotEmpty ?? false)
                ? profile.displayName
                : email,
        'photoURL': profile.photoUrl ?? '',
        'role': 'shop_owner',
        'shopLimit': 3,
        'createdAt': now,
        'updatedAt': now,
      };
      // currentDocument.exists=false: never overwrites a profile created
      // in the meantime (e.g. by the web).
      final res = await _patch(
        Uri.parse('$_firestoreBase/users/$uid?currentDocument.exists=false'),
        headers: headers,
        body: jsonEncode({'fields': encodeFirestoreFields(data)}),
      );
      debugPrint('[CloudSync] ensureUserProfile: ${res.statusCode}');
    } catch (e) {
      debugPrint('[CloudSync] ensureUserProfile: error $e');
    }
  }

  /// Sends a Firebase Auth password-reset email via the Identity Toolkit
  /// REST API (`accounts:sendOobCode`) - the same call web/mobile make
  /// through the SDK's sendPasswordResetEmail, just without the SDK. Works
  /// whether or not the caller is currently signed in on this device.
  Future<({bool success, String? error})> sendAccountPasswordReset(
    String email,
  ) async {
    if (_centralAccountsEnabled) {
      return (success: false, error: 'manage_security_in_accounts');
    }
    try {
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:sendOobCode?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'requestType': 'PASSWORD_RESET', 'email': email}),
      );
      if (res.statusCode != 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        return (success: false, error: _friendlyAuthError(code));
      }
      return (success: true, error: null);
    } catch (e) {
      debugPrint('[CloudSync] sendAccountPasswordReset: error $e');
      return (success: false, error: e.toString());
    }
  }

  /// Changes the signed-in account's password: re-authenticates with the
  /// current password first (so this can't be used to hijack a session
  /// left logged in on a shared machine), then updates it via
  /// `accounts:update`. Firebase invalidates previously-issued tokens on a
  /// password change, so the fresh idToken/refreshToken it returns are
  /// stored right away - otherwise every subsequent call on this device
  /// would start failing with an expired-token error.
  Future<({bool success, String? error})> changeAccountPassword({
    required String email,
    required String currentPassword,
    required String newPassword,
  }) async {
    if (_centralAccountsEnabled) {
      return (success: false, error: 'manage_security_in_accounts');
    }
    final reauth = await _authenticateAndStoreTokens(email, currentPassword);
    if (!reauth.success) {
      return (success: false, error: reauth.error);
    }
    final generation = _legacyCredentialsGeneration;
    final revision = await _prefs.getString(SecretStore.credentialRevisionKey);
    try {
      final idToken = (await _getValidToken())!;
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:update?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'idToken': idToken,
          'password': newPassword,
          'returnSecureToken': true,
        }),
      );
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        return (success: false, error: _friendlyAuthError(code));
      }
      final newIdToken = body['idToken'] as String?;
      final newRefreshToken = body['refreshToken'] as String?;
      final expiresIn =
          int.tryParse(body['expiresIn'] as String? ?? '3600') ?? 3600;
      if (newIdToken != null || newRefreshToken != null) {
        final pairId = newIdToken ?? await _secrets.get(_kIdToken);
        final pairRefresh =
            newRefreshToken ?? await _secrets.get(_kRefreshToken);
        if (pairId == null || pairRefresh == null) {
          throw StateError('secure_storage_unavailable');
        }
        await _secrets.storeSession(
          idToken: pairId,
          refreshToken: pairRefresh,
          shouldAccept: () => generation == _legacyCredentialsGeneration,
          expectedRevision: revision,
          requireUnchangedRevision: true,
          metadata: {
            _kTokenExpiry:
                DateTime.now()
                    .add(Duration(seconds: expiresIn))
                    .toIso8601String(),
          },
        );
      }
      return (success: true, error: null);
    } catch (e) {
      debugPrint('[CloudSync] changeAccountPassword: error $e');
      return (success: false, error: e.toString());
    }
  }

  /// Fetches the signed-in account's own profile (display name/photo) via
  /// `accounts:lookup` - there's no local cache for this the way email is
  /// cached, since it can be edited from web/mobile too and should read
  /// fresh each time the Account tab opens.
  Future<({bool success, String? displayName, String? photoUrl, String? error})>
  fetchAccountProfile() async {
    final token = await _getValidToken();
    if (token == null) {
      return (
        success: false,
        displayName: null,
        photoUrl: null,
        error: 'Please sign in first.',
      );
    }
    try {
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:lookup?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'idToken': token}),
      );
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        return (
          success: false,
          displayName: null,
          photoUrl: null,
          error: _friendlyAuthError(code),
        );
      }
      final users = body['users'] as List<dynamic>?;
      final user =
          (users != null && users.isNotEmpty)
              ? users.first as Map<String, dynamic>
              : null;
      return (
        success: true,
        displayName: user?['displayName'] as String?,
        photoUrl: user?['photoUrl'] as String?,
        error: null,
      );
    } catch (e) {
      debugPrint('[CloudSync] fetchAccountProfile: error $e');
      return (
        success: false,
        displayName: null,
        photoUrl: null,
        error: e.toString(),
      );
    }
  }

  /// How the account signs in, when it was made and when it last signed in
  /// (`accounts:lookup`). Null when signed out or offline.
  Future<AccountIdentity?> fetchAccountIdentity() async {
    try {
      final token = await _getValidToken();
      if (token == null) return null;
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:lookup?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'idToken': token}),
      );
      if (res.statusCode != 200) return null;
      final users =
          (jsonDecode(res.body) as Map<String, dynamic>)['users'] as List?;
      if (users == null || users.isEmpty) return null;
      return AccountIdentity.fromLookup(
        Map<String, dynamic>.from(users.first as Map),
      );
    } catch (_) {
      return null;
    }
  }

  /// Updates the signed-in account's display name via `accounts:update`.
  /// Unlike a password change, this does not invalidate existing tokens.
  Future<({bool success, String? error})> updateAccountDisplayName(
    String displayName,
  ) async {
    final token = await _getValidToken();
    if (token == null) {
      return (success: false, error: 'Please sign in first.');
    }
    try {
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:update?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'idToken': token, 'displayName': displayName}),
      );
      if (res.statusCode != 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        return (success: false, error: _friendlyAuthError(code));
      }
      return (success: true, error: null);
    } catch (e) {
      debugPrint('[CloudSync] updateAccountDisplayName: error $e');
      return (success: false, error: e.toString());
    }
  }

  /// The signed-in account's profile as the web's My Account page keeps it
  /// (Firestore users/{uid}): name in both languages, phone and photo.
  /// Online only.
  Future<({Map<String, dynamic>? user, String? error})>
  fetchAccountDetails() async {
    try {
      final token = await _getValidToken();
      final uid = token == null ? null : uidFromIdToken(token);
      if (token == null || uid == null) {
        return (user: null, error: 'Please sign in first.');
      }
      final res = await _get(
        Uri.parse('$_firestoreBase/users/$uid'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (res.statusCode == 404) {
        return (user: <String, dynamic>{}, error: null);
      }
      if (res.statusCode != 200) {
        return (user: null, error: 'Could not load your account.');
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return (
        user: decodeFirestoreFields(body['fields'] as Map<String, dynamic>?),
        error: null,
      );
    } catch (e) {
      return (user: null, error: '$e');
    }
  }

  /// Saves name (both languages), phone and - when [newPhotoPath] is set -
  /// a new photo, to the account everywhere (Firebase Auth's display name
  /// and photo, and the users/{uid} profile the web and mobile show).
  /// [removePhoto] clears the photo.
  Future<({bool success, String? error})> saveAccountDetails({
    required String displayName,
    String? displayNameAr,
    String? phoneNumber,
    String? newPhotoPath,
    bool removePhoto = false,
  }) async {
    try {
      final token = await _getValidToken();
      final uid = token == null ? null : uidFromIdToken(token);
      if (token == null || uid == null) {
        return (success: false, error: 'Please sign in first.');
      }
      String? photoUrl;
      if (newPhotoPath != null) {
        photoUrl = await _uploadImage(
          newPhotoPath,
          'users/$uid/avatar_${DateTime.now().millisecondsSinceEpoch}'
          '${p.extension(newPhotoPath).toLowerCase()}',
          token,
        );
        if (photoUrl == null) {
          return (success: false, error: 'The photo could not be uploaded.');
        }
      }
      final authRes = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:update?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'idToken': token,
          'displayName': displayName,
          if (photoUrl != null) 'photoUrl': photoUrl,
          if (removePhoto && photoUrl == null) 'deleteAttribute': ['PHOTO_URL'],
        }),
      );
      if (authRes.statusCode != 200) {
        final body = jsonDecode(authRes.body) as Map<String, dynamic>;
        final code =
            (body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
        return (success: false, error: _friendlyAuthError(code));
      }
      final data = <String, dynamic>{
        'displayName': displayName,
        'displayNameAr': displayNameAr ?? '',
        'phoneNumber': phoneNumber ?? '',
        if (photoUrl != null) 'photoURL': photoUrl,
        if (removePhoto && photoUrl == null) 'photoURL': '',
        'updatedAt': DateTime.now(),
      };
      final res = await _patch(
        Uri.parse(
          '$_firestoreBase/users/$uid?${firestoreUpdateMask(data.keys)}',
        ),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'fields': encodeFirestoreFields(data)}),
      );
      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] saveAccountDetails: ${res.statusCode} ${res.body}',
        );
        return (success: false, error: 'Could not save your account.');
      }
      return (success: true, error: null);
    } catch (e) {
      return (success: false, error: '$e');
    }
  }

  // ── Device pairing (sign in via a code entered on disabled.invalid) ──

  /// Starts a device-pairing attempt: calls the (unauthenticated)
  /// createDevicePairingRequest Cloud Function for a short code to show
  /// the user. See functions/devicePairing/devicePairingFunctions.js for
  /// why this exists instead of a literal "Sign in with Google" button -
  /// this works for ANY sign-in method the web account already uses, not
  /// just Google, and needs no Google Cloud OAuth client this project
  /// doesn't have.
  Future<({bool success, String? code, String? error})>
  startDevicePairing() async {
    if (_centralAccountsEnabled) {
      return (success: false, code: null, error: 'central_sign_in_required');
    }
    _pairingCredentialsGeneration = ++_legacyCredentialsGeneration;
    try {
      final res = await _post(
        Uri.parse('$_functionsBase/createDevicePairingRequest'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'data': {}}),
      );
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        final message = (body['error'] as Map?)?['message'] as String?;
        return (
          success: false,
          code: null,
          error: message ?? 'Failed to start pairing.',
        );
      }
      final result = body['result'] as Map<String, dynamic>?;
      return (success: true, code: result?['code'] as String?, error: null);
    } catch (e) {
      debugPrint('[CloudSync] startDevicePairing: error $e');
      return (success: false, code: null, error: e.toString());
    }
  }

  /// Polls the (unauthenticated) checkDevicePairingStatus Cloud Function
  /// once. On 'completed' this also redeems the one-time custom token
  /// right away (accounts:signInWithCustomToken) and stores the resulting
  /// session exactly like _authenticateAndStoreTokens does, plus a
  /// follow-up accounts:lookup for the email (the custom-token sign-in
  /// response itself doesn't include it) - so a caller only needs to
  /// react to the returned status, the actual sign-in is already done by
  /// the time 'completed' comes back.
  Future<({String status, String? error})> pollDevicePairing(
    String code, {
    bool Function()? shouldAccept,
  }) async {
    if (_centralAccountsEnabled) {
      return (status: 'error', error: 'central_sign_in_required');
    }
    try {
      final res = await _post(
        Uri.parse('$_functionsBase/checkDevicePairingStatus'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'data': {'code': code},
        }),
      );
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        final message = (body['error'] as Map?)?['message'] as String?;
        return (
          status: 'error',
          error: message ?? 'Failed to check pairing status.',
        );
      }
      final result = body['result'] as Map<String, dynamic>?;
      final status = result?['status'] as String? ?? 'error';
      if (status != 'completed') {
        return (status: status, error: null);
      }

      final customToken = result?['customToken'] as String?;
      if (customToken == null) {
        return (status: 'error', error: 'No token returned.');
      }
      if (shouldAccept?.call() == false) {
        return (status: 'cancelled', error: null);
      }
      final signedIn = await _redeemCustomToken(
        customToken,
        shouldAccept: shouldAccept,
      );
      if (!signedIn) {
        if (shouldAccept?.call() == false) {
          return (status: 'cancelled', error: null);
        }
        return (status: 'error', error: 'Could not complete sign-in.');
      }
      return (status: 'completed', error: null);
    } catch (e) {
      debugPrint('[CloudSync] pollDevicePairing: error $e');
      return (status: 'error', error: e.toString());
    }
  }

  /// Exchanges a Firebase custom token for a real idToken/refreshToken via
  /// accounts:signInWithCustomToken, then looks up and stores the email -
  /// mirrors _authenticateAndStoreTokens's storage step exactly, since
  /// from here on this is just another way of populating the same
  /// _kEmail/_kIdToken/_kRefreshToken/_kTokenExpiry identity the rest of
  /// this file already reads.
  Future<bool> _redeemCustomToken(
    String customToken, {
    bool Function()? shouldAccept,
  }) async {
    if ((await _prefs.getString('cloud_central_product_uid'))?.isNotEmpty ==
        true) {
      return false;
    }
    final generation =
        _pairingCredentialsGeneration ?? _legacyCredentialsGeneration;
    final revision = await _prefs.getString(SecretStore.credentialRevisionKey);
    try {
      final res = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:signInWithCustomToken?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'token': customToken, 'returnSecureToken': true}),
      );
      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] _redeemCustomToken: status=${res.statusCode} body=${res.body}',
        );
        return false;
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final idToken = body['idToken'] as String?;
      final refreshToken = body['refreshToken'] as String?;
      final expiresIn =
          int.tryParse(body['expiresIn'] as String? ?? '3600') ?? 3600;
      if (idToken == null || refreshToken == null) return false;

      final lookupRes = await _post(
        Uri.parse(
          'https://disabled.invalid/v1/accounts:lookup?key=$_apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'idToken': idToken}),
      );
      if (lookupRes.statusCode == 200) {
        final lookupBody = jsonDecode(lookupRes.body) as Map<String, dynamic>;
        final users = lookupBody['users'] as List<dynamic>?;
        final email =
            (users != null && users.isNotEmpty)
                ? (users.first as Map<String, dynamic>)['email'] as String?
                : null;
        if (email == null || shouldAccept?.call() == false) return false;
        await _secrets.storeSession(
          idToken: idToken,
          refreshToken: refreshToken,
          metadata: {
            _kEmail: email,
            _kTokenExpiry:
                DateTime.now()
                    .add(Duration(seconds: expiresIn))
                    .toIso8601String(),
          },
          shouldAccept:
              () =>
                  generation == _legacyCredentialsGeneration &&
                  shouldAccept?.call() != false,
          expectedRevision: revision,
          requireUnchangedRevision: true,
        );
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[CloudSync] _redeemCustomToken: error $e');
      return false;
    }
  }

  /// Last verified cloud usage is available while offline, clearly dated.
  Future<Map<String, dynamic>?> fetchCapacity() async {
    final shopId = await getLinkedShopId();
    if (shopId == null) return null;
    try {
      final result = await _callFunction('getShopCapacity', {'shopId': shopId});
      result['checkedAt'] = DateTime.now().toUtc().toIso8601String();
      result['shopId'] = shopId;
      await _prefs.setString('cloud_capacity_cached', jsonEncode(result));
      return result;
    } catch (_) {
      final cached = await _prefs.getString('cloud_capacity_cached');
      if (cached == null || cached.isEmpty) return null;
      final result = jsonDecode(cached) as Map<String, dynamic>;
      return result['shopId'] == shopId ? result : null;
    }
  }

  /// Registers this installation without linking, syncing or publishing a shop.
  Future<bool> refreshRegistration() async {
    try {
      final service = LicenseService();
      final result = await _callFunction('getPosRegistrationToken', {
        'installationId': await service.installationId(),
      });
      return result['token'] is String &&
          await service.cacheRegistration(result['token'] as String);
    } catch (_) {
      return false;
    } // Keep the cached activation offline.
  }

  /// The linked shop's desktop license (getShopLicenseToken): a signed
  /// token describing the shop's current plan, verified offline by
  /// LicenseService. hasLicense is false when the shop's plan doesn't
  /// include the desktop app (the built-in free tier then applies).
  Future<({bool hasLicense, String? token, String? error})>
  fetchShopLicenseToken() async {
    final shopId = await getLinkedShopId();
    if (shopId == null) {
      return (hasLicense: false, token: null, error: 'No shop linked.');
    }
    try {
      final result = await _callFunction('getShopLicenseToken', {
        'shopId': shopId,
      });
      final hasLicense = result['hasLicense'] as bool? ?? false;
      return (
        hasLicense: hasLicense,
        token: hasLicense ? result['token'] as String? : null,
        error: null,
      );
    } catch (e) {
      debugPrint('[CloudSync] fetchShopLicenseToken: error $e');
      return (
        hasLicense: false,
        token: null,
        error: '$e'.replaceFirst('Exception: ', ''),
      );
    }
  }

  /// Fetches the linked shop's license and caches it if valid, or clears
  /// the cached one if the shop no longer has a plan with the desktop app.
  /// Returns false only when the server couldn't be reached (the cached
  /// license is then left as it was - offline never downgrades anyone).
  Future<bool> refreshShopLicense() async {
    final result = await fetchShopLicenseToken();
    if (result.error != null) return false;
    final license = LicenseService();
    if (result.hasLicense && result.token != null) {
      await license.cacheToken(result.token!);
    } else {
      await license.clearCachedLicense();
    }
    return true;
  }

  // ── Account overview: store subscription, plans and payment history ───

  Future<List<Map<String, dynamic>>> _runQuery(
    Map<String, dynamic> structuredQuery, {
    String? token,
  }) async {
    final res = await _post(
      Uri.parse('$_firestoreBase:runQuery'),
      headers: {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'structuredQuery': structuredQuery}),
    );
    if (res.statusCode != 200) {
      throw Exception('Query failed (${res.statusCode})');
    }
    return [
      for (final entry in jsonDecode(res.body) as List<dynamic>)
        if ((entry as Map<String, dynamic>)['document'] != null)
          entry['document'] as Map<String, dynamic>,
    ];
  }

  static Map<String, dynamic> _whereEquals(String field, Object value) => {
    'fieldFilter': {
      'field': {'fieldPath': field},
      'op': 'EQUAL',
      'value':
          value is bool ? {'booleanValue': value} : {'stringValue': '$value'},
    },
  };

  DateTime? _getTimestamp(dynamic field) {
    if (field is Map && field['timestampValue'] is String) {
      return DateTime.tryParse(field['timestampValue'] as String)?.toLocal();
    }
    return null;
  }

  Future<Map<String, dynamic>?> _planFields(String planId) async {
    try {
      final res = await _get(Uri.parse('$_firestoreBase/plans/$planId'));
      if (res.statusCode != 200) return null;
      return (jsonDecode(res.body) as Map<String, dynamic>)['fields']
          as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  List<String> _getStringList(dynamic field) => [
    for (final v in (field?['arrayValue']?['values'] as List? ?? const []))
      if (_getString(v) != null) _getString(v)!,
  ];

  /// The linked shop's current online-store subscription - the active (or
  /// grace-period) one if there is one, otherwise the most recent. null if
  /// the shop has never subscribed. Throws if the server can't be reached,
  /// so the caller can tell "no subscription" from "offline".
  Future<ShopSubscription?> fetchShopSubscription(String shopId) async {
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'subscriptions'},
      ],
      'where': _whereEquals('shopId', shopId),
    });
    if (docs.isEmpty) return null;
    Map<String, dynamic> fieldsOf(Map<String, dynamic> d) =>
        d['fields'] as Map<String, dynamic>? ?? {};
    DateTime endOf(Map<String, dynamic> d) =>
        _getTimestamp(fieldsOf(d)['endDate']) ?? DateTime(1970);
    docs.sort((a, b) => endOf(b).compareTo(endOf(a)));
    final current = docs.firstWhere((d) {
      final status = _getString(fieldsOf(d)['status']);
      return status == 'active' || status == 'grace';
    }, orElse: () => docs.first);
    final fields = fieldsOf(current);
    final planId = _getString(fields['planId']) ?? '';
    final plan = planId.isEmpty ? null : await _planFields(planId);
    // The plan with the add-ons the shop bought, while that copy is current.
    final copy = await fetchEntitlementsCopy(shopId);
    final useCopy =
        copy != null &&
        planId.isNotEmpty &&
        copy.isCurrentFor(
          subscriptionId: (current['name'] as String).split('/').last,
          planId: planId,
          planRevision: _getInt(plan?['revision']) ?? 0,
        );
    return ShopSubscription(
      features: useCopy ? copy.planFeatures : _getStringList(plan?['features']),
      addons: useCopy ? copy.addons : const [],
      entitlementVersion: _getInt(plan?['entitlementVersion']) ?? 1,
      planId: planId,
      planName:
          _getString(fields['planName']) ?? _getString(plan?['name']) ?? planId,
      status: _getString(fields['status']) ?? 'active',
      endDate: _getTimestamp(fields['endDate']),
    );
  }

  /// Open orders customers placed from a table's QR code (web), oldest
  /// first. Needs internet.
  Future<List<TableOrder>> fetchTableOrders() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return const [];
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'orders'},
      ],
      'where': {
        'compositeFilter': {
          'op': 'AND',
          'filters': [
            _whereEquals('shopId', shopId),
            _whereEquals('source', 'web-table'),
          ],
        },
      },
    }, token: token);
    const open = {'pending', 'confirmed', 'preparing', 'ready'};
    final out = <TableOrder>[];
    for (final d in docs) {
      final f = d['fields'] as Map<String, dynamic>? ?? {};
      final status = _getString(f['fulfillmentStatus']) ?? 'pending';
      if (!open.contains(status)) continue;
      out.add(
        TableOrder(
          id: (d['name'] as String).split('/').last,
          table: _getString(f['tableNumber']) ?? '',
          status: status,
          note: _getString(f['notes']),
          createdAt:
              _getTimestamp(f['createdAt']) ??
              _getTimestamp(f['saleDate']) ??
              DateTime.now(),
          items: [
            for (final v
                in (f['items']?['arrayValue']?['values'] as List? ?? const []))
              () {
                final it =
                    (v as Map)['mapValue']?['fields']
                        as Map<String, dynamic>? ??
                    {};
                return (
                  productId: _getString(it['productId']) ?? '',
                  name: _getString(it['productName']) ?? '',
                  qty: _getDouble(it['quantity']) ?? 0,
                  unitPrice: _getDouble(it['unitPrice']) ?? 0,
                  note: _getString(it['note']),
                );
              }(),
          ],
        ),
      );
    }
    out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return out;
  }

  /// Moves a web order to another kitchen stage (or cancels it, e.g. when
  /// its items were added to the table's bill at the till).
  Future<bool> setOrderFulfillment(
    String orderId,
    String status, {
    String? reason,
  }) async {
    final token = await _getValidToken();
    if (token == null) return false;
    final fields = <String, dynamic>{
      'fulfillmentStatus': {'stringValue': status},
      'updatedAt': {'timestampValue': DateTime.now().toUtc().toIso8601String()},
      if (reason != null) 'cancelReason': {'stringValue': reason},
    };
    final res = await _patch(
      Uri.parse(
        '$_firestoreBase/orders/$orderId?${updateMaskQuery(fields.keys.toList())}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'fields': fields}),
    );
    return res.statusCode == 200;
  }

  /// The local product for a cloud product id, if this computer has it.
  Future<ProductEntity?> localProductForCloudId(String cloudId) async {
    final rows = await _db.db.query(
      'products',
      where: 'cloud_id = ?',
      whereArgs: [cloudId],
      limit: 1,
    );
    return rows.isEmpty ? null : ProductEntity.fromMap(rows.first);
  }

  /// productId -> cost from the shop's private productCosts records.
  Future<Map<String, double>> _productCosts(String shopId, String token) async {
    try {
      final docs = await _runQuery({
        'from': [
          {'collectionId': 'productCosts'},
        ],
        'where': _whereEquals('shopId', shopId),
      }, token: token);
      return {
        for (final d in docs)
          (d['name'] as String).split('/').last:
              _getDouble((d['fields'] as Map?)?['costPrice']) ?? 0,
      };
    } catch (_) {
      return const {};
    }
  }

  /// Loyalty settings from the last shop sync (null before one ran).
  LoyaltySettings? _loyaltySettings;

  /// Keeps this computer's copy of the loyalty cards (stamps per customer
  /// phone) so the till can show them offline. Best effort.
  Future<void> syncLoyaltyCards() async {
    try {
      final settings = _loyaltySettings;
      final shopId = await getLinkedShopId();
      final token = await _getValidToken();
      if (settings == null || shopId == null || token == null) return;
      final cards = <String, ({String id, int stamps})>{};
      if (settings.enabled) {
        final docs = await _runQuery({
          'from': [
            {'collectionId': 'loyaltyCards'},
          ],
          'where': _whereEquals('shopId', shopId),
        }, token: token);
        for (final doc in docs) {
          final f = doc['fields'] as Map<String, dynamic>? ?? {};
          final key = _getString(f['phoneKey']);
          if (key == null) continue;
          cards[key] = (
            id: (doc['name'] as String).split('/').last,
            stamps: _getDouble(f['stamps'])?.round() ?? 0,
          );
        }
      }
      await LoyaltyCache.replace(settings, cards);
    } catch (e) {
      debugPrint('[CloudSync] syncLoyaltyCards: $e');
    }
  }

  /// The linked shop's branches (plans with BRANCHES), oldest first.
  /// Throws when offline or not signed in.
  Future<List<ShopBranch>> fetchBranches(String shopId) async {
    final token = await _getValidToken();
    if (token == null) throw Exception('Please sign in first.');
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'branches'},
      ],
      'where': _whereEquals('shopId', shopId),
    }, token: token);
    DateTime created(Map<String, dynamic> d) =>
        _getTimestamp((d['fields'] as Map?)?['createdAt']) ?? DateTime(1970);
    docs.sort((a, b) => created(a).compareTo(created(b)));
    return [
      for (final doc in docs)
        () {
          final f = doc['fields'] as Map<String, dynamic>? ?? {};
          final tr =
              (f['translations']?['mapValue']?['fields'] as Map?) ?? const {};
          String name(String lang) =>
              _getString(tr[lang]?['mapValue']?['fields']?['name']) ?? '';
          return ShopBranch(
            id: (doc['name'] as String).split('/').last,
            nameEn: name('en'),
            nameAr: name('ar'),
            address: _getString(f['address']) ?? '',
            phone: _getString(f['phone']) ?? '',
            isActive: f['isActive']?['booleanValue'] as bool? ?? true,
          );
        }(),
    ];
  }

  /// Plans the owner can buy for the online store - the same list mobile's
  /// subscription page offers (active plans, plus custom plans assigned to
  /// this shop), minus free ones, which can't be paid for.
  /// Plans store "unlimited" as 0 (or -1); in the app that's null.
  static int? _limitOrNull(int? limit) =>
      limit == null || limit <= 0 ? null : limit;

  /// Personal codes made for [shopId] (win-back offers, invite rewards)
  /// that can still be used, soonest-ending first.
  Future<List<PersonalOffer>> fetchPersonalOffers(String shopId) async {
    final token = await _getValidToken();
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'discount_codes'},
      ],
      'where': {
        'compositeFilter': {
          'op': 'AND',
          'filters': [
            _whereEquals('forShopId', shopId),
            _whereEquals('isActive', true),
          ],
        },
      },
    }, token: token);
    final now = DateTime.now();
    final offers = <PersonalOffer>[];
    for (final doc in docs) {
      final f = doc['fields'] as Map<String, dynamic>? ?? {};
      final end = DateTime.tryParse(
        f['endDate']?['timestampValue'] as String? ?? '',
      );
      final used = _getInt(f['usageCount']) ?? 0;
      final limit = _getInt(f['usageLimit']);
      if (end == null || end.isBefore(now)) continue;
      if (limit != null && used >= limit) continue;
      offers.add(
        PersonalOffer(
          code: _getString(f['code']) ?? '',
          percent: _getDouble(f['value']) ?? 0,
          endDate: end,
          isReferral: _getString(f['campaign']) == 'referral',
          maxDiscountAmount: _getDouble(f['maxDiscountAmount']),
        ),
      );
    }
    offers.sort((a, b) => a.endDate.compareTo(b.endDate));
    return offers;
  }

  /// The text of a menu / price-list photo, one row per line (readMenuPhoto
  /// function), for Quick add. Needs the internet and a linked shop.
  Future<String> readMenuPhoto(List<int> imageBytes) async {
    final shopId = await getLinkedShopId();
    if (shopId == null) throw Exception('Connect your online shop first.');
    final result = await _callFunction('readMenuPhoto', {
      'shopId': shopId,
      'image': base64Encode(imageBytes),
    });
    return result['text'] as String? ?? '';
  }

  /// The shop's invite link and how many shops joined through it.
  Future<ReferralInfo> fetchReferralInfo(String shopId) async =>
      ReferralInfo.fromMap(
        await _callFunction('getReferralInfo', {'shopId': shopId}),
      );

  /// Cave's support contact (appConfig/public - public, no sign-in
  /// needed). Saved on this computer; offline, the last one saved is used.
  Future<SupportContact> fetchSupportContact() async {
    final prefs = _prefs;
    try {
      final res = await _get(Uri.parse('$_firestoreBase/appConfig/public'));
      if (res.statusCode == 200) {
        final fields =
            (jsonDecode(res.body) as Map<String, dynamic>)['fields']
                as Map<String, dynamic>?;
        final contact = SupportContact.fromMap(decodeFirestoreFields(fields));
        await contact.save(prefs);
        return contact;
      }
    } catch (e) {
      debugPrint('[CloudSync] fetchSupportContact: $e');
    }
    return SupportContact.load(prefs);
  }

  /// The platform's default dark theme (appConfig/public `defaultDarkTheme` -
  /// public, no sign-in needed). Saved on this computer; offline, the last one
  /// saved is used. Never throws.
  Future<String> fetchPlatformDefaultDarkTheme() async {
    final prefs = _prefs;
    try {
      final res = await _get(Uri.parse('$_firestoreBase/appConfig/public'));
      if (res.statusCode == 200) {
        final fields =
            (jsonDecode(res.body) as Map<String, dynamic>)['fields']
                as Map<String, dynamic>?;
        final value = PlatformTheme.normalize(
          decodeFirestoreFields(fields)['defaultDarkTheme'],
        );
        await PlatformTheme.save(prefs, value);
        return value;
      }
    } catch (e) {
      debugPrint('[CloudSync] fetchPlatformDefaultDarkTheme: $e');
    }
    return PlatformTheme.load(prefs);
  }

  static List<String> _stringsOf(dynamic value) =>
      value is List ? value.whereType<String>().toList() : const [];

  Future<List<ShopPlanOption>> fetchShopPlans(String shopId) async {
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'plans'},
      ],
      'where': _whereEquals('isActive', true),
    });
    final plans = <ShopPlanOption>[];
    for (final doc in docs) {
      final fields = doc['fields'] as Map<String, dynamic>? ?? {};
      if (_getBool(fields['isCustom']) == true) {
        final shopIds =
            (fields['shopIds']?['arrayValue']?['values'] as List?)
                ?.map((v) => _getString(v))
                .toList() ??
            const [];
        if (!shopIds.contains(shopId)) continue;
      }
      final limitsFields = _getMapFields(fields['limits']) ?? {};
      final id = (doc['name'] as String).split('/').last;
      plans.add(
        ShopPlanOption(
          id: id,
          allowancePlan: decodeFirestoreFields(fields),
          name: _getString(fields['name']) ?? id,
          nameAr: _getString(fields['nameAr']),
          features: _getStringList(fields['features']),
          price: _getDouble(fields['price']) ?? 0,
          regularPrice: _regularPrice(
            _getDouble(fields['regularPrice']),
            _getDouble(fields['price']) ?? 0,
          ),
          currency: _getString(fields['currency']) ?? 'USD',
          billingCycle: _getString(fields['billingCycle']) ?? 'monthly',
          tier: _getString(fields['tier']) ?? 'common',
          productLimit: _limitOrNull(_getInt(limitsFields['products'])),
          customerLimit: _limitOrNull(_getInt(limitsFields['customers'])),
          isTrial: _getBool(fields['isTrial']) ?? false,
          imageUrl: httpsArtwork(_getString(fields['imageUrl'])),
          includedAddons: parseIncludedAddons(
            decodeFirestoreFields(fields)['includedAddons'],
          ),
          featureDescriptions: _stringsOf(
            decodeFirestoreFields(fields)['featureDescriptions'],
          ),
          featureDescriptionsAr: _stringsOf(
            decodeFirestoreFields(fields)['featureDescriptionsAr'],
          ),
        ),
      );
    }
    plans.sort((a, b) => a.price.compareTo(b.price));
    return plans;
  }

  Future<Map<String, dynamic>> _callFunction(
    String name,
    Map<String, dynamic> data,
  ) async {
    final token = await _getValidToken();
    if (token == null) throw Exception('Please sign in first.');
    final res = await _post(
      Uri.parse('$_functionsBase/$name'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'data': data}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      final message = (body['error'] as Map?)?['message'] as String?;
      final rawDetails = (body['error'] as Map?)?['details'];
      final details =
          rawDetails is Map
              ? Map<String, dynamic>.from(rawDetails)
              : <String, dynamic>{};
      throw CloudCallableException(
        message ?? 'Request failed (${res.statusCode})',
        reason: details['reason'] as String?,
        details: details,
      );
    }
    return (body['result'] as Map?)?.cast<String, dynamic>() ?? {};
  }

  /// Starts a Whish payment for the shop's online-store plan - the same
  /// createWhishPayment function mobile and web use, so the price is
  /// computed server-side from the plan (and any discount code).
  Future<({String collectUrl, String externalId, String status})>
  createShopPlanPayment({
    required String shopId,
    required String planId,
    String? description,
    String? discountCodeId,
    BillingQuote? quote,
  }) async {
    final intent = <String, dynamic>{
      'planId': planId,
      'shopId': shopId,
      ...?quote?.preconditions,
      if (discountCodeId != null) 'discountCodeId': discountCodeId,
    };
    final attempt = await _billingAttempt(
      'shop-plan',
      intent,
      request: {
        'planId': planId,
        'shopId': shopId,
        ...?quote?.preconditions,
        'description': description ?? 'Shop subscription',
        if (discountCodeId != null)
          'discountData': {'discountCodeId': discountCodeId},
      },
    );
    final result = await _submitBilling(
      'createWhishPayment',
      attempt.key,
      attempt.requestId,
      attempt.payload,
    );
    await _billingAnswer(attempt.key, attempt.requestId, result);
    if (result['status'] != 'pending' && result['status'] != 'paid') {
      throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }
    return (
      collectUrl: result['collectUrl'] as String? ?? '',
      externalId: result['externalId'] as String? ?? '',
      status: result['status'] as String,
    );
  }

  /// Free activation uses the same durable, actor-bound billing protocol.
  Future<void> activateFreePlan({
    required String shopId,
    required String planId,
    String? discountCodeId,
    String? requestId,
    BillingQuote? quote,
  }) async {
    final intent = <String, dynamic>{
      'shopId': shopId,
      'planId': planId,
      ...?quote?.preconditions,
      if (discountCodeId != null) 'discountCodeId': discountCodeId,
    };
    final attempt = await _billingAttempt(
      'free-plan',
      intent,
      preferredRequestId: requestId,
    );
    final result = await _submitBilling(
      'activateFreePlan',
      attempt.key,
      attempt.requestId,
      attempt.payload,
    );
    await _billingAnswer(attempt.key, attempt.requestId, result);
  }

  /// A canonical cash request is priced by the server; the local quote is a
  /// precondition and is preserved through an uncertain response or restart.
  Future<void> requestCashPayment({
    required String shopId,
    required ShopPlanOption plan,
    DiscountCode? discount,
    required String description,
  }) async {
    final quote = BillingQuote.from(
      amount: plan.price,
      currency: plan.currency,
      discount: discount,
      planId: plan.id,
    );
    final intent = <String, dynamic>{
      'shopId': shopId,
      'planId': plan.id,
      ...quote.preconditions,
      if (discount != null && quote.discountAmount > 0)
        'discountCodeId': discount.id,
    };
    final attempt = await _billingAttempt('cash-plan', intent);
    final result = await _submitBilling(
      'createSubscriptionCashRequest',
      attempt.key,
      attempt.requestId,
      attempt.payload,
    );
    await _billingAnswer(attempt.key, attempt.requestId, result);
    if (result['status'] != 'pending' && result['status'] != 'paid') {
      throw StateError('PAYMENT_RECONCILIATION_REQUIRED');
    }
  }

  /// Withdraws one of the shop's pending payments (e.g. to pay another
  /// way). Kept on record as cancelled, never deleted.
  Future<void> cancelPendingPayment(String paymentId) async {
    final token = await _getValidToken();
    if (token == null) throw Exception('Please sign in first.');
    final now = DateTime.now();
    final data = <String, dynamic>{
      'status': 'cancelled',
      'cancelledAt': now,
      'updatedAt': now,
    };
    final res = await _patch(
      Uri.parse(
        '$_firestoreBase/payments/$paymentId?${firestoreUpdateMask(data.keys)}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'fields': encodeFirestoreFields(data)}),
    );
    if (res.statusCode != 200) {
      debugPrint(
        '[CloudSync] cancelPendingPayment: ${res.statusCode} ${res.body}',
      );
      throw Exception('The request could not be cancelled.');
    }
    await _finishBillingExternal(paymentId);
  }

  /// Asks the server to check a Whish payment and, if paid, activate the
  /// subscription. Returns 'paid', 'pending' or a failure status.
  Future<String> verifyShopPlanPayment(String externalId) async {
    final result = await _callFunction('verifyWhishPayment', {
      'externalId': externalId,
    });
    if (result['status'] == 'paid') await _finishBillingExternal(externalId);
    return result['status'] as String? ?? 'pending';
  }

  /// The linked shop's payments, newest first - the same history mobile
  /// and web show.
  Future<List<ShopPayment>> fetchShopPayments(String shopId) async {
    final token = await _getValidToken();
    if (token == null) throw Exception('Please sign in first.');
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'payments'},
      ],
      'where': _whereEquals('shopId', shopId),
    }, token: token);
    final payments = [
      for (final doc in docs)
        () {
          final f = doc['fields'] as Map<String, dynamic>? ?? {};
          return ShopPayment(
            id: (doc['name'] as String).split('/').last,
            amount: _getDouble(f['amount']) ?? 0,
            currency: _getString(f['currency']) ?? 'USD',
            status: _getString(f['status']) ?? 'pending',
            method: _getString(f['method']) ?? 'whish',
            description: _getString(f['description']),
            planId: _getString(f['planId']),
            createdAt: _getTimestamp(f['createdAt']),
            paidAt: _getTimestamp(f['paidAt']),
            originalAmount: _getDouble(f['originalAmount']),
            discountAmount: _getDouble(f['discountAmount']),
            discountCode: _getString(f['discountCode']),
            externalId: _getString(f['externalId']),
          );
        }(),
    ];
    payments.sort(
      (a, b) => (b.createdAt ?? DateTime(1970)).compareTo(
        a.createdAt ?? DateTime(1970),
      ),
    );
    for (final payment in payments) {
      if (payment.status == 'cancelled') {
        await _finishBillingExternal(payment.id);
        if (payment.externalId != null) {
          await _finishBillingExternal(payment.externalId!);
        }
      }
    }
    return payments;
  }

  // ── Discount codes (POS license / subscription payment) ────────────────

  /// Looks up a global, admin-issued discount code (shopId absent/null) for
  /// the owner's OWN desktop POS license/subscription payment - the same
  /// kind of code createPosLicensePayment's discountData accepts, never a
  /// shop's own checkout coupon (see fetchDiscountCode's doc comment for
  /// that distinct, shop-scoped kind). This is only ever a preview: the
  /// charged amount is always computed server-side in
  /// computeSubscriptionAmount, which re-validates the code from scratch,
  /// so a stale/expired preview here can never under-charge.
  Future<({bool found, DiscountCode? code, String? error})>
  fetchGlobalDiscountCode(String rawCode) async {
    final token = await _getValidToken();
    if (token == null) {
      return (found: false, code: null, error: 'Not signed in.');
    }
    try {
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'discount_codes'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'code'},
                'op': 'EQUAL',
                'value': {'stringValue': rawCode.trim().toUpperCase()},
              },
            },
          },
        }),
      );
      if (res.statusCode != 200) {
        return (found: false, code: null, error: 'Could not reach the server.');
      }
      final results = jsonDecode(res.body) as List<dynamic>;
      for (final entry in results) {
        final doc =
            (entry as Map<String, dynamic>)['document']
                as Map<String, dynamic>?;
        if (doc == null) continue;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};
        final docShopId = _getString(fields['shopId']);
        if (docShopId != null) continue; // a shop's own coupon, not ours
        final id = (doc['name'] as String).split('/').last;
        return (
          found: true,
          code: DiscountCode(
            id: id,
            code: _getString(fields['code']) ?? rawCode,
            type: _getString(fields['type']) ?? 'percentage',
            value: _getDouble(fields['value']) ?? 0,
            minAmount: _getDouble(fields['minAmount']) ?? 0,
            maxDiscountAmount: _getDouble(fields['maxDiscountAmount']),
            startDate: DateTime.tryParse(
              fields['startDate']?['timestampValue'] as String? ?? '',
            ),
            endDate: DateTime.tryParse(
              fields['endDate']?['timestampValue'] as String? ?? '',
            ),
            usageLimit: _getInt(fields['usageLimit']),
            usageCount: _getInt(fields['usageCount']) ?? 0,
            isActive: _getBool(fields['isActive']) ?? true,
            shopId: null,
            forShopId: _getString(fields['forShopId']),
            eligiblePlanIds:
                (fields['eligiblePlanIds']?['arrayValue']?['values'] as List? ??
                        const [])
                    .map((value) => _getString(value))
                    .whereType<String>()
                    .toList(),
          ),
          error: null,
        );
      }
      return (found: true, code: null, error: null);
    } on CloudUnreachable {
      return (found: false, code: null, error: CloudUnreachable.code);
    } catch (e) {
      debugPrint('[CloudSync] fetchGlobalDiscountCode: error $e');
      return (found: false, code: null, error: CloudUnreachable.code);
    }
  }

  // ── Discount codes (POS checkout, online-only) ─────────────────────────

  /// Looks up one of this shop's OWN discount codes by its text - never a
  /// global admin-issued code (those are subscription/POS-license-only,
  /// see firestore.rules' discount_codes match block), and never another
  /// shop's code (the shopId filter here plus that same rule both enforce
  /// it). Deliberately always a live query, no local cache: see
  /// pos_screen.dart's doc comment for why this feature is online-only by
  /// design rather than synced down like products/customers.
  ///
  /// Returns a `(found: true, code: ...)` result on a genuine "no such
  /// code" (so the caller can show "invalid code"), vs. a `(found: false,
  /// error: ...)` result when the lookup itself couldn't complete (no
  /// connection, auth expired, etc.) - the caller needs to tell those
  /// apart to show "check your connection" instead of "invalid code".
  Future<({bool found, DiscountCode? code, String? error})> fetchDiscountCode(
    String rawCode,
    String shopId,
  ) async {
    final token = await _getValidToken();
    if (token == null) {
      return (found: false, code: null, error: 'Not signed in.');
    }
    try {
      final res = await http
          .post(
            Uri.parse('$_firestoreBase:runQuery'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'structuredQuery': {
                'from': [
                  {'collectionId': 'discount_codes'},
                ],
                'where': {
                  'fieldFilter': {
                    'field': {'fieldPath': 'code'},
                    'op': 'EQUAL',
                    'value': {'stringValue': rawCode.trim().toUpperCase()},
                  },
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        return (found: false, code: null, error: 'Could not reach the server.');
      }
      final results = jsonDecode(res.body) as List<dynamic>;
      for (final entry in results) {
        final doc =
            (entry as Map<String, dynamic>)['document']
                as Map<String, dynamic>?;
        if (doc == null) continue;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};
        final docShopId = _getString(fields['shopId']);
        if (docShopId != shopId) continue;
        final id = (doc['name'] as String).split('/').last;
        return (
          found: true,
          code: DiscountCode(
            id: id,
            code: _getString(fields['code']) ?? rawCode,
            type: _getString(fields['type']) ?? 'percentage',
            value: _getDouble(fields['value']) ?? 0,
            minAmount: _getDouble(fields['minAmount']) ?? 0,
            maxDiscountAmount: _getDouble(fields['maxDiscountAmount']),
            startDate: DateTime.tryParse(
              fields['startDate']?['timestampValue'] as String? ?? '',
            ),
            endDate: DateTime.tryParse(
              fields['endDate']?['timestampValue'] as String? ?? '',
            ),
            usageLimit: _getInt(fields['usageLimit']),
            usageCount: _getInt(fields['usageCount']) ?? 0,
            isActive: _getBool(fields['isActive']) ?? true,
            shopId: docShopId,
          ),
          error: null,
        );
      }
      return (found: true, code: null, error: null);
    } on CloudUnreachable {
      return (found: false, code: null, error: CloudUnreachable.code);
    } catch (e) {
      debugPrint('[CloudSync] fetchDiscountCode: error $e');
      return (found: false, code: null, error: CloudUnreachable.code);
    }
  }

  /// Best-effort: never
  /// blocks or undoes an already-completed sale if this fails.
  Future<void> incrementDiscountCodeUsage(
    String discountCodeId,
    int newUsageCount,
  ) async {
    final token = await _getValidToken();
    if (token == null) return;
    try {
      await _patch(
        Uri.parse(
          '$_firestoreBase/discount_codes/$discountCodeId?updateMask.fieldPaths=usageCount&updateMask.fieldPaths=updatedAt',
        ),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'fields': {
            'usageCount': {'integerValue': '$newUsageCount'},
            'updatedAt': {
              'timestampValue': DateTime.now().toUtc().toIso8601String(),
            },
          },
        }),
      );
    } catch (e) {
      debugPrint('[CloudSync] incrementDiscountCodeUsage: error $e');
    }
  }

  /// The shops the signed-in owner owns or administers (works for email
  /// and Google sign-in alike - only the stored tokens are needed).
  Future<CloudSyncLinkResult> discoverShopsForSignedInAccount() async {
    final idToken = await _getValidToken();
    if (idToken == null) {
      return const CloudSyncLinkResult(
        success: false,
        error: 'Session expired. Please sign in again.',
      );
    }
    final uid = uidFromIdToken(idToken);
    if (uid == null) {
      return const CloudSyncLinkResult(
        success: false,
        error: 'Could not read the signed-in account.',
      );
    }
    return _discoverShopsForUid(uid);
  }

  @visibleForTesting
  static String? uidFromIdToken(String idToken) {
    try {
      final parts = idToken.split('.');
      if (parts.length != 3) return null;
      final payload =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
              )
              as Map<String, dynamic>;
      return (payload['user_id'] ?? payload['sub']) as String?;
    } catch (_) {
      return null;
    }
  }

  Future<CloudSyncLinkResult> _discoverShopsForUid(String uid) async {
    try {
      final idToken = (await _getValidToken())!;

      // Query shops owned by this user AND shops where user is admin
      debugPrint('[CloudSync] linkAccount: querying shops for uid=$uid');
      final ownedShops = await _queryShopsByField('ownerId', uid, idToken);
      final adminShops = await _queryShopsArrayContains(
        'adminIds',
        uid,
        idToken,
      );

      // Merge + deduplicate by shopId
      final shopMap = <String, CloudSyncShop>{};
      for (final s in [...ownedShops, ...adminShops]) {
        shopMap[s.shopId] = s;
      }
      final allShops = shopMap.values.toList();

      debugPrint('[CloudSync] linkAccount: found ${allShops.length} shop(s)');

      if (allShops.isEmpty) {
        return const CloudSyncLinkResult(
          success: false,
          error:
              'No shop found for this account. '
              'Make sure you are using shop owner credentials from disabled.invalid.',
        );
      }

      // Always return shops — let the UI show a selection dropdown
      return CloudSyncLinkResult(success: true, shops: allShops);
    } catch (e, st) {
      debugPrint('[CloudSync] linkAccount: error $e\n$st');
      return CloudSyncLinkResult(success: false, error: e.toString());
    }
  }

  /// Makes [shopId] this computer's shop: its plan decides the license
  /// (fetched and cached for offline use) and its details are pulled in.
  /// Does NOT start syncing products, customers or sales - that's a
  /// separate, explicit step (enableSync) and needs DESKTOP_SYNC.
  Future<CloudSyncLinkResult> linkShop(String shopId, String shopName) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncLinkResult(
          success: false,
          error: 'Session expired. Please sign in again.',
        );
      }
      final previous = await getLinkedShopId();
      if (_centralAccountsEnabled) {
        final binding = await _prefs.getString('cloud_central_shop_id');
        if ((binding != null && binding.isNotEmpty && binding != shopId) ||
            (previous != null && previous != shopId)) {
          return const CloudSyncLinkResult(
            success: false,
            error: 'shop_switch_requires_review',
          );
        }
        await _prefs.setString('cloud_central_shop_id', shopId);
      }
      if (previous != null && previous != shopId) {
        await _prefs.setBool(_kEnabled, false);
      }
      await _prefs.setString(_kShopId, shopId);
      await _prefs.setString(_kShopName, shopName);
      await LicenseService().clearCachedLicense();
      await refreshShopLicense();
      await syncShopProfile();
      return const CloudSyncLinkResult(success: true);
    } catch (e) {
      debugPrint('[CloudSync] linkShop: error $e');
      return CloudSyncLinkResult(success: false, error: e.toString());
    }
  }

  /// Creates a new shop owned by the signed-in account, from this
  /// computer's shop details, and links it. The shop gets no public page
  /// unless its plan includes the online store.
  Future<CloudSyncLinkResult> createShop({
    required String name,
    String? nameAr,
    String? phone,
    required String baseCurrency,
    String? inviteCode,
  }) async {
    try {
      final token = await _getValidToken();
      final uid = token == null ? null : uidFromIdToken(token);
      if (token == null || uid == null) {
        return const CloudSyncLinkResult(
          success: false,
          error: 'Session expired. Please sign in again.',
        );
      }
      final now = DateTime.now().toUtc().toIso8601String();
      Map<String, dynamic> langName(String value) => {
        'mapValue': {
          'fields': {
            'name': {'stringValue': value},
            'description': {'stringValue': ''},
          },
        },
      };
      final arName = (nameAr == null || nameAr.trim().isEmpty) ? name : nameAr;
      final res = await _post(
        Uri.parse('$_firestoreBase/shops'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'fields': {
            'ownerId': {'stringValue': uid},
            'adminIds': {
              'arrayValue': {
                'values': [
                  {'stringValue': uid},
                ],
              },
            },
            'translations': {
              'mapValue': {
                'fields': {'en': langName(name), 'ar': langName(arName)},
              },
            },
            if (phone != null && phone.trim().isNotEmpty)
              'phoneNumber': {'stringValue': phone.trim()},
            // Joined through another shop's invite: the linkReferredShop
            // function links them, and they earn a free month.
            if (inviteCode != null && inviteCode.isNotEmpty)
              'referredByCode': {'stringValue': inviteCode},
            'currencyConfig': {
              'mapValue': {
                'fields': {
                  'baseCurrency': {'stringValue': baseCurrency},
                  'activeCurrencies': {
                    'arrayValue': {
                      'values': [
                        {'stringValue': baseCurrency},
                      ],
                    },
                  },
                },
              },
            },
            'isActive': {'booleanValue': true},
            'createdAt': {'timestampValue': now},
            'updatedAt': {'timestampValue': now},
          },
        }),
      );
      if (res.statusCode != 200) {
        debugPrint('[CloudSync] createShop: ${res.statusCode} ${res.body}');
        return const CloudSyncLinkResult(
          success: false,
          error: 'The shop could not be created.',
        );
      }
      final shopId =
          ((jsonDecode(res.body) as Map<String, dynamic>)['name'] as String)
              .split('/')
              .last;
      // The new shop starts from this computer's shop: its address, tax ID
      // and logo go up before linking pulls the shop back down.
      // A brand-new shop never inherits another shop's sync switch.
      await _prefs.setBool(_kEnabled, false);
      await _prefs.setString(_kShopId, shopId);
      await pushShopProfileToCloud();
      return await linkShop(shopId, name);
    } catch (e) {
      debugPrint('[CloudSync] createShop: error $e');
      return CloudSyncLinkResult(success: false, error: e.toString());
    }
  }

  /// Top-level shop fields the desktop Shop page edits - the same ones the
  /// web and mobile shop settings edit. Saving replaces exactly these, so
  /// anything else on the shop (plan, owner, currencies...) is untouched.
  static const shopEditableFields = [
    'translations',
    'phoneNumber',
    'whatsappNumber',
    'email',
    'facebookUrl',
    'instagramUrl',
    'taxId',
    'languageConfig',
    'fulfillmentOptions',
    'checkoutSettings',
    'openingHours',
    'displaySettings',
    'branding',
    'stockTrackingEnabled',
    'scaleBarcodeConfig',
    'paymentSettings',
  ];

  /// The linked shop as plain values (the Shop page edits a copy of this).
  /// Online only.
  Future<({Map<String, dynamic>? shop, String? error})>
  fetchShopDocument() async {
    try {
      final token = await _getValidToken();
      final shopId = await getLinkedShopId();
      if (token == null || shopId == null) {
        return (shop: null, error: 'Please sign in first.');
      }
      final res = await _get(
        Uri.parse('$_firestoreBase/shops/$shopId'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (res.statusCode != 200) {
        debugPrint('[CloudSync] fetchShopDocument: ${res.statusCode}');
        return (shop: null, error: 'Could not load the shop.');
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return (
        shop: decodeFirestoreFields(body['fields'] as Map<String, dynamic>?),
        error: null,
      );
    } catch (e) {
      return (shop: null, error: '$e');
    }
  }

  /// Saves the Shop page: [shop] holds [shopEditableFields] (anything else
  /// in it is ignored). [newLogoPath], when set, is uploaded as the logo.
  /// Then this computer's copy (name, phone, address, logo, stock and scale
  /// settings, tax ID) is refreshed from the saved shop.
  Future<({bool success, String? error})> saveShopDocument(
    Map<String, dynamic> shop, {
    String? newLogoPath,
  }) async {
    try {
      final token = await _getValidToken();
      final shopId = await getLinkedShopId();
      if (token == null || shopId == null) {
        return (success: false, error: 'Please sign in first.');
      }
      final data = <String, dynamic>{
        for (final k in shopEditableFields)
          if (shop.containsKey(k)) k: shop[k],
      };
      if (newLogoPath != null) {
        final url = await _uploadImage(
          newLogoPath,
          'shops/$shopId/logo_${DateTime.now().millisecondsSinceEpoch}'
          '${p.extension(newLogoPath).toLowerCase()}',
          token,
        );
        if (url == null) {
          return (success: false, error: 'The logo could not be uploaded.');
        }
        data['imageUrl'] = url;
      }
      data['updatedAt'] = DateTime.now();
      final res = await _patch(
        Uri.parse(
          '$_firestoreBase/shops/$shopId?${firestoreUpdateMask(data.keys)}',
        ),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'fields': encodeFirestoreFields(data)}),
      );
      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] saveShopDocument: ${res.statusCode} ${res.body}',
        );
        return (success: false, error: 'Could not save the shop online.');
      }

      final translations = shop['translations'] as Map? ?? const {};
      final en = translations['en'] as Map? ?? const {};
      final ar = translations['ar'] as Map? ?? const {};
      String pick(String key) {
        final v = '${en[key] ?? ''}'.trim();
        return v.isNotEmpty ? v : '${ar[key] ?? ''}'.trim();
      }

      final name = pick('name');
      if (name.isNotEmpty) await _prefs.setString(_kShopName, name);
      final taxId = '${shop['taxId'] ?? ''}'.trim();
      await _db.db.update(
        'shop_profile',
        {'address': pick('address'), 'tax_id': taxId.isEmpty ? null : taxId},
        where: 'id = ?',
        whereArgs: [1],
      );
      await syncShopProfile();
      return (success: true, error: null);
    } catch (e) {
      return (success: false, error: '$e');
    }
  }

  /// Uploads an image picked here (e.g. the shop's Whish QR) to the linked
  /// shop's Storage folder; returns its public URL, or null.
  Future<String?> uploadShopImage(String localPath, String name) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return null;
    return _uploadImage(
      localPath,
      'shops/$shopId/${name}_${DateTime.now().millisecondsSinceEpoch}'
      '${p.extension(localPath).toLowerCase()}',
      token,
    );
  }

  /// Connects the linked shop's own Whish Pay merchant account: the keys go
  /// to the saveShopWhishPay function, which checks them with Whish and
  /// keeps them server-side (never on this computer). Returns the summary
  /// the shop shows ({env, channelLast4}).
  Future<Map<String, dynamic>> connectWhishPay({
    required String channel,
    required String secret,
    required String websiteUrl,
    required String env,
  }) async {
    final shopId = await getLinkedShopId();
    if (shopId == null) throw Exception('No linked shop.');
    return _callFunction('saveShopWhishPay', {
      'shopId': shopId,
      'channel': channel,
      'secret': secret,
      'websiteUrl': websiteUrl,
      'env': env,
    });
  }

  /// Disconnects Whish Pay; the keys are deleted server-side.
  Future<void> disconnectWhishPay() async {
    final shopId = await getLinkedShopId();
    if (shopId == null) throw Exception('No linked shop.');
    await _callFunction('removeShopWhishPay', {'shopId': shopId});
  }

  /// Starts syncing this computer's products, customers and sales with the
  /// linked shop. Only allowed when the shop's plan includes DESKTOP_SYNC.
  Future<({bool success, String? error})> enableSync() async {
    if (await SaleReturnService.hasUnconfirmedLocalReturns(_db.db) &&
        !await verifyReturnProtocol()) {
      return (success: false, error: 'RETURN_BACKEND_REQUIRED');
    }
    if (await getLinkedShopId() == null) {
      return (success: false, error: 'No shop linked.');
    }
    if (!await isPosSyncEnabled()) {
      return (success: false, error: 'PLAN_LACKS_SYNC');
    }
    await _prefs.setBool(_kEnabled, true);
    return (success: true, error: null);
  }

  /// Stops syncing. The account and the shop stay linked (license, shop
  /// details and subscription keep working).
  Future<void> disableSync() async {
    await _prefs.setBool(_kEnabled, false);
  }

  /// Compares this device's local product/customer counts against the
  /// target shop's plan limits, *before* actually linking - so the owner
  /// can be warned up front if their local catalog is bigger than the
  /// plan allows online, instead of finding out later as products/
  /// customers silently fail to push one by one. Returns null if the
  /// shop's plan/subscription can't be resolved at all (caller should
  /// treat that the same as "can't tell" - each push still respects the
  /// plan's limits - rather than blocking sync over a preview failure).
  Future<LinkMigrationPreview?> previewLinkMigration(String shopId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return null;

      final productCountRows = await _db.db.rawQuery(
        'SELECT COUNT(*) as cnt FROM products',
      );
      final localProducts = (productCountRows.first['cnt'] as int?) ?? 0;
      final customerCountRows = await _db.db.rawQuery(
        'SELECT COUNT(*) as cnt FROM customers',
      );
      final localCustomers = (customerCountRows.first['cnt'] as int?) ?? 0;

      final shop = await _getDoc('shops/$shopId', token);
      final subscriptionId =
          shop != null ? _getString(shop['subscriptionId']) : null;
      final subscription =
          subscriptionId != null && subscriptionId.isNotEmpty
              ? await _getDoc('subscriptions/$subscriptionId', token)
              : null;
      if (subscription == null) {
        // No resolvable plan at all - the per-item push checks catch this
        // like any other shop without an active subscription; nothing
        // useful to preview here.
        return const LinkMigrationPreview(
          localProducts: 0,
          localCustomers: 0,
          productLimit: null,
          customerLimit: null,
        );
      }

      final planId = _getString(shop!['planId']);
      final plan =
          planId != null && planId.isNotEmpty
              ? await _getDoc('plans/$planId', token)
              : null;
      final limits =
          plan?['limits']?['mapValue']?['fields'] as Map<String, dynamic>?;
      final productLimitRaw =
          limits != null ? _getInt(limits['products']) : null;
      final customerLimitRaw =
          limits != null ? _getInt(limits['customers']) : null;

      return LinkMigrationPreview(
        localProducts: localProducts,
        localCustomers: localCustomers,
        productLimit:
            (productLimitRaw == null ||
                    productLimitRaw == 0 ||
                    productLimitRaw == -1)
                ? null
                : productLimitRaw,
        customerLimit:
            (customerLimitRaw == null ||
                    customerLimitRaw == 0 ||
                    customerLimitRaw == -1)
                ? null
                : customerLimitRaw,
      );
    } catch (e) {
      debugPrint('[CloudSync] previewLinkMigration: error $e');
      return null;
    }
  }

  /// Clears all stored sync state including the linked email.
  Future<void> unlinkAccount() async {
    _accountsGeneration++;
    final generation = ++_legacyCredentialsGeneration;
    _admissionExpires = null;
    await _secrets.clearSession(
      metadata: {
        _kEnabled: 'false',
        _kEmail: '',
        _kTokenExpiry: '',
        _kShopId: '',
        _kShopName: '',
        _kLogoUrl: '',
      },
      shouldAccept: () => generation == _legacyCredentialsGeneration,
    );
    if (generation != _legacyCredentialsGeneration) return;
    if (_centralAccountsEnabled) await _accounts.signOut();
    if (generation == _legacyCredentialsGeneration) {
      await LicenseService().clearCachedLicense();
    }
  }

  // ── State accessors ────────────────────────────────────────────────────────

  /// Whether this computer is syncing data with its shop: switched on by
  /// the owner (enableSync) AND still allowed by the shop's plan. If the
  /// subscription lapses past its grace period, sync stops on its own -
  /// everything keeps working locally.
  Future<bool> isSyncEnabled() async {
    if (!PosProductBoundary.legacyShopsEnabled) return false;
    if (await SaleReturnService.hasUnconfirmedLocalReturns(_db.db) &&
        !await hasVerifiedReturnProtocol()) {
      return false;
    }
    if (!((await _prefs.getBool(_kEnabled)) ?? false)) return false;
    return isPosSyncEnabled();
  }

  Future<String?> getLinkedEmail() async {
    if (!PosProductBoundary.legacyShopsEnabled) return null;
    if (_centralAccountsEnabled && await _accounts.restore() == null) {
      return null;
    }
    return _prefs.getString(_kEmail);
  }

  Future<String?> getLinkedShopId() async {
    // Preserve provenance: local stock/return guards must still see retained links.
    final v = await _prefs.getString(_kShopId);
    return (v == null || v.isEmpty) ? null : v;
  }

  /// A stale/local claim is only an intent precondition, never identity proof.
  /// The count server authenticates the caller and rejects an actor change.
  Future<String?> cachedCloudActorForIntent() async {
    final bound = await _prefs.getString('cloud_central_product_uid');
    if (bound?.isNotEmpty == true) return bound;
    final token = await _secrets.get(_kIdToken);
    return token == null ? null : uidFromIdToken(token);
  }

  Future<String?> getLinkedShopName() async {
    if (!PosProductBoundary.legacyShopsEnabled) return null;
    final v = await _prefs.getString(_kShopName);
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<String?> getShopLogoUrl() async {
    final v = await _prefs.getString(_kLogoUrl);
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Whether the shop's plan allows desktop sync, from the cached signed
  /// license - so it works offline and can't be switched on by editing
  /// local data. An expired license past its grace period stops sync.
  /// Plans from before DESKTOP_SYNC existed used 'POS' for the same thing.
  Future<bool> isPosSyncEnabled() async {
    if (!PosProductBoundary.legacyShopsEnabled) return false;
    final status = await LicenseService().status();
    final license = status.license;
    if (license == null || status.softLocked) return false;
    final linked = await getLinkedShopId();
    if (license.shopId != null && license.shopId != linked) return false;
    return license.hasFeature('DESKTOP_SYNC') ||
        (license.entitlementVersion < 2 && license.hasFeature('POS'));
  }

  Future<DateTime?> getLastProductSync() async {
    final v = await _prefs.getString(_kLastProductSync);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastCustomerSync() async {
    final v = await _prefs.getString(_kLastCustomerSync);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastOrderPush() async {
    final v = await _prefs.getString(_kLastOrderPush);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastCurrencySync() async {
    final v = await _prefs.getString(_kLastCurrencySync);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastCategorySync() async {
    final v = await _prefs.getString(_kLastCategorySync);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastBrandSync() async {
    final v = await _prefs.getString(_kLastBrandSync);
    return v == null ? null : DateTime.tryParse(v);
  }

  Future<DateTime?> getLastOrderSync() async {
    final v = await _prefs.getString(_kLastOrderSync);
    return v == null ? null : DateTime.tryParse(v);
  }

  /// Returns the number of orders waiting to be uploaded to Firestore.
  Future<int> getPendingOrdersCount() async {
    final enabled = await isSyncEnabled();
    if (!enabled) return 0;
    try {
      final result = await _db.db.rawQuery(
        "SELECT COUNT(*) AS count FROM orders WHERE sync_status = 'pending' AND is_archived = 0",
      );
      return (result.first['count'] as int?) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// A financial hold is not an upload queue and must never be presented as
  /// a completed sync, including when only the revision fence remains.
  Future<bool> hasOrderReviewRequired() async {
    final conflicts = await _db.db.query(
      'cloud_order_state',
      columns: ['cloud_id'],
      where: 'conflict IS NOT NULL',
      limit: 1,
    );
    if (conflicts.isNotEmpty) return true;
    final fences = await _db.db.query(
      'cloud_order_refresh_versions',
      columns: ['cloud_id'],
      where: 'must_refresh=1',
      limit: 1,
    );
    return fences.isNotEmpty;
  }

  /// Total pending across every synced entity type, not just orders - used
  /// wherever sync status needs to be genuinely honest (AppShell's
  /// always-visible indicator) rather than only reflecting the one type
  /// [getPendingOrdersCount] originally covered.
  Future<int> getTotalPendingCount() async {
    var total = 0;
    final shopId = await getLinkedShopId();
    if (shopId != null) {
      for (final field in _posPreferenceKeys.keys) {
        if (await _prefs.getString('cloud_pos_pending_${shopId}_$field') !=
            null) {
          total++;
        }
      }
    }
    for (final table in [
      'orders',
      'products',
      'customers',
      'categories',
      'brands',
      'currencies',
      'due_payments',
    ]) {
      final result = await _db.db.rawQuery(
        "SELECT COUNT(*) AS count FROM $table WHERE sync_status = 'pending'"
        "${table == 'orders' ? ' AND is_archived = 0' : ''}",
      );
      total += (result.first['count'] as int?) ?? 0;
    }
    final expenses = await _db.db.rawQuery(
      "SELECT COUNT(*) AS count FROM expenses "
      "WHERE sync_status IN ('pending', 'deleted')",
    );
    total += (expenses.first['count'] as int?) ?? 0;
    final purchases = await _db.db.rawQuery(
      "SELECT COUNT(*) AS count FROM purchases WHERE sync_status = 'pending'",
    );
    total += (purchases.first['count'] as int?) ?? 0;
    final branchCounts = await _db.db.rawQuery(
      "SELECT COUNT(*) AS count FROM stock_count_intents WHERE status IN ('pending','conflict')",
    );
    total += (branchCounts.single['count'] as int?) ?? 0;
    if (shopId != null) {
      total +=
          (await _db.db.rawQuery('''SELECT COUNT(*) count FROM (
        SELECT id FROM return_sync WHERE canonical_id IS NULL AND status<>'cancelled' UNION
        SELECT r.id FROM sale_returns r LEFT JOIN return_sync s ON s.id=r.id WHERE s.id IS NULL
      )''')).single['count']
              as int;
    }
    final expiryPending = await _db.db.query(
      'app_settings',
      columns: ['key'],
      where: "key LIKE 'expiry_batch_attempt_%'",
    );
    total += expiryPending.length;
    return total;
  }

  // ── Token management ───────────────────────────────────────────────────────

  Future<String?> _getValidToken() async {
    if (!PosProductBoundary.legacyShopsEnabled) return null;
    if (_centralAccountsEnabled) {
      final generation = _accountsGeneration;
      try {
        var session = await _accounts.restore();
        if (session == null ||
            await _prefs.getString('cloud_central_product_uid') !=
                session.productUid) {
          return null;
        }
        final linked = await getLinkedShopId();
        if (linked != null &&
            await _prefs.getString('cloud_central_shop_id') != linked) {
          return null;
        }
        if (!session.expiresAt.isAfter(
          DateTime.now().add(const Duration(minutes: 5)),
        )) {
          session = await _accounts.renew();
        }
        if (_admissionExpires == null ||
            !_admissionExpires!.isAfter(DateTime.now().toUtc())) {
          _admissionExpires = await _accounts.admissionLease(session);
        }
        return generation == _accountsGeneration ? session.idToken : null;
      } catch (_) {
        return null;
      } // Background sync pauses; it never launches a sign-in browser.
    }
    if ((await _prefs.getString('cloud_central_product_uid'))?.isNotEmpty ==
        true) {
      return null;
    }
    final credentialGeneration = _legacyCredentialsGeneration;
    final credentialRevision = await _prefs.getString(
      SecretStore.credentialRevisionKey,
    );
    final idToken = await _secrets.get(_kIdToken);
    final expiryStr = await _prefs.getString(_kTokenExpiry);

    if (idToken != null &&
        idToken.isNotEmpty &&
        expiryStr != null &&
        expiryStr.isNotEmpty) {
      final expiry = DateTime.tryParse(expiryStr);
      if (expiry != null &&
          DateTime.now().isBefore(
            expiry.subtract(const Duration(minutes: 5)),
          )) {
        return credentialGeneration == _legacyCredentialsGeneration &&
                await _prefs.getString(SecretStore.credentialRevisionKey) ==
                    credentialRevision
            ? idToken
            : null;
      }
    }

    debugPrint('[CloudSync] _getValidToken: token expired, refreshing');
    return _refreshToken();
  }

  Future<String?> _refreshToken() async {
    final generation = _legacyCredentialsGeneration;
    final revision = await _prefs.getString(SecretStore.credentialRevisionKey);
    final refreshToken = await _secrets.get(_kRefreshToken);
    if (refreshToken == null || refreshToken.isEmpty) {
      debugPrint('[CloudSync] _refreshToken: no refresh token stored');
      return null;
    }

    try {
      final res = await _post(
        Uri.parse(_tokenUrl),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: 'grant_type=refresh_token&refresh_token=$refreshToken',
      );

      debugPrint('[CloudSync] _refreshToken: status=${res.statusCode}');

      if (res.statusCode != 200) {
        debugPrint('[CloudSync] _refreshToken: failed body=${res.body}');
        return null;
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final newIdToken = data['id_token'] as String;
      final newRefreshToken = data['refresh_token'] as String;
      final expiresIn =
          int.tryParse(data['expires_in'] as String? ?? '3600') ?? 3600;
      final expiry = DateTime.now().add(Duration(seconds: expiresIn));

      await _secrets.storeSession(
        idToken: newIdToken,
        refreshToken: newRefreshToken,
        shouldAccept: () => generation == _legacyCredentialsGeneration,
        expectedRevision: revision,
        requireUnchangedRevision: true,
        metadata: {_kTokenExpiry: expiry.toIso8601String()},
      );
      debugPrint('[CloudSync] _refreshToken: OK');
      return generation == _legacyCredentialsGeneration ? newIdToken : null;
    } catch (e) {
      debugPrint('[CloudSync] _refreshToken: error $e');
      return null;
    }
  }

  // ── Shop profile sync ──────────────────────────────────────────────────────

  /// Fetches shop name, phone, address and logo URL from Firestore and updates
  /// the local SQLite shop_profile row.
  static const _posPreferenceKeys = {
    'stockValidationEnabled': 'stock_validation_enabled',
    'shiftFeatureEnabled': 'shift_feature_enabled',
    'productCodeMode': 'product_code_mode',
  };

  /// Apply immediately offline and queue only edits made for the linked shop.
  Future<void> saveShopPosSetting(String field, Object value) async {
    final key = _posPreferenceKeys[field];
    if (key == null ||
        (field == 'productCodeMode'
            ? !const ['required', 'optional', 'hidden'].contains(value)
            : value is! bool)) {
      throw ArgumentError('Invalid POS setting');
    }
    final shopId = await getLinkedShopId();
    await _db.db.transaction((txn) async {
      for (final pref
          in {
            key: value.toString(),
            if (shopId != null)
              'cloud_pos_pending_${shopId}_$field': value.toString(),
          }.entries) {
        await txn.rawInsert(
          'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
          [pref.key, pref.value],
        );
      }
    });
  }

  static Future<CloudSyncResult>? _shopSettingsPush;
  Future<CloudSyncResult> pushPendingShopSettings() {
    return _shopSettingsPush ??= _pushPendingShopSettings().whenComplete(() {
      _shopSettingsPush = null;
    });
  }

  Future<CloudSyncResult> _pushPendingShopSettings() async {
    final shopId = await getLinkedShopId();
    if (shopId == null) return const CloudSyncResult(success: true);
    final pending = <String, String>{};
    for (final field in _posPreferenceKeys.keys) {
      final value = await _prefs.getString(
        'cloud_pos_pending_${shopId}_$field',
      );
      if (value != null) pending[field] = value;
    }
    if (pending.isEmpty) return const CloudSyncResult(success: true);
    final token = await _getValidToken();
    if (token == null) {
      return const CloudSyncResult(success: false, error: 'Session expired.');
    }
    try {
      final uri = Uri.parse('$_firestoreBase/shops/$shopId').replace(
        queryParameters: {
          'updateMask.fieldPaths':
              pending.keys.map((field) => 'posSettings.$field').toList(),
        },
      );
      final res = await _patch(
        uri,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'fields': encodeFirestoreFields({
            'posSettings': {
              for (final entry in pending.entries)
                entry.key:
                    entry.key == 'productCodeMode'
                        ? entry.value
                        : entry.value == 'true',
            },
          }),
        }),
      );
      if (res.statusCode != 200) {
        return const CloudSyncResult(
          success: false,
          error:
              'Shop settings could not sync. Changes are saved on this computer.',
        );
      }
      for (final entry in pending.entries) {
        await _db.db.delete(
          'app_settings',
          where: 'key = ? AND value = ?',
          whereArgs: ['cloud_pos_pending_${shopId}_${entry.key}', entry.value],
        );
      }
      return CloudSyncResult(success: true, count: pending.length);
    } catch (e) {
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  Future<CloudSyncResult> syncShopProfile() async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Session expired.');
      }

      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(success: false, error: 'No linked shop.');
      }

      final settingsPush = await pushPendingShopSettings();
      if (!settingsPush.success) return settingsPush;
      debugPrint('[CloudSync] syncShopProfile: GET shops/$shopId');
      final res = await _get(
        Uri.parse('$_firestoreBase/shops/$shopId'),
        headers: {'Authorization': 'Bearer $token'},
      );

      debugPrint('[CloudSync] syncShopProfile: status=${res.statusCode}');
      if (res.statusCode != 200) {
        debugPrint('[CloudSync] syncShopProfile: error body=${res.body}');
        return const CloudSyncResult(
          success: false,
          error: 'Failed to fetch shop profile.',
        );
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final fields = data['fields'] as Map<String, dynamic>? ?? {};

      final posSettings = _getMapFields(fields['posSettings']);
      for (final entry in _posPreferenceKeys.entries) {
        // Missing fields retain local behavior; an explicit false must apply.
        // An edit made during the request is still waiting to upload.
        final field = posSettings?[entry.key] ?? fields[entry.key];
        String? value;
        if (entry.key == 'productCodeMode') {
          final mode = _getString(field);
          if (const ['required', 'optional', 'hidden'].contains(mode)) {
            value = mode;
          }
        } else {
          value = _getBool(field)?.toString();
        }
        if (value == null) continue;
        await _db.db.transaction((txn) async {
          final pending = await txn.query(
            'app_settings',
            where: 'key = ?',
            whereArgs: ['cloud_pos_pending_${shopId}_${entry.key}'],
          );
          if (pending.isEmpty) {
            await txn.rawInsert(
              'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
              [entry.value, value],
            );
          }
        });
      }

      final name = _extractName(fields);
      final phone =
          _getString(fields['phone']) ?? _getString(fields['phoneNumber']);
      // The web keeps the address per language under translations; older
      // shops have a flat `address`.
      final translations = _getMapFields(fields['translations']);
      String? translated(String lang) {
        final v = _getString(_getMapFields(translations?[lang])?['address']);
        return v == null || v.trim().isEmpty ? null : v;
      }

      final address =
          translated('en') ?? translated('ar') ?? _getString(fields['address']);
      final nameAr = _getString(_getMapFields(translations?['ar'])?['name']);
      final taxId = _getString(fields['taxId']);
      final logoUrl =
          _getString(fields['imageUrl']) ?? // disabled.invalid field
          _getString(fields['logo']) ??
          _getString(fields['logoUrl']) ??
          _getString(fields['logoURL']) ??
          _getString(fields['logoPath']);
      final trackStock = _getBool(fields['stockTrackingEnabled']) ?? false;
      await StockPerBranch.save(_getBool(fields['stockPerBranch']) ?? false);
      final restaurant = _getMapFields(fields['restaurant']);
      await RestaurantSettings.saveCloud(
        enabled: _getBool(restaurant?['enabled']) ?? false,
        tables: _getStringList(restaurant?['tables']),
        serviceChargePercent:
            _getDouble(restaurant?['serviceChargePercent']) ?? 0,
        quickNotes: _getStringList(restaurant?['quickNotes']),
        stations: [
          for (final v
              in (restaurant?['stations']?['arrayValue']?['values'] as List? ??
                  const []))
            decodeFirestoreFields(
              (v as Map)['mapValue']?['fields'] as Map<String, dynamic>?,
            ),
        ],
        autoPrint: _getBool(restaurant?['autoPrint']) ?? false,
      );
      final loyalty = _getMapFields(fields['loyalty']);
      final reward = _getMapFields(loyalty?['reward']);
      _loyaltySettings = LoyaltySettings(
        enabled: _getBool(loyalty?['enabled']) ?? false,
        stampsRequired: _getDouble(loyalty?['stampsRequired'])?.round() ?? 10,
        minOrderAmount: _getDouble(loyalty?['minOrderAmount']) ?? 0,
        rewardEn: _getString(reward?['en']) ?? '',
        rewardAr: _getString(reward?['ar']) ?? '',
      );
      final scaleBarcodeConfigJson = _decodeScaleBarcodeConfig(
        fields['scaleBarcodeConfig'],
      );

      // Cache logo URL in prefs for quick access
      if (logoUrl != null && logoUrl.isNotEmpty) {
        await _prefs.setString(_kLogoUrl, logoUrl);
      }

      // Download shop logo to local storage so it doesn't need to be
      // fetched over the network on every app launch.
      String? localLogoPath;
      if (logoUrl != null && logoUrl.isNotEmpty) {
        try {
          final appDir = (await getApplicationSupportDirectory()).path;
          final ext = _extFromUrl(logoUrl);
          final destPath = p.join(appDir, 'logos', 'cloud_logo$ext');
          final ok = await _downloadImageToFile(logoUrl, destPath);
          if (ok) localLogoPath = destPath;
        } catch (e) {
          debugPrint('[CloudSync] syncShopProfile: logo download error $e');
        }
      }

      await _syncWhishSettings(fields['paymentSettings']);

      // Update shop_profile in SQLite
      final updates = <String, Object?>{};
      if (name.isNotEmpty) updates['name'] = name;
      updates['name_ar'] =
          nameAr == null || nameAr.trim().isEmpty ? null : nameAr.trim();
      if (phone != null) updates['phone'] = phone;
      if (address != null) updates['address'] = address;
      if (taxId != null) updates['tax_id'] = taxId;
      if (logoUrl != null) updates['cloud_logo_url'] = logoUrl;
      if (localLogoPath != null) updates['logo_path'] = localLogoPath;
      updates['track_stock'] = trackStock ? 1 : 0;
      updates['scale_barcode_config'] = scaleBarcodeConfigJson;

      if (updates.isNotEmpty) {
        await _db.db.update(
          'shop_profile',
          updates,
          where: 'id = ?',
          whereArgs: [1],
        );
        debugPrint(
          '[CloudSync] syncShopProfile: updated local profile name=$name',
        );
      }

      shopSettingsRevision.value++;
      return const CloudSyncResult(success: true);
    } catch (e, st) {
      debugPrint('[CloudSync] syncShopProfile: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// The Cave shop's Whish details, kept here for the till (offline); the
  /// QR image is downloaded only when it changed.
  Future<void> _syncWhishSettings(dynamic paymentSettingsField) async {
    try {
      final payment = decodeFirestoreValue(paymentSettingsField);
      final whish = payment is Map ? payment['whish'] : null;
      final current = await WhishSettings.load(_prefs);
      var next = WhishSettings.fromCloud(
        whish is Map ? Map<String, dynamic>.from(whish) : null,
        qrLocalPath: current.qrLocalPath,
      );
      if (next.qrImageUrl.isEmpty) {
        next = WhishSettings.fromCloud(next.toCloud());
      } else if (next.qrImageUrl != current.qrImageUrl || !current.hasQrFile) {
        final dir = p.join(
          (await getApplicationSupportDirectory()).path,
          'logos',
        );
        final dest = p.join(
          dir,
          'whish_qr_${DateTime.now().millisecondsSinceEpoch}${_extFromUrl(next.qrImageUrl)}',
        );
        if (await _downloadImageToFile(next.qrImageUrl, dest)) {
          next = next.copyWith(qrLocalPath: dest);
        }
      }
      await next.save(_prefs);
    } catch (e) {
      debugPrint('[CloudSync] _syncWhishSettings: error $e');
    }
  }

  // ── Entitlement check ──────────────────────────────────────────────────────

  // ── Firestore shop queries ─────────────────────────────────────────────────

  Future<List<CloudSyncShop>> _queryShopsByField(
    String field,
    String value,
    String token,
  ) async {
    try {
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'shops'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': field},
                'op': 'EQUAL',
                'value': {'stringValue': value},
              },
            },
          },
        }),
      );
      return _parseShopResults(res);
    } catch (e) {
      debugPrint('[CloudSync] _queryShopsByField($field): error $e');
      return [];
    }
  }

  Future<List<CloudSyncShop>> _queryShopsArrayContains(
    String field,
    String value,
    String token,
  ) async {
    try {
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'shops'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': field},
                'op': 'ARRAY_CONTAINS',
                'value': {'stringValue': value},
              },
            },
          },
        }),
      );
      return _parseShopResults(res);
    } catch (e) {
      debugPrint('[CloudSync] _queryShopsArrayContains($field): error $e');
      return [];
    }
  }

  List<CloudSyncShop> _parseShopResults(http.Response res) {
    if (res.statusCode != 200) {
      debugPrint('[CloudSync] _parseShopResults: status=${res.statusCode}');
      return [];
    }
    final list = jsonDecode(res.body) as List;
    final shops = <CloudSyncShop>[];
    for (final item in list) {
      if (item is! Map || item['document'] == null) continue;
      final doc = item['document'] as Map<String, dynamic>;
      final docName = doc['name'] as String;
      final shopId = docName.split('/').last;
      final fields = doc['fields'] as Map<String, dynamic>? ?? {};
      final name = _extractName(fields);
      shops.add(
        CloudSyncShop(
          shopId: shopId,
          name: name.isEmpty ? shopId : name,
          logoUrl:
              ['imageUrl', 'logo', 'logoUrl', 'logoURL', 'logoPath']
                  .map((key) => _getString(fields[key])?.trim())
                  .whereType<String>()
                  .where((url) => url.isNotEmpty)
                  .firstOrNull,
        ),
      );
    }
    return shops;
  }

  // ── Product sync (Firestore → SQLite) ─────────────────────────────────────

  Future<CloudSyncResult> syncProductsFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(
          success: false,
          error: 'Session expired. Please re-link your account.',
        );
      }

      final shopId = await getLinkedShopId();
      final stockBranchId = await StockPerBranch.activeBranchId();
      final branchMode = await StockPerBranch.enabled();
      if (shopId == null) {
        return const CloudSyncResult(
          success: false,
          error: 'No linked shop found.',
        );
      }

      debugPrint(
        '[CloudSync] syncProducts: querying /products where shopId=$shopId',
      );

      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'products'},
            ],
            'where': _whereEquals('shopId', shopId),
          },
        }),
      );

      debugPrint('[CloudSync] syncProducts: status=${res.statusCode}');

      if (res.statusCode != 200) {
        debugPrint('[CloudSync] syncProducts: error body=${res.body}');
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${res.statusCode})',
        );
      }

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      debugPrint('[CloudSync] syncProducts: docs=${docs.length}');

      // Resolve app support directory once for all image downloads
      final appDir = (await getApplicationSupportDirectory()).path;

      // Costs are private (productCosts), not on the public product.
      final costs = await _productCosts(shopId, token);
      final catalogBase = await _catalogBase(shopId, token);

      final pendingStock = await pendingStockQuantities();
      var currencyCodes =
          (await _db.db.query(
            'currencies',
            columns: ['code'],
          )).map((row) => row['code'] as String).toSet();
      final requiredCurrencies =
          docs
              .map(
                (item) => inheritedCatalogCurrency(
                  _getString(item['document']['fields']?['currency']),
                  catalogBase,
                ),
              )
              .toSet();
      if (!currencyCodes.containsAll(requiredCurrencies)) {
        await syncCurrenciesFromCloud();
        currencyCodes =
            (await _db.db.query(
              'currencies',
              columns: ['code'],
            )).map((row) => row['code'] as String).toSet();
      }
      final missingCurrencies = <String>{};
      var missingImages = 0;
      int count = 0;
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docId = (doc['name'] as String).split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};

        final name = _extractName(fields);
        if (name.isEmpty) continue;

        final sellPrice = _getDouble(fields['price']) ?? 0.0;
        // Decimal-capable (weight-based products track fractional kg on
        // hand) - _getDouble (not _getInt) so a fractional Firestore value
        // isn't truncated on the way in.
        // Stock per branch: this till sells its own branch's stock.
        final branchStock = _getMapFields(fields['branchStock']);
        final observedQuantity =
            branchMode
                ? (stockBranchId == null
                    ? null
                    : _getDouble(branchStock?[stockBranchId]))
                : _getDouble(fields['stockQuantity']);
        final stockQty = observedQuantity ?? 0;
        final rawSku = _getString(fields['sku'])?.trim() ?? '';
        final sku = rawSku.isNotEmpty ? rawSku : 'cloud_$docId';
        final barcode = _getString(fields['barcode']) ?? '';
        final isActive = _getBool(fields['isAvailable']) ?? true;
        final lowStock = _getDouble(fields['lowStockThreshold']) ?? 5;
        final currency = inheritedCatalogCurrency(
          _getString(fields['currency']),
          catalogBase,
        );
        final reviewKey = 'catalog_currency_review_$docId';
        if (!catalogCurrencyCompatible(
          decodeFirestoreFields(fields),
          catalogBase,
        )) {
          await _db.db.insert('app_settings', {
            'key': reviewKey,
            'value': 'CATALOG_CURRENCY_RECONCILIATION_REQUIRED',
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          await _db.db.delete(
            'app_settings',
            where: 'key = ?',
            whereArgs: [reviewKey],
          );
        }
        if (!currencyCodes.contains(currency)) {
          missingCurrencies.add(currency);
          debugPrint(
            '[CloudSync] product $docId waiting for currency $currency',
          );
          continue;
        }
        final pricingMethod = _getString(fields['pricingMethod']) ?? 'fixed';
        final unit = _getString(fields['unit']);
        final imageUrl =
            _getString(fields['imageUrl']) ??
            _getString(fields['image']) ??
            _getString(fields['imagePath']);

        // Download product image if present; skip if already on disk
        String? localImagePath;
        if (imageUrl != null && imageUrl.isNotEmpty) {
          final ext = _extFromUrl(imageUrl);
          final imgPath = p.join(appDir, 'product_images', 'cloud_$docId$ext');
          final imgFile = File(imgPath);
          if (!imgFile.existsSync()) {
            await _downloadImageToFile(imageUrl, imgPath);
          }
          if (imgFile.existsSync()) localImagePath = imgPath;
          if (localImagePath == null) missingImages++;
        }

        final existingRows = await _db.db.query(
          'products',
          where: 'cloud_id = ?',
          whereArgs: [docId],
        );
        // Resolve category from Firestore categoryId field → local category via cloud_id
        int? localCategoryId;
        final categoryCloudId = _getString(fields['categoryId']);
        if (categoryCloudId != null && categoryCloudId.isNotEmpty) {
          final catRows = await _db.db.query(
            'categories',
            columns: ['id'],
            where: 'cloud_id = ?',
            whereArgs: [categoryCloudId],
            limit: 1,
          );
          if (catRows.isNotEmpty) {
            localCategoryId = catRows.first['id'] as int?;
          }
        }

        // Discount price
        final discountPrice =
            _getDouble(fields['discountPrice']) ??
            _getDouble(fields['discountedPrice']);

        // Description from translations or flat field
        String? description;
        final translations = fields['translations'];
        if (translations is Map) {
          final enMap = (translations['mapValue'] as Map?)?['fields']?['en'];
          if (enMap is Map) {
            final enFields = (enMap['mapValue'] as Map?)?['fields'] as Map?;
            if (enFields != null) {
              description = _getString(enFields['description']);
            }
          }
        }
        description ??= _getString(fields['description']);

        // Resolve brand from Firestore brandId → local brand via cloud_id
        int? localBrandId;
        final brandCloudId = _getString(fields['brandId']);
        if (brandCloudId != null && brandCloudId.isNotEmpty) {
          final brandRows = await _db.db.query(
            'brands',
            columns: ['id'],
            where: 'cloud_id = ?',
            whereArgs: [brandCloudId],
            limit: 1,
          );
          if (brandRows.isNotEmpty) {
            localBrandId = brandRows.first['id'] as int?;
          }
        }

        // Canonical `costPrice`, falling back to the legacy `cost` key
        // earlier desktop pushes wrote. null (not 0) when the cloud has
        // neither - this used to hardcode 0.0 unconditionally, which wiped
        // any cost price entered locally on every single product pull.
        final cloudCost =
            costs[docId] ??
            _getDouble(fields['costPrice']) ??
            _getDouble(fields['cost']);

        final productMap = <String, Object?>{
          'name': name,
          'sku': sku,
          'barcode': barcode,
          if (cloudCost != null) 'cost_price': cloudCost,
          'sell_price': sellPrice,
          'discount_price': discountPrice,
          'description': description,
          if (existingRows.isEmpty ||
              !pendingStock.containsKey(existingRows.first['id']))
            'stock_qty': stockQty,
          'low_stock_threshold': lowStock,
          'currency_code': currency,
          'is_active': isActive ? 1 : 0,
          'cloud_id': docId,
          'pricing_method': pricingMethod,
          'unit': unit,
          if (localCategoryId != null) 'category_id': localCategoryId,
          if (localBrandId != null) 'brand_id': localBrandId,
          if (localImagePath != null) 'image_path': localImagePath,
        };

        await _db.db.transaction((tx) async {
          final currentRows = await tx.query(
            'products',
            where: 'cloud_id=?',
            whereArgs: [docId],
          );
          final current = currentRows.firstOrNull;
          if (current != null &&
              ((observedQuantity != null &&
                      observedQuantity.isFinite &&
                      observedQuantity >= 0) ||
                  (!branchMode && !fields.containsKey('stockQuantity')))) {
            final observed = observedQuantity;
            {
              await tx.insert('stock_count_baselines', {
                'product_id': current['id'],
                'shop_id': shopId,
                'branch_id': stockBranchId ?? '',
                'quantity': observed,
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
          if (current?['sync_status'] == 'pending') return;
          final values = Map<String, Object?>.from(productMap);
          if (observedQuantity == null) values.remove('stock_qty');
          if (current != null) {
            final waiting = await tx.rawQuery(
              "SELECT 1 FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.sync_status='pending' AND o.stock_applied=1 LIMIT 1",
              [current['id']],
            );
            final counts = await tx.query(
              'stock_count_intents',
              where: "product_id=? AND status IN ('pending','conflict')",
              whereArgs: [current['id']],
              limit: 1,
            );
            final received = await tx.query(
              'purchases',
              columns: ['items'],
              where: "status='received' AND sync_status='pending'",
            );
            final pendingReceipt = received.any(
              (row) => (jsonDecode(row['items'] as String) as List).any(
                (raw) =>
                    (raw as Map)['localId'] == current['id'] ||
                    raw['productId'] == docId,
              ),
            );
            final returns = await tx.rawQuery(
              '''SELECT 1 FROM sale_return_items i
              JOIN sale_returns r ON r.id=i.return_id LEFT JOIN return_sync s ON s.id=r.id
              WHERE i.product_id=? AND i.restock=1 AND s.canonical_id IS NULL LIMIT 1''',
              [current['id']],
            );
            if (waiting.isNotEmpty ||
                counts.isNotEmpty ||
                pendingReceipt ||
                returns.isNotEmpty) {
              values.remove('stock_qty');
            }
            await tx.update(
              'products',
              values,
              where: 'id=?',
              whereArgs: [current['id']],
            );
          } else {
            final id = await tx.insert('products', values);
            final observed = observedQuantity;
            if ((observed != null && observed.isFinite && observed >= 0) ||
                (!branchMode && !fields.containsKey('stockQuantity'))) {
              await tx.insert('stock_count_baselines', {
                'product_id': id,
                'shop_id': shopId,
                'branch_id': stockBranchId ?? '',
                'quantity': observed,
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
        });
        count++;
        onProgress?.call(count, docs.length);
      }

      final returnedIds =
          docs
              .map((d) => (d['document']['name'] as String).split('/').last)
              .toSet();
      await _db.db.transaction((tx) async {
        final mapped = await tx.query(
          'products',
          where: 'cloud_id IS NOT NULL',
        );
        for (final product in mapped) {
          final key = 'cloud_product_missing_${product['id']}';
          if (returnedIds.contains(product['cloud_id'])) {
            await tx.delete('app_settings', where: 'key=?', whereArgs: [key]);
          } else {
            await tx.insert('app_settings', {
              'key': key,
              'value': product['cloud_id'],
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            if (product['sync_status'] == 'synced') {
              await tx.update(
                'products',
                {'is_active': 0},
                where: 'id=?',
                whereArgs: [product['id']],
              );
            }
          }
        }
      });
      ProductService.invalidateGlobalCache();

      if (missingCurrencies.isNotEmpty) {
        return CloudSyncResult(
          success: false,
          count: count,
          error: 'MISSING_CURRENCY:${missingCurrencies.join(', ')}',
        );
      }
      await _prefs.setString(
        _kLastProductSync,
        DateTime.now().toIso8601String(),
      );
      debugPrint('[CloudSync] syncProducts: done count=$count');
      return CloudSyncResult(
        success: missingImages == 0,
        count: count,
        error:
            missingImages == 0
                ? null
                : 'Products synced, but $missingImages product image(s) could not download. Sync again to retry.',
      );
    } catch (e, st) {
      debugPrint('[CloudSync] syncProducts: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  // ── Customer sync (Firestore → SQLite) ────────────────────────────────────

  Future<CloudSyncResult> syncCustomersFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(
          success: false,
          error: 'Session expired. Please re-link your account.',
        );
      }

      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(
          success: false,
          error: 'No linked shop found.',
        );
      }

      debugPrint(
        '[CloudSync] syncCustomers: querying /customers where shopId=$shopId',
      );

      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'customers'},
            ],
            'where': _whereEquals('shopId', shopId),
          },
        }),
      );

      debugPrint('[CloudSync] syncCustomers: status=${res.statusCode}');

      if (res.statusCode != 200) {
        debugPrint('[CloudSync] syncCustomers: error body=${res.body}');
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${res.statusCode})',
        );
      }

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      int count = 0;
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docId = (doc['name'] as String).split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};

        final name = _getString(fields['name']) ?? '';
        if (name.isEmpty) continue;

        final existingRows = await _db.db.query(
          'customers',
          where: 'cloud_id = ?',
          whereArgs: [docId],
        );
        if (existingRows.isNotEmpty &&
            existingRows.first['sync_status'] == 'pending') {
          continue;
        }

        final customerMap = {
          'name': name,
          'phone':
              _getString(fields['phoneNumber']) ?? _getString(fields['phone']),
          'email': _getString(fields['email']),
          'address': _getString(fields['address']),
          'city': _getString(fields['city']),
          'image_url': _getString(fields['imageUrl']),
          // Cloud debt is maintained by server order/payment transactions.
          // Credit limit is a separate policy and must never mirror balance.
          'credit_limit':
              _getDouble(fields['creditLimit']) ??
              (existingRows.firstOrNull?['credit_limit'] as num?)?.toDouble(),
          'total_spent': _getDouble(fields['totalSpent']) ?? 0.0,
          'total_orders': _getInt(fields['totalOrders']) ?? 0,
          'notes': _getString(fields['notes']),
          'cloud_id': docId,
        };

        if (existingRows.isEmpty) {
          await _db.db.insert('customers', customerMap);
        } else {
          await _db.db.update(
            'customers',
            customerMap,
            where: 'cloud_id = ?',
            whereArgs: [docId],
          );
        }
        count++;
        onProgress?.call(count, docs.length);
      }

      await _prefs.setString(
        _kLastCustomerSync,
        DateTime.now().toIso8601String(),
      );
      debugPrint('[CloudSync] syncCustomers: done count=$count');
      return CloudSyncResult(success: true, count: count);
    } catch (e, st) {
      debugPrint('[CloudSync] syncCustomers: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  // ── Currency sync (Firestore → SQLite) ────────────────────────────────────

  /// The web uses globalCurrencies plus shops/{id}.currencyConfig. Older
  /// desktop versions wrote per-shop /currencies documents; retain those
  /// overrides while also importing currencies referenced by products.
  Future<CloudSyncResult> syncCurrenciesFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Session expired.');
      }
      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(success: false, error: 'No linked shop.');
      }
      final headers = {'Authorization': 'Bearer $token'};
      final shopResponse = await _get(
        Uri.parse('$_firestoreBase/shops/$shopId'),
        headers: headers,
      );
      if (shopResponse.statusCode != 200) {
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${shopResponse.statusCode})',
        );
      }
      final shopFields = (jsonDecode(shopResponse.body) as Map)['fields'];
      final config = _getMapFields(shopFields?['currencyConfig']);
      final customRates = _getMapFields(config?['customRates']);
      final legacyResponse = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'currencies'},
            ],
            'where': _whereEquals('shopId', shopId),
          },
        }),
      );
      if (legacyResponse.statusCode != 200) {
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${legacyResponse.statusCode})',
        );
      }
      final legacy = <String, Map<String, dynamic>>{};
      for (final row in jsonDecode(legacyResponse.body) as List) {
        final fields = row['document']?['fields'] as Map<String, dynamic>?;
        if (fields == null) continue;
        final code = (_getString(fields['code']) ?? '').trim().toUpperCase();
        if (code.isNotEmpty) legacy[code] = fields;
      }
      final catalog = <String, Map<String, dynamic>>{};
      String? pageToken;
      do {
        final response = await _get(
          Uri.parse('$_firestoreBase/globalCurrencies').replace(
            queryParameters: {
              'pageSize': '100',
              if (pageToken != null) 'pageToken': pageToken,
            },
          ),
          headers: headers,
        );
        if (response.statusCode != 200) {
          return CloudSyncResult(
            success: false,
            error: 'Firestore query failed (${response.statusCode})',
          );
        }
        final page = jsonDecode(response.body) as Map;
        for (final doc in page['documents'] as List? ?? const []) {
          final fields = doc['fields'] as Map<String, dynamic>? ?? {};
          final code = (_getString(fields['code']) ?? '').trim().toUpperCase();
          if (code.isNotEmpty) catalog[code] = fields;
        }
        pageToken = page['nextPageToken'] as String?;
      } while (pageToken != null && pageToken.isNotEmpty);
      final localShop =
          (await _db.db.query('shop_profile', limit: 1)).firstOrNull;
      final legacyBase =
          legacy.entries
              .where((entry) => _getBool(entry.value['isBase']) == true)
              .firstOrNull
              ?.key;
      final base =
          (_getString(config?['baseCurrency']) ??
                  legacyBase ??
                  localShop?['base_currency'] as String? ??
                  'USD')
              .trim()
              .toUpperCase();
      final codes = <String>{
        base,
        ...catalog.keys,
        ...legacy.keys,
        ..._getStringList(
          config?['activeCurrencies'],
        ).map((code) => code.trim().toUpperCase()),
      }..remove('');
      var count = 0;
      final unresolved = <String>{};
      final snapshots = <String, Map<String, Object?>>{};
      final normalized = <String, Map<String, Object?>>{};
      double? commonRate(String code) =>
          _getDouble(customRates?[code]) ??
          _getDouble(catalog[code]?['defaultExchangeRate']) ??
          (code == 'USD' ? 1 : null);
      final commonBase = commonRate(base);
      bool valid(double? value) => value != null && value.isFinite && value > 0;
      for (final code in codes) {
        final rows = await _db.db.query(
          'currencies',
          where: 'code=?',
          whereArgs: [code],
        );
        final existing = rows.firstOrNull;
        if (existing != null) snapshots[code] = existing;
        if (existing?['sync_status'] == 'pending') {
          if (localShop?['base_currency'] != base) unresolved.add(code);
          continue;
        }
        final fields = {...?catalog[code], ...?legacy[code]};
        // Per-shop records are already relative to the shop base. Global and
        // custom rates share a USD anchor and must be divided by that base's
        // anchor rate before entering the local relative-rate catalogue.
        final relative = _getDouble(legacy[code]?['exchangeRate']);
        final anchor = commonRate(code);
        final rate =
            code == base
                ? 1.0
                : relative ??
                    (valid(anchor) && valid(commonBase)
                        ? anchor! / commonBase!
                        : null);
        if (!valid(rate) ||
            (code == base && relative != null && relative != 1)) {
          unresolved.add(code);
          continue;
        }
        normalized[code] = {
          'code': code,
          'name': _getString(fields['name']) ?? existing?['name'] ?? code,
          'name_ar': _getString(fields['nameAr']) ?? existing?['name_ar'],
          'symbol': _getString(fields['symbol']) ?? existing?['symbol'] ?? code,
          'rate_to_base': rate!,
          'is_base': code == base ? 1 : 0,
          'decimal_places':
              _getInt(fields['decimalPlaces']) ??
              existing?['decimal_places'] ??
              currencyPreset(code)?.decimalPlaces ??
              2,
          'symbol_position':
              _getString(fields['symbolPosition']) ??
              existing?['symbol_position'] ??
              'before',
          'sync_status': 'synced',
        };
      }
      if (unresolved.isNotEmpty) {
        return CloudSyncResult(
          success: false,
          error: 'MISSING_CURRENCY:${unresolved.join(', ')}',
        );
      }
      final active =
          config == null
              ? <String>{
                base,
                ...legacy.entries
                    .where(
                      (entry) => _getBool(entry.value['isActive']) != false,
                    )
                    .map((entry) => entry.key),
              }
              : <String>{
                base,
                ..._getStringList(
                  config['activeCurrencies'],
                ).map((code) => code.trim().toUpperCase()),
              };
      await _db.db.transaction((tx) async {
        final currentShop =
            (await tx.query('shop_profile', limit: 1)).firstOrNull;
        if (currentShop?['base_currency'] != localShop?['base_currency']) {
          throw StateError('SYNC_INCOMPLETE');
        }
        for (final entry in normalized.entries) {
          final current =
              (await tx.query(
                'currencies',
                where: 'code=?',
                whereArgs: [entry.key],
              )).firstOrNull;
          final original = snapshots[entry.key];
          if (current != null &&
              (current['sync_status'] == 'pending' ||
                  original == null ||
                  !original.entries.every((e) => current[e.key] == e.value))) {
            throw StateError('SYNC_INCOMPLETE');
          }
          if (current == null) {
            await tx.insert('currencies', entry.value);
          } else {
            await tx.update(
              'currencies',
              entry.value,
              where: 'code=?',
              whereArgs: [entry.key],
            );
          }
          count++;
        }
        await tx.update('shop_profile', {'base_currency': base}, where: 'id=1');
        for (final entry
            in {
              'cloud_active_currency_codes': jsonEncode(active.toList()),
              _kLastCurrencySync: DateTime.now().toIso8601String(),
            }.entries) {
          await tx.insert('app_settings', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
      onProgress?.call(count, codes.length);
      debugPrint(
        '[CloudSync] syncCurrencies: catalog=${catalog.length}, '
        'imported=$count, base=$base',
      );
      return CloudSyncResult(success: true, count: count);
    } catch (e, st) {
      debugPrint('[CloudSync] syncCurrencies: error $e\n$st');
      return CloudSyncResult(success: false, error: '$e');
    }
  }
  // ── Category sync (Firestore → SQLite) ───────────────────────────────────

  Future<CloudSyncResult> syncCategoriesFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Session expired.');
      }

      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(success: false, error: 'No linked shop.');
      }

      debugPrint(
        '[CloudSync] syncCategories: querying /categories where shopId=$shopId',
      );

      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'categories'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );

      if (res.statusCode != 200) {
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${res.statusCode})',
        );
      }

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      int count = 0;
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docId = (doc['name'] as String).split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};

        final name = _extractName(fields);
        if (name.isEmpty) continue;

        // Check by cloud_id first, then by name to avoid duplicates
        final byCloudId = await _db.db.query(
          'categories',
          where: 'cloud_id = ?',
          whereArgs: [docId],
        );
        if (byCloudId.isNotEmpty &&
            byCloudId.first['sync_status'] == 'pending') {
          continue;
        }

        // Extract additional fields
        final imageField = fields['image'];
        String? imageUrl;
        if (imageField is Map) {
          // Try nested object: image.mapValue.fields.url.stringValue
          final mapFields = (imageField['mapValue'] as Map?)?['fields'] as Map?;
          if (mapFields != null) {
            imageUrl = _getString(mapFields['url']);
          }
          // Fallback to direct string
          imageUrl ??= _getString(imageField);
        }
        imageUrl ??= _getString(fields['imageUrl']);
        final displayOrder =
            _getInt(fields['displayOrder']) ?? _getInt(fields['order']) ?? 0;
        final isActive = _getBool(fields['isActive']) ?? true;
        final createdAtStr = fields['createdAt']?['timestampValue'] as String?;
        final updatedAtStr = fields['updatedAt']?['timestampValue'] as String?;

        final catData = <String, Object?>{
          'sync_status': 'synced',
          'name': name,
          'cloud_id': docId,
          'image_url': imageUrl,
          'display_order': displayOrder,
          'is_active': isActive ? 1 : 0,
          'created_at': createdAtStr,
          'updated_at': updatedAtStr,
        };

        if (byCloudId.isNotEmpty) {
          await _db.db.update(
            'categories',
            catData,
            where: 'cloud_id = ?',
            whereArgs: [docId],
          );
        } else {
          final byName = await _db.db.query(
            'categories',
            where: 'name = ?',
            whereArgs: [name],
          );
          if (byName.isNotEmpty) {
            if (byName.first['sync_status'] == 'pending') continue;
            await _db.db.update(
              'categories',
              catData,
              where: 'name = ?',
              whereArgs: [name],
            );
          } else {
            await _db.db.insert('categories', catData);
          }
        }
        count++;
        onProgress?.call(count, docs.length);
      }

      // Resolve parentId in a second pass (all categories must exist first)
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docId = (doc['name'] as String).split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};
        final parentCloudId = _getString(fields['parentId']);
        if (parentCloudId != null && parentCloudId.isNotEmpty) {
          final parentRows = await _db.db.query(
            'categories',
            columns: ['id'],
            where: 'cloud_id = ?',
            whereArgs: [parentCloudId],
            limit: 1,
          );
          if (parentRows.isNotEmpty) {
            await _db.db.update(
              'categories',
              {'parent_id': parentRows.first['id']},
              where: 'cloud_id = ?',
              whereArgs: [docId],
            );
          }
        }
      }

      await _prefs.setString(
        _kLastCategorySync,
        DateTime.now().toIso8601String(),
      );
      debugPrint('[CloudSync] syncCategories: done count=$count');
      return CloudSyncResult(success: true, count: count);
    } catch (e, st) {
      debugPrint('[CloudSync] syncCategories: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  // ── Brand sync (Firestore → local /brands) ──────────────────────────────

  Future<CloudSyncResult> syncBrandsFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Session expired.');
      }

      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(success: false, error: 'No linked shop.');
      }

      debugPrint(
        '[CloudSync] syncBrands: querying /brands where shopId=$shopId',
      );

      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'brands'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );

      if (res.statusCode != 200) {
        return CloudSyncResult(
          success: false,
          error: 'Firestore query failed (${res.statusCode})',
        );
      }

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      int count = 0;
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docId = (doc['name'] as String).split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};

        final name = _extractName(fields);
        if (name.isEmpty) continue;

        // Extract additional fields
        final imageUrl =
            _getString(fields['imageUrl']) ?? _getString(fields['logoUrl']);
        final isActive = _getBool(fields['isActive']) ?? true;
        final displayOrder =
            _getInt(fields['displayOrder']) ?? _getInt(fields['order']) ?? 0;
        final createdAtStr = fields['createdAt']?['timestampValue'] as String?;
        final updatedAtStr = fields['updatedAt']?['timestampValue'] as String?;

        final brandData = <String, Object?>{
          'sync_status': 'synced',
          'name': name,
          'cloud_id': docId,
          'image_url': imageUrl,
          'is_active': isActive ? 1 : 0,
          'display_order': displayOrder,
          'created_at': createdAtStr,
          'updated_at': updatedAtStr,
        };

        // Check by cloud_id first, then by name to avoid duplicates
        final byCloudId = await _db.db.query(
          'brands',
          where: 'cloud_id = ?',
          whereArgs: [docId],
        );

        if (byCloudId.isNotEmpty) {
          if (byCloudId.first['sync_status'] == 'pending') continue;
          await _db.db.update(
            'brands',
            brandData,
            where: 'cloud_id = ?',
            whereArgs: [docId],
          );
        } else {
          final byName = await _db.db.query(
            'brands',
            where: 'name = ?',
            whereArgs: [name],
          );
          if (byName.isNotEmpty) {
            if (byName.first['sync_status'] == 'pending') continue;
            await _db.db.update(
              'brands',
              brandData,
              where: 'name = ?',
              whereArgs: [name],
            );
          } else {
            await _db.db.insert('brands', brandData);
          }
        }
        count++;
        onProgress?.call(count, docs.length);
      }

      await _prefs.setString(_kLastBrandSync, DateTime.now().toIso8601String());
      debugPrint('[CloudSync] syncBrands: done count=$count');
      return CloudSyncResult(success: true, count: count);
    } catch (e, st) {
      debugPrint('[CloudSync] syncBrands: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  // ── Currency push (POS → Firestore /currencies) ─────────────────────────

  /// Finds the Firestore document ID for a currency by shopId + code.
  /// Queries by shopId only (single field – no composite index needed),
  /// then filters by code client-side.
  Future<String?> _findCurrencyDocId(
    String token,
    String shopId,
    String code,
  ) async {
    try {
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'currencies'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List;
        for (final item in list) {
          if (item is Map && item['document'] != null) {
            final fields = item['document']['fields'] as Map<String, dynamic>?;
            final docCode = fields?['code']?['stringValue'] as String?;
            if (docCode == code) {
              final docName = item['document']['name'] as String;
              return docName.split('/').last;
            }
          }
        }
      } else {
        debugPrint(
          '[CloudSync] _findCurrencyDocId: HTTP ${res.statusCode} ${res.body}',
        );
      }
    } catch (e) {
      debugPrint('[CloudSync] _findCurrencyDocId: error $e');
    }
    return null;
  }

  /// Pushes a currency to Firestore `/currencies`.
  /// Creates if not exists, updates if found.
  Future<bool> pushCurrencyToCloud(CurrencyEntity c) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      final shopRows = await _db.db.query('shop_profile', limit: 1);
      final baseCurrency =
          shopRows.isNotEmpty
              ? (shopRows.first['base_currency'] as String? ?? 'USD')
              : 'USD';
      final isBase = c.code == baseCurrency;
      final now = DateTime.now().toUtc().toIso8601String();

      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'code': {'stringValue': c.code},
        'name': {'stringValue': c.name},
        'nameAr': {'stringValue': c.nameAr ?? ''},
        'symbol': {'stringValue': c.symbol},
        'exchangeRate': {'doubleValue': c.rateToBase},
        'isBase': {'booleanValue': isBase},
        'decimalPlaces': {'integerValue': '${c.decimalPlaces}'},
        'symbolPosition': {'stringValue': c.symbolPosition},
        'spaceBetweenAmountAndSymbol': {'booleanValue': true},
        'isActive': {'booleanValue': true},
        'updatedAt': {'timestampValue': now},
      };

      final existingDocId = await _findCurrencyDocId(token, shopId, c.code);

      if (existingDocId != null) {
        // Update existing document
        debugPrint(
          '[CloudSync] pushCurrency: updating ${c.code} (doc=$existingDocId)',
        );
        final res = await _patch(
          Uri.parse('$_firestoreBase/currencies/$existingDocId'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': fields}),
        );
        if (res.statusCode != 200) {
          debugPrint(
            '[CloudSync] pushCurrency PATCH failed: ${res.statusCode} ${res.body}',
          );
          return false;
        }
      } else {
        // Create new document
        debugPrint('[CloudSync] pushCurrency: creating ${c.code}');
        fields['createdAt'] = {'timestampValue': now};
        final res = await _post(
          Uri.parse('$_firestoreBase/currencies'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': fields}),
        );
        if (res.statusCode != 200) {
          debugPrint(
            '[CloudSync] pushCurrency POST failed: ${res.statusCode} ${res.body}',
          );
          return false;
        }
      }
      final snapshot =
          c.toMap()
            ..remove('sync_status')
            ..remove('is_base');
      return await _ackCatalogSnapshot(
        'currencies',
        c.code,
        snapshot,
        key: 'code',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushCurrencyToCloud: error $e');
      return false;
    }
  }

  /// Pushes a locally created/edited category to Firestore `/categories`.
  /// Categories/brands aren't plan-limited resources (unlike products/
  /// customers); the server validates catalog allowances - and
  /// updates are masked to the fields the desktop manages (see
  /// [updateMaskQuery]) so the web's Arabic name and image survive.
  Future<bool> pushCategoryToCloud(int localId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      final rows = await _db.db.query(
        'categories',
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final cat = rows.first;
      final cloudId = cat['cloud_id'] as String?;
      final now = DateTime.now().toUtc().toIso8601String();

      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'name': {'stringValue': cat['name'] as String? ?? ''},
        // The web and mobile read the name from translations first.
        'translations': {
          'mapValue': {
            'fields': {
              'en': {
                'mapValue': {
                  'fields': {
                    'name': {'stringValue': cat['name'] as String? ?? ''},
                  },
                },
              },
            },
          },
        },
        'imageUrl':
            (cat['image_url'] as String?)?.isNotEmpty == true
                ? {'stringValue': cat['image_url'] as String}
                : {'nullValue': null},
        'displayOrder': {
          'integerValue': '${cat['display_order'] as int? ?? 0}',
        },
        'isActive': {'booleanValue': (cat['is_active'] as int? ?? 1) == 1},
        'updatedAt': {'timestampValue': now},
      };

      if (cloudId != null && cloudId.isNotEmpty) {
        // Leaves the Arabic name and anything else set elsewhere alone.
        final mask = updateMaskQuery([
          ...fields.keys.where((k) => k != 'translations'),
          'translations.en.name',
        ]);
        final res = await _patch(
          Uri.parse('$_firestoreBase/categories/$cloudId?$mask'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': fields}),
        );
        if (res.statusCode != 200) return false;
      } else {
        fields['createdAt'] = {'timestampValue': now};
        final newDocId = await _createCatalogRecord(
          'categories',
          shopId,
          localId,
          fields,
        );
        await _db.db.update(
          'categories',
          {'cloud_id': newDocId},
          where: 'id = ?',
          whereArgs: [localId],
        );
      }
      final acknowledged = await _ackCatalogSnapshot(
        'categories',
        localId,
        cat,
      );
      return acknowledged;
    } catch (e) {
      debugPrint('[CloudSync] pushCategoryToCloud: error $e');
      return false;
    }
  }

  /// Pushes a locally created/edited brand to Firestore `/brands`. See
  /// [pushCategoryToCloud]'s doc comment - same reasoning applies here.
  Future<bool> pushBrandToCloud(int localId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      final rows = await _db.db.query(
        'brands',
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final brand = rows.first;
      final cloudId = brand['cloud_id'] as String?;
      final now = DateTime.now().toUtc().toIso8601String();

      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'name': {'stringValue': brand['name'] as String? ?? ''},
        // The web and mobile read the name from translations first.
        'translations': {
          'mapValue': {
            'fields': {
              'en': {
                'mapValue': {
                  'fields': {
                    'name': {'stringValue': brand['name'] as String? ?? ''},
                  },
                },
              },
            },
          },
        },
        'imageUrl':
            (brand['image_url'] as String?)?.isNotEmpty == true
                ? {'stringValue': brand['image_url'] as String}
                : {'nullValue': null},
        'displayOrder': {
          'integerValue': '${brand['display_order'] as int? ?? 0}',
        },
        'isActive': {'booleanValue': (brand['is_active'] as int? ?? 1) == 1},
        'updatedAt': {'timestampValue': now},
      };

      if (cloudId != null && cloudId.isNotEmpty) {
        // Leaves the Arabic name and anything else set elsewhere alone.
        final mask = updateMaskQuery([
          ...fields.keys.where((k) => k != 'translations'),
          'translations.en.name',
        ]);
        final res = await _patch(
          Uri.parse('$_firestoreBase/brands/$cloudId?$mask'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': fields}),
        );
        if (res.statusCode != 200) return false;
      } else {
        fields['createdAt'] = {'timestampValue': now};
        final newDocId = await _createCatalogRecord(
          'brands',
          shopId,
          localId,
          fields,
        );
        await _db.db.update(
          'brands',
          {'cloud_id': newDocId},
          where: 'id = ?',
          whereArgs: [localId],
        );
      }
      final acknowledged = await _ackCatalogSnapshot('brands', localId, brand);
      return acknowledged;
    } catch (e) {
      debugPrint('[CloudSync] pushBrandToCloud: error $e');
      return false;
    }
  }

  /// Deletes a currency from Firestore `/currencies` by shopId + code.
  Future<bool> deleteCurrencyFromCloud(String code) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      final docId = await _findCurrencyDocId(token, shopId, code);
      if (docId == null) return true; // Already gone

      final res = await _delete(
        Uri.parse('$_firestoreBase/currencies/$docId'),
        headers: {'Authorization': 'Bearer $token'},
      );
      return res.statusCode == 200;
    } catch (e) {
      debugPrint('[CloudSync] deleteCurrencyFromCloud: error $e');
      return false;
    }
  }

  /// Updates `isBase` flags on all currencies for the linked shop in Firestore.
  /// Sets `isBase: true` on [newBaseCode] and `isBase: false` on all others.
  Future<bool> pushBaseCurrencyToCloud(String newBaseCode) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      // Fetch all currencies for this shop
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'currencies'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );

      if (res.statusCode != 200) return false;

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      final now = DateTime.now().toUtc().toIso8601String();

      // Update each document's isBase flag
      for (final item in docs) {
        final doc = item['document'] as Map<String, dynamic>;
        final docName = doc['name'] as String;
        final docId = docName.split('/').last;
        final fields = doc['fields'] as Map<String, dynamic>? ?? {};
        final code = _getString(fields['code']) ?? '';

        await _patch(
          Uri.parse(
            '$_firestoreBase/currencies/$docId?updateMask.fieldPaths=isBase&updateMask.fieldPaths=updatedAt',
          ),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'fields': {
              'isBase': {'booleanValue': code == newBaseCode},
              'updatedAt': {'timestampValue': now},
            },
          }),
        );
      }

      return true;
    } catch (e) {
      debugPrint('[CloudSync] pushBaseCurrencyToCloud: error $e');
      return false;
    }
  }

  // ── Order push (SQLite → Firestore /orders) ─────────────────────────────

  Future<bool> _matchesOrderIntentContext(
    Map<String, Object?> row,
    String token,
    String shopId,
  ) async {
    final actor = uidFromIdToken(token);
    if (actor == null ||
        actor.isEmpty ||
        !_orderIntentBoundTo(row, actor, shopId)) {
      return false;
    }
    return await cachedCloudActorForIntent() == actor &&
        await getLinkedShopId() == shopId;
  }

  static bool _orderIntentBoundTo(
    Map<String, Object?> row,
    String actor,
    String shopId,
  ) => row['cloud_actor_uid'] == actor && row['cloud_shop_id'] == shopId;

  Future<void> _sendFrozenOrder({
    required int orderId,
    required String actor,
    required String shopId,
    required String token,
    required String baseline,
  }) async {
    final legacyGeneration = _legacyCredentialsGeneration;
    final accountsGeneration = _accountsGeneration;
    final session = await _db.db.transaction(_wireSessionSnapshot);
    if (!await _matchesOrderIntentContext(
      {'cloud_actor_uid': actor, 'cloud_shop_id': shopId},
      token,
      shopId,
    )) {
      throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
    }
    final frozen = await _db.db.transaction((tx) async {
      final current = await _wireOrderSnapshot(tx, orderId);
      if (current != baseline) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      return (await _loadFrozenOrderForCurrent(
        tx,
        orderId: orderId,
        actor: actor,
        shop: shopId,
        currentSnapshot: current,
      )).intent;
    });
    final result = await _callFunction('createCapacityOrder', frozen.envelope);
    if (!ExactWireIntentStore.verifyOrderOutcome(
          frozen,
          result,
          actor: actor,
        ) ||
        result['intentCurrentChanged'] is! bool) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    final requiredRevision =
        result['intentCurrentChanged'] == true
            ? _revisionFromServer(result['intentCurrentRevision'])
            : null;
    if (result['intentCurrentChanged'] == true && requiredRevision == null) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    if (!await _matchesOrderIntentContext(
      {'cloud_actor_uid': actor, 'cloud_shop_id': shopId},
      token,
      shopId,
    )) {
      throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
    }
    await _db.db.transaction((tx) async {
      if (legacyGeneration != _legacyCredentialsGeneration ||
          accountsGeneration != _accountsGeneration ||
          await _wireSessionSnapshot(tx) != session) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
      final latest = await _wireOrderSnapshot(tx, orderId);
      final loaded = await _loadFrozenOrderForCurrent(
        tx,
        orderId: orderId,
        actor: actor,
        shop: shopId,
        currentSnapshot: latest,
      );
      if (loaded.intent.payload != frozen.payload ||
          loaded.intent.fingerprint != frozen.fingerprint) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final paymentIds = loaded.includedPaymentIds;
      if (result['intentCurrentChanged'] == true) {
        final payload = jsonDecode(frozen.payload) as Map;
        final cloudId = payload['orderId'];
        if (cloudId is! String || cloudId.isEmpty) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        final state = await tx.query(
          'cloud_order_state',
          where: 'cloud_id=?',
          whereArgs: [cloudId],
        );
        final previous = state.firstOrNull;
        if (previous?['conflict'] != null &&
            previous?['conflict'] != 'ORDER_RECONCILIATION_REQUIRED') {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        final oldVersions = await tx.query(
          'cloud_order_refresh_versions',
          where: 'cloud_id=?',
          whereArgs: [cloudId],
        );
        final old = oldVersions.firstOrNull;
        final oldRevision =
            old == null
                ? null
                : _revisionFromServer({
                  'seconds': old['seconds'],
                  'nanos': old['nanos'],
                });
        if (old != null && old['must_refresh'] == 1 && oldRevision == null) {
          // A manual hold with no trusted revision cannot be cleared by an
          // unrelated or delayed acknowledgement.
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        final floor =
            oldRevision != null &&
                    _compareRevision(oldRevision, requiredRevision!) > 0
                ? oldRevision
                : requiredRevision!;
        await tx.insert('cloud_order_refresh_versions', {
          'cloud_id': cloudId,
          'seconds': floor.seconds,
          'nanos': floor.nanos,
          'must_refresh': 1,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await tx.insert('cloud_order_state', {
          'cloud_id': cloudId,
          'order_id': orderId,
          'snapshot_json':
              previous?['snapshot_json'] ?? '{"requires_refresh":true}',
          'receipt_json': previous?['receipt_json'],
          'remote_updated_at': previous?['remote_updated_at'],
          'conflict': 'ORDER_RECONCILIATION_REQUIRED',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final id in paymentIds) {
        await tx.update(
          'due_payments',
          {'sync_status': 'synced'},
          where: 'id=? AND order_id=? AND sync_status=?',
          whereArgs: [id, orderId, 'pending'],
        );
      }
      await tx.update(
        'orders',
        {'sync_status': 'synced'},
        where: 'id=?',
        whereArgs: [orderId],
      );
      if (legacyGeneration != _legacyCredentialsGeneration ||
          accountsGeneration != _accountsGeneration) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
    });
  }

  /// Pushes [order] and its [items] to the Firestore `/orders` collection
  /// using the web app's `OrderRecord` schema, then marks local sync_status.
  Future<CloudSyncResult> pushOrderToCloud(
    OrderEntity order,
    List<OrderItemEntity> items, [
    List<OrderTenderEntity> tenders = const [],
  ]) async {
    try {
      final token = await _getValidToken();
      if (token == null) return const CloudSyncResult(success: false);

      final shopId = await getLinkedShopId();
      if (shopId == null) return const CloudSyncResult(success: false);

      final ok = await _pushRawOrderToCloud(
        token: token,
        shopId: shopId,
        orderId: order.id,
        savedCloudId: order.cloudId,
        receiptNumber: order.receiptNumber,
        createdAt: order.createdAt,
        customerId: order.customerId,
        notes: order.notes,
        subtotal: order.subtotal,
        discountAmount: order.discountAmount,
        taxAmount: order.taxAmount,
        totalAmount: order.totalAmount,
        paidAmount: order.paidAmount,
        dueAmount: order.dueAmount,
        currencyCode: order.currencyCode,
        currencyDecimalPlaces: order.currencyDecimalPlaces,
        exchangeRate: order.exchangeRate,
        paymentMethod: order.paymentMethod,
        status: order.status,
        itemRows:
            items
                .map(
                  (i) => {
                    'product_id': i.productId,
                    'product_name': i.productName,
                    'qty': i.qty,
                    'unit_price': i.unitPrice,
                    'discount': i.discount,
                    'line_total': i.lineTotal,
                    'unit_cost': i.unitCost,
                    'note': i.note,
                  },
                )
                .toList(),
        tenderRows: tenders.map((r) => r.toMap()).toList(),
        stockApplied: order.stockApplied,
        loyaltyRedeemed: order.loyaltyRedeemed,
        tableNumber: order.tableNumber,
        serviceCharge: order.serviceCharge,
        serviceChargePercent: order.serviceChargePercent,
      );

      if (ok) {
        await _prefs.setString(
          _kLastOrderPush,
          DateTime.now().toIso8601String(),
        );
        return const CloudSyncResult(success: true, count: 1);
      }
      final reason = await _prefs.getString('cloud_order_sync_error');
      return CloudSyncResult(
        success: false,
        error: reason?.isNotEmpty == true ? reason : null,
      );
    } catch (e) {
      debugPrint('[CloudSync] pushOrderToCloud: error $e');
      return const CloudSyncResult(success: false);
    }
  }

  /// Payments taken on any order (dues) that haven't reached the cloud.
  Future<int> retryPendingDuePayments() async {
    if (!await isSyncEnabled()) return 0;
    final rows = await _db.db.rawQuery(
      "SELECT id, order_id, amount, method, user_id, paid_at FROM due_payments WHERE sync_status = 'pending' ORDER BY id LIMIT 50",
    );
    var pushed = 0;
    for (final r in rows) {
      final ok = await pushDuePaymentToCloud(
        orderId: r['order_id'] as int,
        localPaymentId: r['id'] as int,
        amount: (r['amount'] as num).toDouble(),
        method: r['method'] as String? ?? 'cash',
        userId: r['user_id'] as int? ?? 1,
        paidAt: r['paid_at'] as String?,
      );
      if (ok) pushed++;
    }
    return pushed;
  }

  /// Retries all orders with [sync_status = 'pending'].
  Future<CloudSyncResult> retryPendingOrders({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final enabled = await isSyncEnabled();
      if (!enabled) {
        return const CloudSyncResult(success: false, error: 'Not linked.');
      }

      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Session expired.');
      }

      final shopId = await getLinkedShopId();
      if (shopId == null) return const CloudSyncResult(success: false);

      final pendingOrders = await _db.db.rawQuery(
        "SELECT * FROM orders WHERE sync_status = 'pending' AND is_archived = 0 ORDER BY created_at ASC",
      );

      debugPrint(
        '[CloudSync] retryPendingOrders: ${pendingOrders.length} pending',
      );

      if (pendingOrders.isEmpty) {
        return const CloudSyncResult(success: true, count: 0);
      }

      int successCount = 0;
      String? reconciliationError;
      for (final row in pendingOrders) {
        final orderId = row['id'] as int;
        final itemRows = await _db.db.rawQuery(
          'SELECT * FROM order_items WHERE order_id = ?',
          [orderId],
        );
        final tenderRows = await _db.db.rawQuery(
          'SELECT * FROM order_tenders WHERE order_id = ?',
          [orderId],
        );

        final ok = await _pushRawOrderToCloud(
          token: token,
          shopId: shopId,
          orderId: orderId,
          savedCloudId: row['cloud_id'] as String?,
          receiptNumber: row['receipt_number'] as String?,
          createdAt: row['created_at'] as String? ?? '',
          customerId: row['customer_id'] as int?,
          notes: row['notes'] as String?,
          subtotal: (row['subtotal'] as num?)?.toDouble() ?? 0,
          discountAmount: (row['discount_amount'] as num?)?.toDouble() ?? 0,
          taxAmount: (row['tax_amount'] as num?)?.toDouble() ?? 0,
          totalAmount: (row['total_amount'] as num?)?.toDouble() ?? 0,
          paidAmount: (row['paid_amount'] as num?)?.toDouble() ?? 0,
          dueAmount: (row['due_amount'] as num?)?.toDouble() ?? 0,
          currencyCode: row['currency_code'] as String? ?? 'USD',
          currencyDecimalPlaces: row['currency_decimal_places'] as int?,
          exchangeRate: (row['exchange_rate'] as num?)?.toDouble() ?? 1.0,
          paymentMethod: row['payment_method'] as String? ?? 'cash',
          status: row['status'] as String? ?? 'completed',
          itemRows: itemRows.map((r) => Map<String, dynamic>.from(r)).toList(),
          tenderRows:
              tenderRows.map((r) => Map<String, dynamic>.from(r)).toList(),
          stockApplied: row['stock_applied'] == 1,
          loyaltyRedeemed: (row['loyalty_redeemed'] as int?) == 1,
          tableNumber: row['table_number'] as String?,
          serviceCharge: (row['service_charge'] as num?)?.toDouble() ?? 0,
          serviceChargePercent:
              (row['service_charge_percent'] as num?)?.toDouble() ?? 0,
        );

        if (ok) {
          successCount++;
          // Cloud stock was updated in the server's order transaction.
        } else {
          debugPrint('[CloudSync] retryPendingOrders: failed orderId=$orderId');
          final reason = await _prefs.getString('cloud_order_sync_error');
          if (reason?.isNotEmpty == true) reconciliationError = reason;
          if (await _prefs.getString('cloud_order_quota_error') ==
              'CLOUD_ORDER_LIMIT') {
            break;
          }
        }
        onProgress?.call(successCount, pendingOrders.length);
      }

      if (successCount > 0) {
        await _prefs.setString(
          _kLastOrderPush,
          DateTime.now().toIso8601String(),
        );
      }

      debugPrint(
        '[CloudSync] retryPendingOrders: pushed $successCount/${pendingOrders.length}',
      );
      return CloudSyncResult(
        success: successCount == pendingOrders.length,
        count: successCount,
        error:
            successCount == pendingOrders.length
                ? null
                : reconciliationError ??
                    (await _prefs.getString('cloud_order_quota_error') ==
                            'CLOUD_ORDER_LIMIT'
                        ? 'CLOUD_ORDER_LIMIT'
                        : 'Some orders are still pending sync.'),
      );
    } catch (e, st) {
      debugPrint('[CloudSync] retryPendingOrders: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Maps POS status → web app status.
  String _mapOrderStatus(
    String posStatus,
    double paidAmount,
    double totalAmount,
  ) {
    if (paidAmount <= 0) return 'unpaid';
    if (paidAmount >= totalAmount) return 'paid';
    return 'partially_paid';
  }

  /// Resolves a local customer ID to its Firestore `cloud_id`.
  Future<String?> _resolveCustomerCloudId(int? localId) async {
    if (localId == null) return null;
    final rows = await _db.db.query(
      'customers',
      columns: ['cloud_id'],
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['cloud_id'] as String?;
  }

  /// Resolves a local product ID to its Firestore `cloud_id`.
  Future<String?> _resolveProductCloudId(int localId) async {
    final rows = await _db.db.query(
      'products',
      columns: ['cloud_id'],
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['cloud_id'] as String?;
  }

  /// Gets or creates a "Walk-in Customer" in Firestore for orders without a customer.
  Future<String?> _getOrCreateWalkInCustomerId(
    String token,
    String shopId,
  ) async {
    // Check cache first
    final cached = await _prefs.getString(_kWalkInCustomerId);
    if (cached != null && cached.isNotEmpty) return cached;

    try {
      // Query for existing walk-in customer (by shopId only, filter name client-side)
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'customers'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );

      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List;
        for (final item in list) {
          if (item is Map && item['document'] != null) {
            final fields = item['document']['fields'] as Map<String, dynamic>?;
            final name = fields?['name']?['stringValue'] as String?;
            if (name == 'Walk-in Customer') {
              final docName = item['document']['name'] as String;
              final docId = docName.split('/').last;
              await _prefs.setString(_kWalkInCustomerId, docId);
              return docId;
            }
          }
        }
      }

      // Create walk-in customer
      final now = DateTime.now().toUtc().toIso8601String();
      final createRes = await _post(
        Uri.parse('$_firestoreBase/customers'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'fields': {
            'name': {'stringValue': 'Walk-in Customer'},
            'shopId': {'stringValue': shopId},
            'active': {'booleanValue': true},
            'createdAt': {'timestampValue': now},
            'updatedAt': {'timestampValue': now},
          },
        }),
      );

      if (createRes.statusCode == 200) {
        final data = jsonDecode(createRes.body) as Map<String, dynamic>;
        final docName = data['name'] as String;
        final docId = docName.split('/').last;
        await _prefs.setString(_kWalkInCustomerId, docId);
        return docId;
      }
    } catch (e) {
      debugPrint('[CloudSync] _getOrCreateWalkInCustomerId: error $e');
    }
    return null;
  }

  /// Pushes a single order to Firestore `/orders` matching the web app's
  /// `OrderRecord.toJSON()` schema.
  Future<bool> _pushRawOrderToCloud({
    required String token,
    required String shopId,
    required int orderId,
    String? savedCloudId,
    String? receiptNumber,
    required String createdAt,
    int? customerId,
    String? notes,
    required double subtotal,
    required double discountAmount,
    required double taxAmount,
    required double totalAmount,
    required double paidAmount,
    required double dueAmount,
    required String currencyCode,
    int? currencyDecimalPlaces,
    required double exchangeRate,
    required String paymentMethod,
    required String status,
    required List<Map<String, dynamic>> itemRows,
    List<Map<String, dynamic>> tenderRows = const [],
    bool stockApplied = false,
    bool loyaltyRedeemed = false,
    String? tableNumber,
    double serviceCharge = 0,
    double serviceChargePercent = 0,
  }) async {
    try {
      await _prefs.setString('cloud_order_sync_error', '');
      await _prefs.setString('cloud_order_quota_error', '');
      final actor = uidFromIdToken(token);
      if (actor == null ||
          actor.isEmpty ||
          !await _matchesOrderIntentContext(
            {'cloud_actor_uid': actor, 'cloud_shop_id': shopId},
            token,
            shopId,
          )) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
      final prepared = await _db.db.transaction((tx) async {
        final journal = await tx.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-create', orderId],
        );
        if (journal.length != 1 ||
            journal.single['actor_uid'] != actor ||
            journal.single['shop_id'] != shopId) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        return (
          baseline: await _wireOrderSnapshot(tx, orderId),
          resolution: await _wireOrderResolutionSnapshot(tx, orderId),
          frozen: journal.single['payload'] != null,
        );
      });
      if (prepared.frozen) {
        await _sendFrozenOrder(
          orderId: orderId,
          actor: actor,
          shopId: shopId,
          token: token,
          baseline: prepared.baseline,
        );
        return true;
      }
      // Freeze payment state together. An offline due can be collected after
      // the original OrderEntity was returned but before its first upload.
      final snapshot = await _db.db.transaction((txn) async {
        final orders = await txn.query(
          'orders',
          where: 'id=?',
          whereArgs: [orderId],
        );
        final payments = await txn.query(
          'due_payments',
          where: 'order_id=?',
          whereArgs: [orderId],
          orderBy: 'id',
        );
        if (orders.isEmpty ||
            !_orderIntentBoundTo(orders.first, actor, shopId)) {
          throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
        }
        for (final payment in payments) {
          if (!_orderIntentBoundTo(payment, actor, shopId)) {
            throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
          }
        }
        await _eligibleEmbeddedPayments(txn, orderId, actor, shopId);
        return (order: orders.firstOrNull, payments: payments);
      });
      final current = snapshot.order;
      if (current == null) return false;
      createdAt = current['created_at'] as String;
      savedCloudId = current['cloud_id'] as String?;
      receiptNumber = current['receipt_number'] as String?;
      customerId = current['customer_id'] as int?;
      notes = current['notes'] as String?;
      subtotal = (current['subtotal'] as num).toDouble();
      discountAmount = (current['discount_amount'] as num).toDouble();
      taxAmount = (current['tax_amount'] as num).toDouble();
      exchangeRate = (current['exchange_rate'] as num).toDouble();
      paymentMethod = current['payment_method'] as String;
      stockApplied = current['stock_applied'] == 1;
      loyaltyRedeemed = current['loyalty_redeemed'] == 1;
      tableNumber = current['table_number'] as String?;
      serviceCharge = (current['service_charge'] as num).toDouble();
      serviceChargePercent =
          (current['service_charge_percent'] as num).toDouble();
      itemRows =
          (await _db.db.query(
            'order_items',
            where: 'order_id=?',
            whereArgs: [orderId],
            orderBy: 'id',
          )).map((r) => Map<String, dynamic>.from(r)).toList();
      tenderRows =
          (await _db.db.query(
            'order_tenders',
            where: 'order_id=?',
            whereArgs: [orderId],
            orderBy: 'id',
          )).map((r) => Map<String, dynamic>.from(r)).toList();
      paidAmount = (current['paid_amount'] as num).toDouble();
      dueAmount = (current['due_amount'] as num).toDouble();
      totalAmount = (current['total_amount'] as num).toDouble();
      status = current['status'] as String;
      currencyCode = current['currency_code'] as String;
      currencyDecimalPlaces = current['currency_decimal_places'] as int?;
      final paymentPrecision = MoneyPrecision(
        currencyDecimalPlaces ??
            currencyPreset(currencyCode)?.decimalPlaces ??
            2,
      );
      for (final payment in snapshot.payments) {
        final value = (payment['amount'] as num).toDouble();
        if (!value.isFinite || value != paymentPrecision.round(value)) {
          throw StateError('CURRENCY_PRECISION_RECONCILIATION_REQUIRED');
        }
      }
      final initialPaidUnits =
          paymentPrecision.units(paidAmount) -
          snapshot.payments.fold<int>(
            0,
            (sum, row) =>
                sum + paymentPrecision.units((row['amount'] as num).toDouble()),
          );
      if (initialPaidUnits < 0) {
        return false; // Ambiguous legacy history needs reconciliation.
      }
      // The branch this computer is set to (Settings > Shop), if any.
      final branchId = current['branch_id'] as String?;
      final branchName = current['branch_name'] as String?;
      if (await StockPerBranch.enabled() &&
          (branchId == null || branchId.isEmpty)) {
        throw StateError('BRANCH_RECONCILIATION_REQUIRED');
      }
      // The customer's phone travels with the order, so loyalty stamps
      // count even when the customer hasn't synced to the cloud yet.
      String? customerPhone;
      if (customerId != null) {
        final rows = await _db.db.query(
          'customers',
          columns: ['phone'],
          where: 'id = ?',
          whereArgs: [customerId],
          limit: 1,
        );
        final phone = rows.isEmpty ? null : rows.first['phone'] as String?;
        if (phone != null && phone.trim().isNotEmpty) customerPhone = phone;
      }
      final docId = ReviewLink.cloudOrderId(
        orderId,
        createdAt,
        savedId: savedCloudId,
      );
      if (await _getDocStrict('deletedOrders/$docId', token) != null) {
        throw StateError('ORDER_DELETED_RECONCILIATION_REQUIRED');
      }
      // The customer's review link code (same one the receipt carries).
      final reviewToken = await ReviewLink.token(docId);

      final createdAtDt = parseRecordedUtc(createdAt);
      if (createdAtDt == null) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final now = DateTime.now().toUtc();

      // Every named customer must have its own acknowledged mapping, even on
      // fully paid sales. Never silently attribute a named sale to walk-in.
      String? customerCloudId = await _resolveCustomerCloudId(customerId);
      String customerName = 'Walk-in Customer';
      if (customerId != null) {
        final customers = await _db.db.query(
          'customers',
          where: 'id=?',
          whereArgs: [customerId],
        );
        if (customers.isEmpty) return false;
        customerName = customers.single['name'] as String;
        if (customerCloudId == null ||
            customerCloudId.isEmpty ||
            customers.single['sync_status'] == 'pending') {
          final result = await pushCustomerToCloud(customerId);
          if (!result.success) return false;
          customerCloudId = result.cloudId;
        }
        if (customerCloudId == null || customerCloudId.isEmpty) return false;
      } else {
        customerCloudId = await _getOrCreateWalkInCustomerId(token, shopId);
      }

      // Generate invoice ID: INV-YYYY-POS-{orderId}
      final year = createdAtDt.year;
      final invoiceId =
          receiptNumber ??
          'INV-$year-POS-${orderId.toString().padLeft(5, '0')}';

      // Map status
      final webStatus = _mapOrderStatus(status, paidAmount, totalAmount);

      // Mixed-currency detail (see order_tenders' table comment in
      // app_database.dart) - absent/empty for a plain single-currency
      // sale, exactly like today.
      final tenderValues = <Map<String, dynamic>>[
        for (final r in tenderRows)
          {
            'mapValue': {
              'fields': {
                'kind': {'stringValue': '${r['kind']}'},
                'currency': {'stringValue': '${r['currency_code']}'},
                'amount': {
                  'doubleValue': (r['amount'] as num?)?.toDouble() ?? 0,
                },
                'amountInBase': {
                  'doubleValue': (r['amount_in_base'] as num?)?.toDouble() ?? 0,
                },
              },
            },
          },
      ];

      // Build items array matching OrderLineItem.toJSON()
      final itemValues = <Map<String, dynamic>>[];
      for (final r in itemRows) {
        final productLocalId = r['product_id'] as int? ?? 0;
        final productCloudId = await _resolveProductCloudId(productLocalId);
        // Create the catalog before its sales so stock is applied exactly once.
        if (productCloudId == null || productCloudId.isEmpty) return false;

        itemValues.add({
          'mapValue': {
            'fields': {
              'productId': {'stringValue': productCloudId},
              'productName': {'stringValue': '${r['product_name'] ?? ''}'},
              'productNameAr': {'stringValue': ''},
              'sku': {'stringValue': ''},
              // doubleValue (not integerValue) - orders.items[].quantity is
              // decimal-capable now (weight-based line items).
              'quantity': {'doubleValue': (r['qty'] as num?)?.toDouble() ?? 0},
              'unitPrice': {
                'doubleValue': (r['unit_price'] as num?)?.toDouble() ?? 0,
              },
              'cost': {
                'doubleValue': (r['unit_cost'] as num?)?.toDouble() ?? 0,
              },
              'discount': {
                'doubleValue': (r['discount'] as num?)?.toDouble() ?? 0,
              },
              'total': {
                'doubleValue': (r['line_total'] as num?)?.toDouble() ?? 0,
              },
              'variationId': {'nullValue': null},
              'variationName': {'nullValue': null},
              if ((r['note'] as String?)?.isNotEmpty == true)
                'note': {'stringValue': r['note'] as String},
            },
          },
        });
      }

      final existingOrder = await _getDocStrict('orders/$docId', token);
      if (existingOrder != null) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final savedPayments =
          (existingOrder?['payments']?['arrayValue']?['values'] as List?) ?? [];
      if (savedPayments.isEmpty && existingOrder == null) {
        final cashier = await _db.db.rawQuery(
          'SELECT u.id, u.display_name FROM users u JOIN orders o ON o.user_id = u.id WHERE o.id = ?',
          [orderId],
        );
        if (initialPaidUnits > 0) {
          savedPayments.add({
            'mapValue': {
              'fields': {
                'id': {'stringValue': '${docId}_initial'},
                'amount': {
                  'doubleValue': paymentPrecision.value(initialPaidUnits),
                },
                'method': {'stringValue': paymentMethod},
                'paidAt': {'timestampValue': createdAtDt.toIso8601String()},
                'recordedBy':
                    uidFromIdToken(token) == null
                        ? {'nullValue': null}
                        : {'stringValue': uidFromIdToken(token)!},
                if (cashier.isNotEmpty)
                  'cashierLocalId': {
                    'integerValue': cashier.first['id'].toString(),
                  },
                if (cashier.isNotEmpty)
                  'cashierName': {
                    'stringValue': cashier.first['display_name'].toString(),
                  },
              },
            },
          });
        }
        final installation = await LicenseService().installationId();
        for (final payment in snapshot.payments) {
          final request = duePaymentRequest(
            orderDocId: docId,
            installationId: installation,
            localPaymentId: payment['id'] as int,
            amount: (payment['amount'] as num).toDouble(),
            method: payment['method'] as String,
            userId: payment['user_id'] as int,
            paidAt: payment['paid_at'] as String?,
            stablePaymentId: payment['cloud_payment_id'] as String?,
          );
          if (request['paidAt'] is! String) {
            throw StateError('ORDER_RECONCILIATION_REQUIRED');
          }
          if (request['method'] == 'other' &&
              (payment['method'] as String).trim().toLowerCase() != 'other') {
            throw StateError('ORDER_RECONCILIATION_REQUIRED');
          }
          savedPayments.add({
            'mapValue': {
              'fields': {
                'id': {'stringValue': request['paymentId'] as String},
                'amount': {
                  'doubleValue': paymentPrecision.round(
                    (payment['amount'] as num).toDouble(),
                  ),
                },
                'method': {'stringValue': request['method'] as String},
                'paidAt': {'timestampValue': request['paidAt'] as String},
                'cashierLocalId': {'integerValue': '${payment['user_id']}'},
              },
            },
          });
        }
      }

      // Build full OrderRecord-compatible document
      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'invoiceId': {'stringValue': invoiceId},
        'customerId': {'stringValue': customerCloudId ?? ''},
        'customerName': {'stringValue': customerName},
        'source': {'stringValue': 'pos'},
        'stockTrackingAppliedLocally': {'booleanValue': stockApplied},
        if (customerPhone != null)
          'customerPhone': {'stringValue': customerPhone},
        if (loyaltyRedeemed) 'loyaltyRedeemed': {'booleanValue': true},
        'reviewToken': {'stringValue': reviewToken},
        if (tableNumber != null && tableNumber.isNotEmpty) ...{
          'tableNumber': {'stringValue': tableNumber},
          'orderType': {'stringValue': 'dineIn'},
        },
        if (branchId != null && branchId.isNotEmpty) ...{
          'branchId': {'stringValue': branchId},
          'branchName': {'stringValue': branchName ?? ''},
        },
        'subtotal': {'doubleValue': subtotal},
        'discountType': {'nullValue': null},
        'discountValue': {'doubleValue': 0},
        'discountAmount': {'doubleValue': discountAmount},
        'tax': {'doubleValue': taxAmount},
        if (serviceCharge > 0) ...{
          'serviceCharge': {'doubleValue': serviceCharge},
          'serviceChargePercent': {'doubleValue': serviceChargePercent},
        },
        'totalAmount': {'doubleValue': totalAmount},
        'paidAmount': {'doubleValue': paidAmount},
        'dueAmount': {'doubleValue': dueAmount},
        'paymentMethod': {'stringValue': paymentMethod},
        'status': {'stringValue': webStatus},
        'payments': {
          'arrayValue': {'values': savedPayments},
        },
        'currency': {'stringValue': currencyCode},
        if (currencyDecimalPlaces != null)
          'currencyDecimalPlaces': {'integerValue': '$currencyDecimalPlaces'},
        'secondaryCurrency': {'nullValue': null},
        'exchangeRate': {'doubleValue': exchangeRate},
        'stockDeducted': {'booleanValue': false},
        'saleDate': {'timestampValue': createdAtDt.toIso8601String()},
        'notes':
            notes != null && notes.isNotEmpty
                ? {'stringValue': notes}
                : {'nullValue': null},
        'createdBy':
            uidFromIdToken(token) == null
                ? {'nullValue': null}
                : {'stringValue': uidFromIdToken(token)!},
        'createdAt': {'timestampValue': createdAtDt.toIso8601String()},
        'updatedAt': {'timestampValue': now.toIso8601String()},
        'items': {
          'arrayValue': {'values': itemValues},
        },
        'tenderBreakdown': {
          'arrayValue': {'values': tenderValues},
        },
      };

      // The server creates the order and increments the UTC monthly counter
      // in one transaction. A retry returns the existing order unchanged.
      dynamic serialize(dynamic value) {
        if (value is DateTime) return value.toUtc().toIso8601String();
        if (value is List) return value.map(serialize).toList();
        if (value is Map) {
          return value.map((key, value) => MapEntry(key, serialize(value)));
        }
        return value;
      }

      final wireRequest = <String, dynamic>{
        'expectedActorUid': current['cloud_actor_uid'],
        'clientProtocol': 'canonical-bookkeeping-v1',
        'supportsChangedCurrent': true,
        'supportsRevisionFence': true,
        'initialPaymentId': initialPaidUnits > 0 ? '${docId}_initial' : null,
        'initialPaidAmount': paymentPrecision.value(initialPaidUnits),
        'orderId': docId,
        'order': serialize(decodeFirestoreFields(fields)),
      };
      await _db.db.transaction((tx) async {
        if (await _wireOrderSnapshot(tx, orderId) != prepared.baseline) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        if (await _wireOrderResolutionSnapshot(tx, orderId) !=
            prepared.resolution) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        await ExactWireIntentStore.freeze(
          tx,
          kind: 'order-create',
          localId: orderId,
          actor: actor,
          shop: shopId,
          request: wireRequest,
          snapshot: prepared.baseline,
        );
      });
      await _sendFrozenOrder(
        orderId: orderId,
        actor: actor,
        shopId: shopId,
        token: token,
        baseline: prepared.baseline,
      );
      await _prefs.setString('cloud_order_quota_error', '');
      return true;
    } catch (e) {
      if (e.toString().contains('ORDER_ACTOR_RECONCILIATION_REQUIRED')) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_ACTOR_RECONCILIATION_REQUIRED',
        );
      }
      if (e.toString().contains('ORDER_RECONCILIATION_REQUIRED') ||
          e.toString().contains('EXACT_INTENT_RECONCILIATION_REQUIRED')) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_RECONCILIATION_REQUIRED',
        );
      }
      if (e.toString().contains('ORDER_DELETED_RECONCILIATION_REQUIRED')) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_DELETED_RECONCILIATION_REQUIRED',
        );
      }
      if (e.toString().contains('CLOUD_ORDER_LIMIT')) {
        await _prefs.setString('cloud_order_quota_error', 'CLOUD_ORDER_LIMIT');
      }
      if (e.toString().toUpperCase().contains(
        'CURRENCY_PRECISION_RECONCILIATION_REQUIRED',
      )) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'CURRENCY_PRECISION_RECONCILIATION_REQUIRED',
        );
      }
      if (e.toString().toUpperCase().contains(
        'STOCK_POLICY_RECONCILIATION_REQUIRED',
      )) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'STOCK_POLICY_RECONCILIATION_REQUIRED',
        );
      }
      if (e.toString().toUpperCase().contains(
        'BRANCH_RECONCILIATION_REQUIRED',
      )) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'BRANCH_RECONCILIATION_REQUIRED',
        );
      }
      debugPrint('[CloudSync] _pushRawOrderToCloud: error $e');
      return false;
    }
  }

  /// Pushes a locally-recorded due payment to the cloud order it belongs
  /// to: appends it to the order's `payments[]` array (the same field
  /// [_pushRawOrderToCloud] always sends empty - web's `OrderRecord`/
  /// `Payment` already defines this shape, desktop just never populated
  /// it), updates the order's `paidAmount`/`dueAmount`/`status`, and - if
  /// the order has a linked, cloud-synced customer - decrements that
  /// customer's `balance`, mirroring mobile's `recordPayment` exactly
  /// (sale_remote_data_source.dart) so a POS-originated due payment shows
  /// up the same way a mobile-originated one does.
  ///
  /// If the order is not acknowledged in the cloud yet, its due payment
  /// remains pending. First creation carries the same stable payment IDs,
  /// making later payment replay safe after a lost response.
  /// SQLite's zone-less timestamp convention is UTC, regardless of the
  /// device's local timezone. Ambiguous ISO timestamps are held for review.
  @visibleForTesting
  static DateTime? parseRecordedUtc(String raw) {
    final value = raw.trim();
    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})([ T])(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,6})?(Z|[+-]\d{2}:?\d{2})?$',
      caseSensitive: false,
    ).firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match[1]!),
        month = int.parse(match[2]!),
        day = int.parse(match[3]!);
    final hour = int.parse(match[5]!),
        minute = int.parse(match[6]!),
        second = int.parse(match[7]!);
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > DateTime.utc(year, month + 1, 0).day ||
        hour > 23 ||
        minute > 59 ||
        second > 59) {
      return null;
    }
    final zone = match[8];
    if (zone == null && match[4] != ' ') return null;
    if (zone != null && zone.toUpperCase() != 'Z') {
      final digits = zone.substring(1).replaceAll(':', '');
      if (int.parse(digits.substring(0, 2)) > 23 ||
          int.parse(digits.substring(2)) > 59) {
        return null;
      }
    }
    final normalized =
        zone == null ? '${value.replaceFirst(' ', 'T')}Z' : value;
    return DateTime.tryParse(normalized)?.toUtc();
  }

  /// What the server needs to record one till payment. Pure, for tests.
  @visibleForTesting
  static Map<String, dynamic> duePaymentRequest({
    required String orderDocId,
    required String installationId,
    required int localPaymentId,
    required double amount,
    required String method,
    required int userId,
    String? paidAt,
    String? stablePaymentId,
    String? expectedActorUid,
    String? expectedCustomerId,
  }) {
    final installation = installationId
        .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
        .padRight(12, '0')
        .substring(0, 12);
    final cleaned = method.trim().toLowerCase().replaceAll(
      RegExp(r'[\s-]+'),
      '_',
    );
    // SQLite stores UTC as "YYYY-MM-DD HH:MM:SS".
    final raw = paidAt?.trim() ?? '';
    final parsed = raw.isEmpty ? null : parseRecordedUtc(raw);
    return {
      'orderId': orderDocId,
      'paymentId': stablePaymentId ?? 'pos_${installation}_$localPaymentId',
      if (expectedActorUid != null) 'expectedActorUid': expectedActorUid,
      if (expectedCustomerId != null) 'expectedCustomerId': expectedCustomerId,
      'rejectOverpayment': true,
      'amount': amount,
      'method':
          RegExp(r'^[a-z][a-z0-9_]{1,39}$').hasMatch(cleaned)
              ? cleaned
              : 'other',
      'cashierLocalId': userId,
      if (parsed != null) 'paidAt': parsed.toUtc().toIso8601String(),
    };
  }

  Future<bool> pushDuePaymentToCloud({
    required int orderId,
    required int localPaymentId,
    required double amount,
    required String method,
    required int userId,
    String? paidAt,
  }) async {
    try {
      // Foreground callers may carry an unrounded entry. The committed local
      // operation is authoritative for both retries and the cloud payment.
      final payments = await _db.db.query(
        'due_payments',
        where: 'id = ? AND order_id = ?',
        whereArgs: [localPaymentId, orderId],
      );
      if (payments.isEmpty) return false;
      final payment = payments.single;
      // An embedded payment already acknowledged with its parent order must
      // never become a new separate payment attempt, including after restore.
      if (payment['sync_status'] != 'pending') return false;
      amount = (payment['amount'] as num).toDouble();
      method = payment['method'] as String;
      userId = payment['user_id'] as int;
      paidAt = payment['paid_at'] as String?;
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null ||
          !await _matchesOrderIntentContext(payment, token, shopId)) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_ACTOR_RECONCILIATION_REQUIRED',
        );
        return false;
      }
      final actor = payment['cloud_actor_uid'] as String;
      final stableId = payment['cloud_payment_id'] as String?;
      if (stableId == null || stableId.isEmpty) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final prepared = await _db.db.transaction((tx) async {
        final journal = await tx.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-payment', localPaymentId],
        );
        if (journal.length != 1 ||
            journal.single['actor_uid'] != actor ||
            journal.single['shop_id'] != shopId) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        return (
          baseline: await _wirePaymentSnapshot(tx, localPaymentId),
          frozen: journal.single['payload'] != null,
        );
      });
      final orderRows = await _db.db.query(
        'orders',
        where: 'id=?',
        whereArgs: [orderId],
      );
      if (orderRows.length != 1) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final order = orderRows.single;
      if (order['cloud_shop_id'] != null && order['cloud_shop_id'] != shopId) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
      final cloudId = order['cloud_id'] as String?;
      if (cloudId == null ||
          cloudId.isEmpty ||
          order['sync_status'] != 'synced') {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final existing = await _getDocStrict('orders/$cloudId', token);
      if (existing == null || _getString(existing['shopId']) != shopId) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      final existingPayments =
          (existing['payments']?['arrayValue']?['values'] as List?) ?? [];
      if (!prepared.frozen &&
          existingPayments.any(
            (p) =>
                (p as Map)['mapValue']?['fields']?['id']?['stringValue'] ==
                stableId,
          )) {
        await _savePaymentConflict(orderId, cloudId, existing);
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      if (!prepared.frozen) {
        final expectedCustomerId = _getString(existing['customerId']);
        if (expectedCustomerId == null || expectedCustomerId.isEmpty) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        final installation = await LicenseService().installationId();
        final request = duePaymentRequest(
          orderDocId: cloudId,
          installationId: installation,
          localPaymentId: localPaymentId,
          amount: amount,
          method: method,
          userId: userId,
          paidAt: paidAt,
          stablePaymentId: stableId,
          expectedActorUid: actor,
          expectedCustomerId: expectedCustomerId,
        );
        if (request['paidAt'] is! String ||
            (request['method'] == 'other' &&
                method.trim().toLowerCase() != 'other')) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        await _db.db.transaction((tx) async {
          if (await _wirePaymentSnapshot(tx, localPaymentId) !=
              prepared.baseline) {
            throw StateError('ORDER_RECONCILIATION_REQUIRED');
          }
          final conflicts = await tx.query(
            'cloud_order_state',
            columns: ['cloud_id'],
            where: 'order_id=? AND conflict IS NOT NULL',
            whereArgs: [orderId],
            limit: 1,
          );
          final refreshHolds = await tx.query(
            'cloud_order_refresh_versions',
            columns: ['cloud_id'],
            where: 'cloud_id=? AND must_refresh=1',
            whereArgs: [cloudId],
            limit: 1,
          );
          if (conflicts.isNotEmpty || refreshHolds.isNotEmpty) {
            throw StateError('ORDER_RECONCILIATION_REQUIRED');
          }
          await ExactWireIntentStore.freeze(
            tx,
            kind: 'order-payment',
            localId: localPaymentId,
            actor: actor,
            shop: shopId,
            request: request,
            snapshot: prepared.baseline,
          );
        });
      }
      final legacyGeneration = _legacyCredentialsGeneration;
      final accountsGeneration = _accountsGeneration;
      final session = await _db.db.transaction(_wireSessionSnapshot);
      if (!await _matchesOrderIntentContext(payment, token, shopId)) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
      final frozen = await _db.db.transaction((tx) async {
        if (await _wirePaymentSnapshot(tx, localPaymentId) !=
            prepared.baseline) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        return _loadCompatibleFrozen(
          tx,
          kind: 'order-payment',
          localId: localPaymentId,
          actor: actor,
          shop: shopId,
          currentSnapshot: prepared.baseline,
        );
      });
      Map<String, dynamic> response;
      try {
        response = await _callFunction('recordOrderPayment', frozen.envelope);
      } catch (error) {
        final message = error.toString().toUpperCase();
        if (message.contains('ORDER_CLOSED') ||
            message.contains('ORDER_PAYMENT_CONFLICT') ||
            message.contains('RETURNED_SALE_IMMUTABLE') ||
            message.contains('CURRENCY_RECONCILIATION_REQUIRED')) {
          await _savePaymentConflict(
            orderId,
            cloudId,
            existing,
            reason:
                message.contains('CURRENCY_RECONCILIATION_REQUIRED')
                    ? 'CURRENCY_RECONCILIATION_REQUIRED'
                    : 'ORDER_PAYMENT_CONFLICT',
            requireManualReview: message.contains('RETURNED_SALE_IMMUTABLE'),
          );
        }
        rethrow;
      }
      if (!ExactWireIntentStore.verifyPaymentOutcome(
        frozen,
        response,
        actor: actor,
        currency: order['currency_code'] as String,
      )) {
        throw StateError('ORDER_RECONCILIATION_REQUIRED');
      }
      if (!await _matchesOrderIntentContext(payment, token, shopId)) {
        throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
      }
      await _db.db.transaction((tx) async {
        if (legacyGeneration != _legacyCredentialsGeneration ||
            accountsGeneration != _accountsGeneration ||
            await _wireSessionSnapshot(tx) != session) {
          throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
        }
        if (await _wirePaymentSnapshot(tx, localPaymentId) !=
            prepared.baseline) {
          throw StateError('ORDER_RECONCILIATION_REQUIRED');
        }
        await _loadCompatibleFrozen(
          tx,
          kind: 'order-payment',
          localId: localPaymentId,
          actor: actor,
          shop: shopId,
          currentSnapshot: prepared.baseline,
        );
        await tx.update(
          'due_payments',
          {'sync_status': 'synced'},
          where: 'id=?',
          whereArgs: [localPaymentId],
        );
        if (legacyGeneration != _legacyCredentialsGeneration ||
            accountsGeneration != _accountsGeneration) {
          throw StateError('ORDER_ACTOR_RECONCILIATION_REQUIRED');
        }
      });
      return true;
    } catch (e) {
      if (e.toString().contains('ORDER_ACTOR_RECONCILIATION_REQUIRED')) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_ACTOR_RECONCILIATION_REQUIRED',
        );
      } else if (e.toString().contains('ORDER_RECONCILIATION_REQUIRED') ||
          e.toString().contains('EXACT_INTENT_RECONCILIATION_REQUIRED')) {
        await _prefs.setString(
          'cloud_order_sync_error',
          'ORDER_RECONCILIATION_REQUIRED',
        );
      }
      debugPrint('[CloudSync] pushDuePaymentToCloud: error $e');
      return false;
    }
  }

  // ── Order pull (Firestore → POS) ──────────────────────────────────────────

  Future<void> _removeDeletedLocalOrders(String token, String shopId) async {
    final documents = await _runQuery({
      'from': [
        {'collectionId': 'deletedOrders'},
      ],
      'where': {
        'fieldFilter': {
          'field': {'fieldPath': 'shopId'},
          'op': 'EQUAL',
          'value': {'stringValue': shopId},
        },
      },
    }, token: token);
    final deletedIds =
        documents.map((doc) => (doc['name'] as String).split('/').last).toSet();
    if (deletedIds.isEmpty) return;
    final localOrders = await _db.db.query(
      'orders',
      columns: ['id', 'cloud_id', 'created_at'],
    );
    for (final id in deletedLocalOrderIds(localOrders, deletedIds)) {
      final state = await _db.db.query(
        'cloud_order_state',
        where: 'order_id=?',
        whereArgs: [id],
      );
      await _db.db.insert('cloud_order_state', {
        'cloud_id':
            localOrders.firstWhere((row) => row['id'] == id)['cloud_id'] ??
            'legacy_$id',
        'order_id': id,
        'snapshot_json': '{"deleted":true}',
        'receipt_json': state.firstOrNull?['receipt_json'],
        'conflict': 'ORDER_DELETED_RECONCILIATION_REQUIRED',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Pulls orders from Firestore that are newer than the last sync timestamp.
  Future<CloudSyncResult> syncOrdersFromCloud({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final token = await _getValidToken();
      if (token == null) return const CloudSyncResult(success: false);
      final shopId = await getLinkedShopId();
      if (shopId == null) return const CloudSyncResult(success: false);

      await _removeDeletedLocalOrders(token, shopId);

      // Query orders for this shop
      final res = await _post(
        Uri.parse('$_firestoreBase:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'orders'},
            ],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'shopId'},
                'op': 'EQUAL',
                'value': {'stringValue': shopId},
              },
            },
          },
        }),
      );

      if (res.statusCode != 200) {
        debugPrint('[CloudSync] syncOrdersFromCloud: HTTP ${res.statusCode}');
        return CloudSyncResult(success: false, error: 'HTTP ${res.statusCode}');
      }

      final docs =
          (jsonDecode(res.body) as List)
              .where((item) => item is Map && item['document'] != null)
              .toList();

      var count = 0;
      var conflicts = false;
      final installation = await LicenseService().installationId();
      for (final doc in docs) {
        final document = doc['document'] as Map;
        final cloudId = (document['name'] as String).split('/').last;
        final fields = document['fields'] as Map<String, dynamic>;
        final candidate = uidFromIdToken(token);
        final actor =
            candidate != null &&
                    await _matchesOrderIntentContext(
                      {'cloud_actor_uid': candidate, 'cloud_shop_id': shopId},
                      token,
                      shopId,
                    )
                ? candidate
                : null;
        final ok = await _reconcileCloudOrder(
          cloudId,
          fields,
          shopId,
          installation,
          actor,
          document['updateTime'] as String?,
        );
        conflicts = conflicts || !ok;
        count++;
        onProgress?.call(count, docs.length);
      }
      final outstanding = await _db.db.query(
        'cloud_order_state',
        columns: ['cloud_id'],
        where: 'conflict IS NOT NULL',
        limit: 1,
      );
      final refreshHolds = await _db.db.query(
        'cloud_order_refresh_versions',
        columns: ['cloud_id'],
        where: 'must_refresh = 1',
        limit: 1,
      );
      conflicts =
          conflicts || outstanding.isNotEmpty || refreshHolds.isNotEmpty;
      // Each row has its own durable remote revision. A cursor is telemetry,
      // never authority to skip an unacknowledged payment or a crash retry.
      await _prefs.setString(_kLastOrderSync, DateTime.now().toIso8601String());
      return CloudSyncResult(
        success: !conflicts,
        count: count,
        error: conflicts ? 'ORDER_RECONCILIATION_REQUIRED' : null,
      );
    } catch (e, st) {
      debugPrint('[CloudSync] syncOrdersFromCloud: error $e\n$st');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Helper to extract a double from Firestore field value.
  double _fDouble(dynamic field, {double fallback = 0.0}) {
    if (field == null) return fallback;
    if (field is Map) {
      if (field.containsKey('doubleValue')) {
        return (field['doubleValue'] as num?)?.toDouble() ?? fallback;
      }
      if (field.containsKey('integerValue')) {
        return double.tryParse(field['integerValue'].toString()) ?? fallback;
      }
    }
    return fallback;
  }

  // ── Product push (POS → Firestore) ──────────────────────────────────────

  /// GETs a single document by its collection-relative path (e.g.
  /// 'shops/abc123'), returning its `fields` map or null if it doesn't
  /// exist / the request fails.
  Future<Map<String, dynamic>?> _getDoc(String path, String token) async {
    final res = await _get(
      Uri.parse('$_firestoreBase/$path'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return data['fields'] as Map<String, dynamic>?;
  }

  /// A permission or network error is never evidence that a financial
  /// operation is absent. Only a genuine 404 is an absent document.
  Future<Map<String, dynamic>?> _getDocStrict(String path, String token) async {
    final res = await _get(
      Uri.parse('$_firestoreBase/$path'),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    final data = jsonDecode(res.body);
    if (data is! Map || data['fields'] is! Map<String, dynamic>) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    return data['fields'] as Map<String, dynamic>;
  }

  Future<String> _catalogBase(String shopId, String token) async {
    final fields = await _getDoc('shops/$shopId', token);
    if (fields == null) throw StateError('CATALOG_CURRENCY_UNAVAILABLE');
    return _getString(
          _getMapFields(fields['currencyConfig'])?['baseCurrency'],
        ) ??
        'USD';
  }

  Future<Map<int, double>> pendingStockQuantities() async {
    final rows = await _db.db.rawQuery(
      "SELECT i.product_id, SUM(i.qty) AS qty FROM order_items i JOIN orders o ON o.id = i.order_id WHERE o.sync_status = 'pending' AND o.is_archived = 0 AND o.source = 'pos' AND o.stock_applied = 1 AND o.status NOT IN ('refunded', 'cancelled') GROUP BY i.product_id",
    );
    return {
      for (final row in rows)
        row['product_id'] as int: (row['qty'] as num).toDouble(),
    };
  }

  Future<String> _createCatalogRecord(
    String collection,
    String shopId,
    int localId,
    Map<String, dynamic> fields, {
    String? expectedBaseCurrency,
  }) async {
    final installation = await LicenseService().installationId();
    final id = const Uuid().v5(
      '6ba7b811-9dad-11d1-80b4-00c04fd430c8',
      '$installation:$shopId:$collection:$localId',
    );
    dynamic encode(dynamic value) {
      if (value is DateTime) {
        return {'__catalogDate': value.millisecondsSinceEpoch};
      }
      if (value is List) return value.map(encode).toList();
      if (value is Map) {
        return value.map((key, item) => MapEntry(key, encode(item)));
      }
      return value;
    }

    final actor =
        collection == 'products' ? await cachedCloudActorForIntent() : null;
    if (collection == 'products') {
      final policy = await _callFunction('mutateCatalogRecord', {
        'collection': collection,
        'action': 'pricing-policy',
        'shopId': shopId,
        'id': id,
        'expectedActorUid': actor,
      });
      if (actor == null ||
          policy['pricingProtocol'] != catalogPricingProtocol ||
          policy['baseCurrency'] != expectedBaseCurrency) {
        throw StateError('CATALOG_CURRENCY_CHANGED');
      }
    }
    final result = await _callFunction('mutateCatalogRecord', {
      'collection': collection,
      'action': 'create',
      'shopId': shopId,
      'id': id,
      'record': encode(decodeFirestoreFields(fields)),
      if (collection == 'products') ...{
        'pricingProtocol': catalogPricingProtocol,
        'expectedBaseCurrency': expectedBaseCurrency,
        'expectedActorUid': actor,
      },
    });
    if (result['created'] == false) {
      // Recover the stable mapping after a lost create response, but do not
      // acknowledge a newer local edit against the older server snapshot.
      await _db.db.update(
        collection,
        {'cloud_id': id},
        where: 'id=?',
        whereArgs: [localId],
      );
      throw StateError('SYNC_INCOMPLETE');
    }
    return id;
  }

  Future<CloudPushResult> pushProductToCloud(int localProductId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return const CloudPushResult.failed();
      final shopId = await getLinkedShopId();
      if (shopId == null) return const CloudPushResult.failed();

      final snapshot = await _db.db.transaction((tx) async {
        final rows = await tx.query(
          'products',
          where: 'id=?',
          whereArgs: [localProductId],
        );
        final quantities = await tx.rawQuery(
          "SELECT SUM(i.qty) AS qty FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.sync_status='pending' AND o.is_archived=0 AND o.source='pos' AND o.stock_applied=1 AND o.status NOT IN ('refunded','cancelled','canceled','voided','void')",
          [localProductId],
        );
        final receipts = await tx.query(
          'purchases',
          columns: ['items'],
          where: "status='received' AND sync_status='pending'",
        );
        final pendingReceipt = receipts.any(
          (row) => (jsonDecode(row['items'] as String) as List).any(
            (item) =>
                (item as Map)['localId'] == localProductId ||
                item['productId'] == rows.firstOrNull?['cloud_id'],
          ),
        );
        return (
          rows: rows,
          pendingReceipt:
              pendingReceipt ||
              await SaleReturnService.hasPendingStockReturn(tx, localProductId),
          pendingQuantity:
              (quantities.single['qty'] as num?)?.toDouble() ?? 0.0,
        );
      });
      final rows = snapshot.rows;
      if (rows.isEmpty) return const CloudPushResult.failed();
      final p = rows.first;
      final catalogBase = await _catalogBase(shopId, token);
      if (p['currency_code'] != catalogBase) {
        throw StateError('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
      }
      final existingId = p['cloud_id'] as String?;
      if (existingId != null && existingId.isNotEmpty) {
        final response = await _get(
          Uri.parse('$_firestoreBase/products/$existingId'),
          headers: {'Authorization': 'Bearer $token'},
        );
        if (response.statusCode == 404 || response.statusCode == 412) {
          await _prefs.setString(
            'cloud_product_missing_$localProductId',
            existingId,
          );
          ProductService.invalidateGlobalCache();
          return const CloudPushResult.failed();
        }
        if (response.statusCode != 200) return const CloudPushResult.failed();
        final current =
            (jsonDecode(response.body) as Map<String, dynamic>)['fields'];
        if (current is! Map<String, dynamic> ||
            !catalogCurrencyCompatible(
              decodeFirestoreFields(current),
              catalogBase,
            )) {
          throw StateError('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
        }
      }

      if (await _prefs.getString(
            'cloud_initial_stock_review_$localProductId',
          ) !=
          null) {
        await _prefs.setString(
          'cloud_stock_sync_error',
          'STOCK_RECONCILIATION_REQUIRED',
        );
        return const CloudPushResult.failed();
      }
      final cloudId = p['cloud_id'] as String?;
      final pendingQuantity = snapshot.pendingQuantity;
      if ((cloudId == null || cloudId.isEmpty) &&
          p['initial_stock_quantity'] == null &&
          (pendingQuantity != 0 || snapshot.pendingReceipt)) {
        await _prefs.setString(
          'cloud_stock_sync_error',
          'STOCK_RECONCILIATION_REQUIRED',
        );
        return const CloudPushResult.failed();
      }
      final uploadStock =
          ((p['initial_stock_quantity'] ?? p['stock_qty']) as num?)
              ?.toDouble() ??
          0;
      final now = DateTime.now().toUtc().toIso8601String();
      final branchMode = await StockPerBranch.enabled();
      final stockBranchId =
          cloudId == null || cloudId.isEmpty
              ? p['initial_stock_branch_id'] as String?
              : await StockPerBranch.activeBranchId();
      if ((cloudId == null || cloudId.isEmpty) &&
          ((p['initial_stock_shop_id'] != null &&
                  p['initial_stock_shop_id'] != shopId) ||
              (branchMode &&
                  (stockBranchId == null ||
                      p['initial_stock_mode'] != 'branch')) ||
              (!branchMode && p['initial_stock_mode'] == 'branch'))) {
        await _prefs.setString(
          'cloud_stock_sync_error',
          'STOCK_RECONCILIATION_REQUIRED',
        );
        return const CloudPushResult.failed();
      }

      // Resolve category cloud_id
      String? categoryCloudId;
      final catId = p['category_id'] as int?;
      if (catId != null) {
        final catRows = await _db.db.query(
          'categories',
          columns: ['cloud_id'],
          where: 'id = ?',
          whereArgs: [catId],
          limit: 1,
        );
        if (catRows.isNotEmpty) {
          categoryCloudId = catRows.first['cloud_id'] as String?;
        }
      }

      // Resolve brand cloud_id
      String? brandCloudId;
      final bId = p['brand_id'] as int?;
      if (bId != null) {
        final bRows = await _db.db.query(
          'brands',
          columns: ['cloud_id'],
          where: 'id = ?',
          whereArgs: [bId],
          limit: 1,
        );
        if (bRows.isNotEmpty) brandCloudId = bRows.first['cloud_id'] as String?;
      }

      final description = p['description'] as String? ?? '';
      final discountPrice = (p['discount_price'] as num?)?.toDouble();

      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'translations': {
          'mapValue': {
            'fields': {
              'en': {
                'mapValue': {
                  'fields': {
                    'name': {'stringValue': p['name'] as String? ?? ''},
                    'description': {'stringValue': description},
                  },
                },
              },
              'ar': {
                'mapValue': {
                  'fields': {
                    'name': {'stringValue': ''},
                    'description': {'stringValue': ''},
                  },
                },
              },
            },
          },
        },
        'sku': {'stringValue': p['sku'] as String? ?? ''},
        'barcode': {'stringValue': p['barcode'] as String? ?? ''},
        'price': {'doubleValue': (p['sell_price'] as num?)?.toDouble() ?? 0},
        // Canonical field name across all three apps (docs/shared-data-
        // contract.md). Earlier desktop pushes wrote this as `cost`; every
        // reader now falls back to that legacy key so nothing already in
        // Firestore is orphaned.
        if (discountPrice != null)
          'discountPrice': {'doubleValue': discountPrice},
        // doubleValue (not integerValue) - a weight-based product's stock
        // is decimal-capable (fractional kg on hand).
        // Stock per branch: an edit here sets this branch's count (the
        // server keeps the total in line); a new product starts with it.
        if (cloudId == null || cloudId.isEmpty)
          'stockQuantity': {'doubleValue': uploadStock},
        if (branchMode &&
            stockBranchId != null &&
            (cloudId == null || cloudId.isEmpty))
          'branchStock': {
            'mapValue': {
              'fields': {
                stockBranchId: {'doubleValue': uploadStock},
              },
            },
          },
        'lowStockThreshold': {
          'doubleValue': (p['low_stock_threshold'] as num?)?.toDouble() ?? 5,
        },
        'pricingMethod': {
          'stringValue': p['pricing_method'] as String? ?? 'fixed',
        },
        'unit':
            (p['unit'] as String?)?.isNotEmpty == true
                ? {'stringValue': p['unit'] as String}
                : {'nullValue': null},
        'categoryId':
            categoryCloudId != null
                ? {'stringValue': categoryCloudId}
                : {'nullValue': null},
        'brandId':
            brandCloudId != null
                ? {'stringValue': brandCloudId}
                : {'nullValue': null},
        'isAvailable': {'booleanValue': (p['is_active'] as int?) == 1},
        'updatedAt': {'timestampValue': now},
      };

      String resultCloudId;
      if (cloudId != null && cloudId.isNotEmpty) {
        // Update existing
        // Only the fields the desktop manages. Photos, variations and the
        // Arabic name/description set on the web or mobile stay as they are
        // (the desktop has no Arabic text to send - `ar` is blank here).
        final translations = fields['translations'] as Map<String, dynamic>;
        final english =
            ((translations['mapValue'] as Map)['fields'] as Map)['en'];
        final patchFields = Map<String, dynamic>.of(fields)
          ..['translations'] = {
            'mapValue': {
              'fields': {'en': english},
            },
          };
        final mask = updateMaskQuery([
          ...fields.keys.where(
            (k) => k != 'translations' && k != 'branchStock',
          ),
          if (fields.containsKey('branchStock')) 'branchStock.$stockBranchId',
          // Listed even when absent so a removed discount is cleared.
          if (!fields.containsKey('discountPrice')) 'discountPrice',
          'translations.en.name',
          'translations.en.description',
        ]);
        final res = await _patch(
          Uri.parse(
            '$_firestoreBase/products/$cloudId?$mask&currentDocument.exists=true',
          ),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': patchFields}),
        );
        if (res.statusCode != 200) {
          if (res.statusCode == 404 || res.statusCode == 412) {
            await _prefs.setString(
              'cloud_product_missing_$localProductId',
              cloudId,
            );
            ProductService.invalidateGlobalCache();
          }
          debugPrint('[CloudSync] pushProduct PATCH failed: ${res.statusCode}');
          return const CloudPushResult.failed();
        }
        resultCloudId = cloudId;
      } else {
        // Create new - gated on the shop's plan still having room for one
        // more product. The server checks the quota at sync time.
        fields['createdAt'] = {'timestampValue': now};
        final newDocId = await _createCatalogRecord(
          'products',
          shopId,
          localProductId,
          fields,
          expectedBaseCurrency: catalogBase,
        );
        await _db.db.update(
          'products',
          {'cloud_id': newDocId},
          where: 'id = ?',
          whereArgs: [localProductId],
        );
        resultCloudId = newDocId;
        await _db.db.insert('stock_count_baselines', {
          'product_id': localProductId,
          'shop_id': shopId,
          'branch_id': branchMode ? stockBranchId! : '',
          'quantity': uploadStock,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }

      // The cost goes to the private productCosts record (shop team only).
      final costRes = await _patch(
        Uri.parse('$_firestoreBase/productCosts/$resultCloudId'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'fields': {
            'shopId': {'stringValue': shopId},
            'costPrice': {
              'doubleValue': (p['cost_price'] as num?)?.toDouble() ?? 0,
            },
            'updatedAt': {'timestampValue': now},
          },
        }),
      );
      if (costRes.statusCode != 200) {
        debugPrint(
          '[CloudSync] pushProduct cost failed: ${costRes.statusCode}',
        );
        return const CloudPushResult.failed();
      }

      final acknowledged = await _ackCatalogSnapshot(
        'products',
        localProductId,
        p,
      );
      final countsOk = await _pushStockCounts(
        localProductId,
        shopId,
        resultCloudId,
      );
      return acknowledged && countsOk
          ? CloudPushResult.ok(resultCloudId)
          : const CloudPushResult.failed();
    } catch (e) {
      if (e.toString().contains('CATALOG_LIMIT_REACHED')) {
        return const CloudPushResult.limitReached();
      }
      debugPrint('[CloudSync] pushProductToCloud: error $e');
      return const CloudPushResult.failed();
    }
  }

  /// Stock changes belong to the canonical order/count transactions. Kept as
  /// a fail-closed compatibility seam for older internal integrations.
  @Deprecated('Stock moves with createCapacityOrder or setBranchStockCount')
  Future<bool> pushStockDecrements(List<OrderItemEntity> items) async => false;

  Future<CloudSyncResult> pushAllLocalProductEdits({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM products WHERE sync_status = 'pending' OR id IN (SELECT product_id FROM stock_count_intents WHERE status IN ('pending','conflict'))",
      );
      int count = 0;
      bool limitReached = false;
      for (int i = 0; i < pending.length; i++) {
        final id = pending[i]['id'] as int;
        final result = await pushProductToCloud(id);
        if (result.success) count++;
        limitReached = limitReached || result.limitReached;
        onProgress?.call(i + 1, pending.length);
      }
      debugPrint(
        '[CloudSync] pushAllLocalProductEdits: $count/${pending.length}',
      );
      final stockError = await _prefs.getString('cloud_stock_sync_error');
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error:
            count == pending.length
                ? null
                : limitReached
                ? 'CLOUD_RESOURCE_LIMIT'
                : stockError?.isNotEmpty == true
                ? stockError
                : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalProductEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  // ── Customer push (POS → Firestore) ─────────────────────────────────────

  /// Pushes a single customer to Firestore `/customers`.
  Future<CloudPushResult> pushCustomerToCloud(int localCustomerId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return const CloudPushResult.failed();
      final shopId = await getLinkedShopId();
      if (shopId == null) return const CloudPushResult.failed();

      final rows = await _db.db.query(
        'customers',
        where: 'id = ?',
        whereArgs: [localCustomerId],
        limit: 1,
      );
      if (rows.isEmpty) return const CloudPushResult.failed();
      final c = rows.first;

      final cloudId = c['cloud_id'] as String?;
      final now = DateTime.now().toUtc().toIso8601String();
      final imageUrl = c['image_url'] as String?;

      final fields = <String, dynamic>{
        'shopId': {'stringValue': shopId},
        'name': {'stringValue': c['name'] as String? ?? ''},
        'phoneNumber': {'stringValue': c['phone'] as String? ?? ''},
        'email': {'stringValue': c['email'] as String? ?? ''},
        'address': {'stringValue': c['address'] as String? ?? ''},
        'city': {'stringValue': c['city'] as String? ?? ''},
        'notes': {'stringValue': c['notes'] as String? ?? ''},
        'imageUrl':
            imageUrl != null && imageUrl.isNotEmpty
                ? {'stringValue': imageUrl}
                : {'nullValue': null},
        'active': {'booleanValue': true},
        'updatedAt': {'timestampValue': now},
      };

      // updateMask deliberately omits balance/totalSpent/totalOrders: those are
      // cumulative analytics fields incremented atomically wherever an
      // order/sale is actually created (see mobile's SaleRemoteDataSource,
      // the reference implementation - shared-data-contract.md's
      // `customers` section) - desktop's locally-cached copy of them can
      // be stale, and a full-document PATCH with no mask here would
      // otherwise silently overwrite the cloud's real cumulative totals
      // with that stale snapshot on every unrelated field edit.
      const updateMask =
          'updateMask.fieldPaths=shopId'
          '&updateMask.fieldPaths=name'
          '&updateMask.fieldPaths=phoneNumber'
          '&updateMask.fieldPaths=email'
          '&updateMask.fieldPaths=address'
          '&updateMask.fieldPaths=city'
          '&updateMask.fieldPaths=notes'
          '&updateMask.fieldPaths=imageUrl'
          '&updateMask.fieldPaths=active'
          '&updateMask.fieldPaths=updatedAt';

      String resultCloudId;
      if (cloudId != null && cloudId.isNotEmpty) {
        final res = await _patch(
          Uri.parse('$_firestoreBase/customers/$cloudId?$updateMask'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'fields': fields}),
        );
        if (res.statusCode != 200) {
          debugPrint(
            '[CloudSync] pushCustomer PATCH failed: ${res.statusCode}',
          );
          return const CloudPushResult.failed();
        }
        resultCloudId = cloudId;
      } else {
        // Create new - gated on the shop's plan still having room for one
        // more customer. Unlike web (which also has an anonymous-checkout
        // guest-customer path exempted from this), every desktop customer
        // record is staff-entered, so there's no such exemption needed here.
        fields['createdAt'] = {'timestampValue': now};
        final newDocId = await _createCatalogRecord(
          'customers',
          shopId,
          localCustomerId,
          fields,
        );
        await _db.db.update(
          'customers',
          {'cloud_id': newDocId},
          where: 'id = ?',
          whereArgs: [localCustomerId],
        );
        resultCloudId = newDocId;
      }

      final acknowledged = await _ackCatalogSnapshot(
        'customers',
        localCustomerId,
        c,
      );
      return acknowledged
          ? CloudPushResult.ok(resultCloudId)
          : const CloudPushResult.failed();
    } catch (e) {
      if (e.toString().contains('CATALOG_LIMIT_REACHED')) {
        return const CloudPushResult.limitReached();
      }
      debugPrint('[CloudSync] pushCustomerToCloud: error $e');
      return const CloudPushResult.failed();
    }
  }

  /// Pushes all locally-edited customers to Firestore.
  Future<CloudSyncResult> pushAllLocalCustomerEdits({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM customers WHERE sync_status = 'pending'",
      );
      int count = 0;
      bool limitReached = false;
      for (int i = 0; i < pending.length; i++) {
        final id = pending[i]['id'] as int;
        final result = await pushCustomerToCloud(id);
        if (result.success) count++;
        limitReached = limitReached || result.limitReached;
        onProgress?.call(i + 1, pending.length);
      }
      debugPrint(
        '[CloudSync] pushAllLocalCustomerEdits: $count/${pending.length}',
      );
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error:
            count == pending.length
                ? null
                : limitReached
                ? 'CLOUD_RESOURCE_LIMIT'
                : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalCustomerEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Pushes all locally-edited categories to Firestore. See
  /// [pushAllLocalCustomerEdits] - same pattern, added alongside
  /// categories/brands/currencies finally getting a sync_status column.
  Future<CloudSyncResult> pushAllLocalCategoryEdits({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM categories WHERE sync_status = 'pending'",
      );
      int count = 0;
      for (int i = 0; i < pending.length; i++) {
        final id = pending[i]['id'] as int;
        if (await pushCategoryToCloud(id)) count++;
        onProgress?.call(i + 1, pending.length);
      }
      debugPrint(
        '[CloudSync] pushAllLocalCategoryEdits: $count/${pending.length}',
      );
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error: count == pending.length ? null : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalCategoryEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Pushes all locally-edited brands to Firestore. See
  /// [pushAllLocalCategoryEdits].
  Future<CloudSyncResult> pushAllLocalBrandEdits({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM brands WHERE sync_status = 'pending'",
      );
      int count = 0;
      for (int i = 0; i < pending.length; i++) {
        final id = pending[i]['id'] as int;
        if (await pushBrandToCloud(id)) count++;
        onProgress?.call(i + 1, pending.length);
      }
      debugPrint(
        '[CloudSync] pushAllLocalBrandEdits: $count/${pending.length}',
      );
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error: count == pending.length ? null : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalBrandEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Pushes all locally-edited currencies to Firestore. See
  /// [pushAllLocalCategoryEdits].
  Future<CloudSyncResult> pushAllLocalCurrencyEdits({
    SyncProgressCallback? onProgress,
  }) async {
    try {
      final pending = await _db.db.query(
        'currencies',
        where: "sync_status = 'pending'",
      );
      int count = 0;
      for (int i = 0; i < pending.length; i++) {
        final entity = CurrencyEntity.fromMap(pending[i]);
        if (await pushCurrencyToCloud(entity)) count++;
        onProgress?.call(i + 1, pending.length);
      }
      debugPrint(
        '[CloudSync] pushAllLocalCurrencyEdits: $count/${pending.length}',
      );
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error: count == pending.length ? null : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalCurrencyEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Deletes a customer from Firestore given its cloud_id, and best-effort
  /// decrements the shop's customer counter - the delete-side counterpart
  /// to pushCustomerToCloud's create branch. Desktop never had a cloud
  /// delete path before (products still don't - the UI only ever
  /// deactivates them, never hard-deletes). Never blocks the caller: a
  /// failure here just leaves a stale record in Firestore, which the
  /// caller should treat as non-fatal, same as the rest of this file's
  /// best-effort push/decrement patterns.
  Future<void> deleteCustomerFromCloud(String cloudId, String shopId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return;
      await _callFunction('mutateCatalogRecord', {
        'collection': 'customers',
        'action': 'delete',
        'id': cloudId,
        'shopId': shopId,
      });
    } catch (e) {
      debugPrint('[CloudSync] deleteCustomerFromCloud: error $e');
    }
  }

  // ── Shop profile push (POS → Firestore) ─────────────────────────────────

  /// Storage bucket backing this Firebase project's Storage - matches
  /// disabled.invalid's `REACT_APP_FIREBASE_STORAGE_BUCKET`.
  static const _storageBucket = 'restaurants-unconfigured.firebasestorage.app';

  /// Whether [logoPath] is a real user-picked logo file (saved by
  /// branding_tab.dart's `_persistLogoFile` as `shop_logo_<timestamp><ext>`)
  /// rather than a bundled asset (`assets/...`) or this same file's own
  /// locally-cached copy of the *cloud's* logo (saved by [syncShopProfile]
  /// as `cloud_logo<ext>`) - only the former should ever be uploaded back
  /// up, or every pull-then-push cycle would re-upload the cloud's own
  /// image to itself.
  bool _isUserPickedLogo(String? logoPath) {
    if (logoPath == null || logoPath.isEmpty) return false;
    if (logoPath.startsWith('assets/')) return false;
    return p.basename(logoPath).startsWith('shop_logo_');
  }

  /// Uploads a local image file to this shop's Storage folder and returns
  /// its public download URL, or null on failure. Mirrors the path
  /// convention web's `storageService.uploadShopLogo` uses
  /// (`shops/{shopId}/logo_...`) so any client reading the shop doc's
  /// `imageUrl` sees a normal Storage-hosted image either way.
  Future<String?> _uploadShopLogo(
    String localPath,
    String shopId,
    String token,
  ) => _uploadImage(
    localPath,
    'shops/$shopId/logo_${DateTime.now().millisecondsSinceEpoch}'
    '${p.extension(localPath).toLowerCase()}',
    token,
  );

  /// Uploads a local image to Storage at [objectPath] and returns its
  /// public download URL, or null on failure.
  Future<String?> _uploadImage(
    String localPath,
    String objectPath,
    String token,
  ) async {
    try {
      final file = File(localPath);
      if (!await file.exists()) return null;
      final shopMatch = RegExp(
        r'^(shops|products|categories)/([^/]+)/',
      ).firstMatch(objectPath);
      if (shopMatch != null) {
        if (await file.length() > 16 * 1024 * 1024) {
          throw ArgumentError('Choose a smaller image.');
        }
        final prepared = await compute(
          prepareCloudImage,
          await file.readAsBytes(),
        );
        final result = await _callFunction('uploadShopImage', {
          'shopId': shopMatch.group(2),
          'uploadId': const Uuid().v4(),
          'base64': base64Encode(prepared),
        });
        return result['url'] as String?;
      }
      final bytes = await file.readAsBytes();
      final ext = p.extension(localPath).toLowerCase();
      final contentType = switch (ext) {
        '.png' => 'image/png',
        '.gif' => 'image/gif',
        '.webp' => 'image/webp',
        _ => 'image/jpeg',
      };
      final uploadUrl = Uri.parse(
        'https://disabled.invalid/v0/b/$_storageBucket/o'
        '?name=${Uri.encodeComponent(objectPath)}',
      );

      final res = await _post(
        uploadUrl,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': contentType,
        },
        body: bytes,
      );
      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] _uploadImage failed: ${res.statusCode} ${res.body}',
        );
        return null;
      }

      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final downloadToken = body['downloadTokens'] as String?;
      final encodedPath = Uri.encodeComponent(objectPath);
      return 'https://disabled.invalid/v0/b/$_storageBucket/o/'
          '$encodedPath?alt=media'
          '${downloadToken != null ? '&token=$downloadToken' : ''}';
    } catch (e) {
      debugPrint('[CloudSync] _uploadImage: error $e');
      return null;
    }
  }

  /// Pushes POS-managed shop profile fields to Firestore `/shops/{shopId}`.
  Future<bool> pushShopProfileToCloud() async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;

      final shopRows = await _db.db.query('shop_profile', limit: 1);
      if (shopRows.isEmpty) return false;
      final shop = shopRows.first;

      final now = DateTime.now().toUtc().toIso8601String();
      final name = shop['name'] as String? ?? '';
      final phone = shop['phone'] as String? ?? '';
      final address = shop['address'] as String? ?? '';
      final taxId = shop['tax_id'] as String?;
      final logoPath = shop['logo_path'] as String?;

      // Profile uploads never imply a currency change. The shop currency is
      // set when the shop is created and can change independently afterwards.

      // Only a freshly user-picked logo gets uploaded - see
      // _isUserPickedLogo's doc comment for why a cached cloud-download
      // copy must never be re-uploaded.
      String? uploadedLogoUrl;
      if (_isUserPickedLogo(logoPath)) {
        uploadedLogoUrl = await _uploadShopLogo(logoPath!, shopId, token);
        if (uploadedLogoUrl != null) {
          await _db.db.update(
            'shop_profile',
            {'cloud_logo_url': uploadedLogoUrl},
            where: 'id = ?',
            whereArgs: [1],
          );
        }
      }

      // Only the name/address in the language they're written in: replacing
      // the whole `translations` map used to erase the shop's other-language
      // name and its descriptions on the web storefront.
      final nameAr = (shop['name_ar'] as String? ?? '').trim();
      final lang =
          nameAr.isEmpty && name.runes.any(_isArabicRune) ? 'ar' : 'en';
      // Use updateMask to only update specific fields, not overwrite the entire shop doc
      final updateMask =
          'updateMask.fieldPaths=phoneNumber'
          '&updateMask.fieldPaths=taxId'
          '&updateMask.fieldPaths=translations.$lang.name'
          '&updateMask.fieldPaths=translations.$lang.address'
          '${nameAr.isNotEmpty ? '&updateMask.fieldPaths=translations.ar.name' : ''}'
          '${uploadedLogoUrl != null ? '&updateMask.fieldPaths=imageUrl' : ''}'
          '&updateMask.fieldPaths=updatedAt';

      final fields = <String, dynamic>{
        if (uploadedLogoUrl != null)
          'imageUrl': {'stringValue': uploadedLogoUrl},
        'phoneNumber': {'stringValue': phone},
        'taxId':
            taxId != null && taxId.isNotEmpty
                ? {'stringValue': taxId}
                : {'nullValue': null},
        'translations': {
          'mapValue': {
            'fields': {
              lang: {
                'mapValue': {
                  'fields': {
                    'name': {'stringValue': name},
                    'address': {'stringValue': address},
                  },
                },
              },
              if (nameAr.isNotEmpty)
                'ar': {
                  'mapValue': {
                    'fields': {
                      'name': {'stringValue': nameAr},
                    },
                  },
                },
            },
          },
        },
        'updatedAt': {'timestampValue': now},
      };

      final res = await _patch(
        Uri.parse('$_firestoreBase/shops/$shopId?$updateMask'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'fields': fields}),
      );

      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] pushShopProfile failed: ${res.statusCode} ${res.body}',
        );
        return false;
      }
      debugPrint('[CloudSync] pushShopProfile: success');
      return true;
    } catch (e) {
      debugPrint('[CloudSync] pushShopProfileToCloud: error $e');
      return false;
    }
  }

  static bool _isArabicRune(int r) =>
      (r >= 0x0600 && r <= 0x06FF) || (r >= 0xFB50 && r <= 0xFEFF);

  // ── Full sync orchestrator ──────────────────────────────────────────────

  /// One shared run for manual and background sync.
  Future<CloudSyncResult> fullSync({
    void Function(int current, int total, String stepName)? onStepProgress,
  }) async {
    void notify() {
      final state = activity.value;
      if (state.running) {
        onStepProgress?.call(state.step, state.total, state.label);
      }
    }

    if (onStepProgress != null) activity.addListener(notify);
    try {
      if (_fullSyncInFlight == null) {
        activity.value = const CloudSyncActivity(running: true);
        _fullSyncInFlight = _runFullSync();
      }
      notify();
      return await _fullSyncInFlight!;
    } finally {
      if (onStepProgress != null) activity.removeListener(notify);
    }
  }

  Future<void> verifySyncClock() async {
    await TrustedClock.instance.verifyOnline();
  }

  Future<CloudSyncResult> _runFullSync() async {
    final failures = <String, String>{};
    final uploadFailures = <String, String>{};
    var count = 0;
    var step = 0;
    const total = 21;
    Future<void> run(
      String label,
      Future<CloudSyncResult> Function() action, {
      bool upload = false,
    }) async {
      final target = upload ? uploadFailures : failures;
      activity.value = CloudSyncActivity(
        running: true,
        step: ++step,
        total: total,
        label: label,
      );
      try {
        final result = await action();
        count += result.count;
        if (!result.success) {
          target[label] = result.error ?? 'SYNC_INCOMPLETE';
          debugPrint('[CloudSync] $label failed: ${result.error}');
        } else {
          target.remove(label);
        }
      } catch (e, st) {
        target[label] = '$e';
        debugPrint('[CloudSync] $label failed: $e\n$st');
      }
    }

    CloudSyncResult result;
    try {
      if (await getLinkedShopId() != null) await verifySyncClock();
      if (!await isSyncEnabled()) {
        result = const CloudSyncResult(success: false, error: 'Not linked.');
      } else {
        await run('shopProfile', () async {
          final profile = await syncShopProfile();
          await syncLoyaltyCards();
          return profile;
        });
        // Dependencies before products/orders; send offline edits before pulling.
        await run('currencies', pushAllLocalCurrencyEdits, upload: true);
        await run('currencies', syncCurrenciesFromCloud);
        await run('categories', pushAllLocalCategoryEdits, upload: true);
        await run('categories', syncCategoriesFromCloud);
        await run('brands', pushAllLocalBrandEdits, upload: true);
        await run('brands', syncBrandsFromCloud);
        await run('products', pushAllLocalProductEdits, upload: true);
        await run('products', syncProductsFromCloud);
        await run('purchases', pushAllLocalPurchases, upload: true);
        await run('expiryReceipts', retryPendingExpiryBatches, upload: true);
        await run('customers', pushAllLocalCustomerEdits, upload: true);
        await run('customers', syncCustomersFromCloud);
        await run('orders', retryPendingOrders, upload: true);
        await run(
          'duePayments',
          () async => CloudSyncResult(
            success: true,
            count: await retryPendingDuePayments(),
          ),
        );
        await run('orders', syncOrdersFromCloud);
        await run('returns', syncSaleReturns, upload: true);
        await run('products', pushAllLocalProductEdits, upload: true);
        // Apply the final canonical stock after acknowledged offline order
        // replays; the earlier pull deliberately preserves pending local stock.
        await run('products', syncProductsFromCloud);
        await run('expenses', () async {
          await ExpenseService().copyDueRecurring();
          return pushAllLocalExpenseEdits();
        }, upload: true);
        await run('expenses', syncExpensesFromCloud);
        await run('purchases', syncPurchasesFromCloud);
        for (final entry in uploadFailures.entries) {
          failures.putIfAbsent(entry.key, () => entry.value);
        }
        final pending = await getTotalPendingCount();
        result = CloudSyncResult(
          success: failures.isEmpty && pending == 0,
          count: count,
          pendingCount: pending,
          failures: Map.unmodifiable(failures),
          error: failures.isNotEmpty || pending > 0 ? 'SYNC_INCOMPLETE' : null,
        );
      }
      await _prefs.setString(
        'cloud_sync_failures',
        jsonEncode(
          result.success
              ? <String, String>{}
              : (failures.isEmpty
                  ? {'cloudSync': result.error ?? 'SYNC_INCOMPLETE'}
                  : failures),
        ),
      );
      if (result.success) {
        await _prefs.setString(
          'cloud_last_full_sync',
          DateTime.now().toIso8601String(),
        );
      }
      debugPrint(
        '[CloudSync] fullSync: success=${result.success}, '
        'items=${result.count}, pending=${result.pendingCount}, failed=${failures.keys.join(', ')}',
      );
    } catch (e, st) {
      debugPrint('[CloudSync] fullSync: $e\n$st');
      result = CloudSyncResult(
        success: false,
        count: count,
        error: '$e',
        failures: Map.unmodifiable(failures),
      );
      try {
        await _prefs.setString(
          'cloud_sync_failures',
          jsonEncode({'cloudSync': '$e', ...failures}),
        );
      } catch (storageError) {
        debugPrint('[CloudSync] could not persist failure: $storageError');
      }
    } finally {
      _fullSyncInFlight = null;
    }
    activity.value = CloudSyncActivity(result: result);
    return result;
  }
  // ── Image download helpers ────────────────────────────────────────────────

  /// Returns the file extension from [url] (e.g. `.jpg`).
  /// Defaults to `.jpg` when the URL contains no recognisable image extension.
  String _extFromUrl(String url) {
    try {
      final path = Uri.parse(url).path;
      final dot = path.lastIndexOf('.');
      if (dot != -1 && dot < path.length - 1) {
        final ext = path.substring(dot).toLowerCase();
        if (['.jpg', '.jpeg', '.png', '.webp', '.gif'].contains(ext)) {
          return ext;
        }
      }
    } catch (_) {}
    return '.jpg';
  }

  /// Downloads the image at [url] and writes the bytes to [destPath].
  /// Parent directories are created automatically.
  /// Returns `true` on success, `false` on any error.
  Future<bool> _downloadImageToFile(String url, String destPath) async {
    final logUrl =
        Uri.tryParse(url)?.replace(query: '', fragment: '') ??
        'invalid image URL';
    try {
      final imageUri = Uri.parse(url);
      // Photos can be several megabytes; allow slower connections more time
      // without increasing the timeout for normal Firestore requests.
      final res = await _send(
        () => http.get(ApiRoute.route(imageUri)),
        timeout: const Duration(seconds: 60),
      );
      if (res.statusCode != 200) {
        debugPrint(
          '[CloudSync] _downloadImageToFile: HTTP ${res.statusCode} url=$logUrl',
        );
        return false;
      }
      final file = File(destPath);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(res.bodyBytes);
      debugPrint('[CloudSync] _downloadImageToFile: saved → $destPath');
      return true;
    } catch (e) {
      debugPrint('[CloudSync] _downloadImageToFile: error $e url=$logUrl');
      return false;
    }
  }

  // ── Firestore field helpers ───────────────────────────────────────────────

  String? _getString(dynamic field) {
    if (field is Map) return field['stringValue'] as String?;
    return null;
  }

  double? _getDouble(dynamic field) {
    if (field is Map) {
      // Firestore normally stores numeric fields as doubleValue/
      // integerValue, but some plans.price docs were saved with price as
      // a stringValue (e.g. "14.99") - fall back to parsing it so those
      // plans don't silently show as free.
      final v =
          field['doubleValue'] ?? field['integerValue'] ?? field['stringValue'];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
    }
    return null;
  }

  int? _getInt(dynamic field) {
    if (field is Map) {
      final v = field['integerValue'] ?? field['doubleValue'];
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v);
    }
    return null;
  }

  bool? _getBool(dynamic field) {
    if (field is Map) return field['booleanValue'] as bool?;
    return null;
  }

  Map<String, dynamic>? _getMapFields(dynamic field) {
    if (field is Map) {
      final mapValue = field['mapValue'];
      if (mapValue is Map) return mapValue['fields'] as Map<String, dynamic>?;
    }
    return null;
  }

  /// Converts a Firestore `shops/{shopId}.scaleBarcodeConfig` field (see
  /// docs/shared-data-contract.md's `scaleBarcodeConfig` subsection) into a
  /// JSON string ready for [ShopProfile.scaleBarcodeConfig]'s
  /// `ScaleBarcodeConfig.fromJson`, or null if the shop hasn't set one yet.
  String? _decodeScaleBarcodeConfig(dynamic field) {
    final mapFields = _getMapFields(field);
    if (mapFields == null) return null;

    final prefixesArray =
        mapFields['prefixes']?['arrayValue']?['values'] as List?;
    final prefixes =
        prefixesArray
            ?.map((v) => _getString(v) ?? '')
            .where((v) => v.isNotEmpty)
            .toList();

    return jsonEncode({
      'enabled': _getBool(mapFields['enabled']) ?? false,
      if (prefixes != null && prefixes.isNotEmpty) 'prefixes': prefixes,
      'totalLength': _getInt(mapFields['totalLength']) ?? 13,
      'pluLength': _getInt(mapFields['pluLength']) ?? 5,
      'valueLength': _getInt(mapFields['valueLength']) ?? 5,
      'valueType': _getString(mapFields['valueType']) ?? 'weightGrams',
      'valueDecimals': _getInt(mapFields['valueDecimals']) ?? 0,
    });
  }

  /// Extracts product name from Firestore fields.
  /// Handles `translations.en.name` / `translations.ar.name` and flat `name`.
  String _extractName(Map<String, dynamic> fields) {
    final translations = _getMapFields(fields['translations']);
    if (translations != null) {
      final en = _getMapFields(translations['en']);
      if (en != null) {
        final name = _getString(en['name']) ?? '';
        if (name.isNotEmpty) return name;
      }
      final ar = _getMapFields(translations['ar']);
      if (ar != null) {
        final name = _getString(ar['name']) ?? '';
        if (name.isNotEmpty) return name;
      }
    }
    return _getString(fields['name']) ?? '';
  }

  // ── Auth error messages ───────────────────────────────────────────────────

  String _friendlyAuthError(String code) {
    if (code.startsWith('WEAK_PASSWORD')) {
      return 'Password should be at least 6 characters.';
    }
    switch (code) {
      case 'EMAIL_NOT_FOUND':
      case 'USER_NOT_FOUND':
        return 'No account found with this email address.';
      case 'INVALID_PASSWORD':
      case 'INVALID_LOGIN_CREDENTIALS':
        return 'Incorrect email or password.';
      case 'INVALID_EMAIL':
        return 'The email address is not valid.';
      case 'USER_DISABLED':
        return 'This account has been disabled.';
      case 'TOO_MANY_ATTEMPTS_TRY_LATER':
        return 'Too many failed attempts. Please try again later.';
      case 'CREDENTIAL_TOO_OLD_LOGIN_AGAIN':
        return 'Please sign in again to continue.';
      default:
        return 'Authentication error ($code). Please try again.';
    }
  }
}

/// An order a customer placed from a table's QR code.
class TableOrder {
  const TableOrder({
    required this.id,
    required this.table,
    required this.status,
    required this.createdAt,
    required this.items,
    this.note,
  });
  final String id;
  final String table;
  final String status;
  final DateTime createdAt;
  final List<
    ({
      String productId,
      String name,
      double qty,
      double unitPrice,
      String? note,
    })
  >
  items;
  final String? note;
}
