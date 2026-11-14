/// Informational only. An eventual trusted adapter must authenticate the current
/// Restaurants installation/session and verify server entitlements and revocation.
/// A local user ID is a correlation value, NEVER proof of server authorization.
/// No implementation, network endpoint, credentials or entitlement grants here.
abstract interface class RestaurantsPlanStatusSource {
  Future<RestaurantsPlanStatus> read({required int localActorId});
}

class RestaurantsPlanStatus {
  const RestaurantsPlanStatus({
    required this.product,
    required this.namespace,
    required this.localActorId,
    required this.checkedAt,
    required this.validUntil,
    this.planId,
    this.nameEn,
    this.nameAr,
  });
  final String product, namespace;
  final int localActorId;

  /// Freshness of this observation, not the subscription end date.
  /// The trusted source must cap this by entitlement expiry and recheck revocation.
  final DateTime checkedAt, validUntil;
  final String? planId, nameEn, nameAr;

  void validate(int actorId, DateTime now) {
    if (product != 'restaurants' ||
        namespace != 'restaurants-v1' ||
        localActorId != actorId ||
        checkedAt.isAfter(now) ||
        !validUntil.isAfter(now) ||
        !validUntil.isAfter(checkedAt) ||
        validUntil.difference(checkedAt) > const Duration(minutes: 5)) {
      throw StateError('Unavailable Restaurants status');
    }
    if (planId == null) {
      if (nameEn != null || nameAr != null) {
        throw StateError('Unexpected plan names');
      }
    } else if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(planId!) ||
        [
          nameEn,
          nameAr,
        ].any((s) => s == null || s.trim().isEmpty || s.length > 128)) {
      throw StateError('Invalid plan display');
    }
  }
}
