/// Projection and release acknowledgements are informational, never sales.
/// This transport-free guard is called before any order reconciliation write.
bool isNonEconomicOrderProjection({
  required String? protocol,
  required bool hasEconomicOwner,
  required bool hasBookkeepingAction,
}) =>
    // Both products emit non-economic acknowledgements. A partial/misrouted
    // POS marker is not a Restaurants sale merely because other markers are
    // absent; future versions of either known family remain non-economic.
    protocol?.startsWith('cave-pos-web-order-projection-') == true ||
    protocol?.startsWith('cave-restaurants-web-order-projection-') == true ||
    protocol?.startsWith('cave-pos-web-order-release-') == true ||
    protocol?.startsWith('cave-restaurants-web-order-release-') == true ||
    hasEconomicOwner ||
    hasBookkeepingAction;
