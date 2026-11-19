import 'legacy_shops_protocol.dart';
import 'pos_product_boundary.dart';
export 'legacy_shops_protocol.dart';

/// Normal application compatibility surface. No constructor argument can supply
/// authority or transport. Cached local provenance is never authentication.
/// Healthy local/UI test subclasses remain supported; overriding a public online
/// hint cannot change the inherited private final denial ports.
class CloudSyncService extends LegacyShopsProtocol {
  CloudSyncService({
    super.accountsClient,
    super.centralAccounts,
    super.canonicalProfiles,
    super.canonicalProfileClient,
    super.secretStore,
  }) : super(
         authority: const ClosedLegacyShopsAuthority(),
         transport: const ClosedLegacyShopsTransport(),
       );

  @override
  Future<bool> isSyncEnabled() async =>
      PosProductBoundary.legacyShopsEnabled && await super.isSyncEnabled();
  @override
  Future<bool> isPosSyncEnabled() async =>
      PosProductBoundary.legacyShopsEnabled && await super.isPosSyncEnabled();
  @override
  Future<String?> getLinkedEmail() async =>
      PosProductBoundary.legacyShopsEnabled
          ? await super.getLinkedEmail()
          : null;
  @override
  Future<String?> getLinkedShopName() async =>
      PosProductBoundary.legacyShopsEnabled
          ? await super.getLinkedShopName()
          : null;

  static const useCentralAccounts = LegacyShopsProtocol.useCentralAccounts;
  static const useCanonicalProfiles = LegacyShopsProtocol.useCanonicalProfiles;
  static const shopEditableFields = LegacyShopsProtocol.shopEditableFields;
  static final shopSettingsRevision = LegacyShopsProtocol.shopSettingsRevision;
  static final activity = LegacyShopsProtocol.activity;
  static bool get fullSyncRunning => LegacyShopsProtocol.fullSyncRunning;
  static String updateMaskQuery(Iterable<String> fields) =>
      LegacyShopsProtocol.updateMaskQuery(fields);
  static String? uidFromIdToken(String token) =>
      LegacyShopsProtocol.uidFromIdToken(token);
  static DateTime? parseRecordedUtc(String raw) =>
      LegacyShopsProtocol.parseRecordedUtc(raw);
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
  }) => LegacyShopsProtocol.duePaymentRequest(
    orderDocId: orderDocId,
    installationId: installationId,
    localPaymentId: localPaymentId,
    amount: amount,
    method: method,
    userId: userId,
    paidAt: paidAt,
    stablePaymentId: stablePaymentId,
    expectedActorUid: expectedActorUid,
    expectedCustomerId: expectedCustomerId,
  );
}
