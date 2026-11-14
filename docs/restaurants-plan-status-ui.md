# Restaurants plan status UI

The owner Services page now includes a Restaurants-specific informational status card in English and Arabic. The service map and free-offline/account notices remain available. Its source defaults to `null`: production makes no network calls and shows that online plan checks are not configured. It does not offer purchases, activation, prices, renewal or entitlement grants.

`RestaurantsPlanStatusSource` is an injected display-only boundary. A future production adapter must independently authenticate the Restaurants installation and session, verify current server-owned membership/entitlements and revocation, and cap freshness by expiry. A local actor ID is only UI correlation, never online authority. This increment does not solve or enroll that authority.

The UI rejects foreign product/namespace/actor results, invalid names and stale or over-five-minute observations. Requests have a 15-second timeout. Source removal/replacement, same-ID new sessions, disposal and expiry discard old results. Failure preserves offline use. Existing Shops subscription pages stay hidden.

## Verification

35 tests passed across:
- `test/restaurants_plan_status_test.dart` (14 model/widget cases)
- `test/settings_permissions_test.dart`
- `test/restaurant_service_map_test.dart`
- `test/pos_online_service_test.dart`

Focused analysis of six changed Dart files reported no issues. Tests use fake status sources and local snapshots; no live credentials, provider, billing, hardware or deployment. This is host-widget evidence, not packaged-native or live SaaS acceptance. An independent reviewer inspected the implementation and the final test updates.
