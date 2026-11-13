/// POS-owned online boundary. Implementations must authenticate through Cave
/// Accounts, never through Shops or a second POS password/profile store.
/// This is an application contract, not a deployed HTTP protocol.
abstract interface class PosOnlineService {
  Future<PosOnlineStatus> status();
}

/// Only the offline baseline is offered until server-side plans, signed
/// entitlements and Accounts product registration are qualified. No client-side
/// plan selection may grant paid capabilities.
class PosOnlineStatus {
  const PosOnlineStatus.offline()
    : accountsAvailable = false,
      plansAvailable = false;

  final bool accountsAvailable;
  final bool plansAvailable;
  String get productId => 'cave-restaurants';
  String get planId => 'free_offline';
  bool get requiresAccount => false;
  bool get requiresShop => false;
}

/// Explicit unprovisioned adapter: no HTTP, token storage, Firebase startup,
/// billing, automatic linking or business-record changes.
class UnavailablePosOnlineService implements PosOnlineService {
  const UnavailablePosOnlineService();

  @override
  Future<PosOnlineStatus> status() async => const PosOnlineStatus.offline();
}
