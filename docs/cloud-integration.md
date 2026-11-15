# Cave Cloud integration boundary

This source-only integration implements a display-only online commercial status client. It is disabled by default and has no production endpoint, credentials, enrollment or payment calls. The same versioned contract is used in POS and Restaurants.

Cave Accounts remains identity; Cloud owns commercial plans/subscriptions; the product owns local operational data. Bind every request to subscription, organization, product and installation instance. Never authorize from a local staff ID or email. A future authenticated transport must obtain current Cloud admission and membership on every query.

`CloudCommercialStatusClient` validates the exact unsigned ProductAccessService response, freshness and tenant/product/instance binding. Call invalidateSession on account/signout/installation changes and clear any previously displayed status immediately. Only the latest in-flight request can return; transport waits are bounded to 10 seconds by default. Responses are informational only: never feed them into LicenseService, EntitlementService or checkout enforcement. Existing free/offline behavior is untouched.

Run `dart tool/cloud_commercial_contract_test.dart` for isolated contract checks. No production I/O occurs.

## Remaining before activation
- Deploy and independently qualify the Cloud authenticated read boundary and canonical installation ownership, then inject a trusted transport. No shared Firestore client access.
- Wire the informational view with account-switch cancellation and failure states.
- Paid offline rights require the separately reviewed signed-license issuance, pinned key distribution, revocation horizon, trusted clock/revision persistence and explicit commercial/grace policies. An unsigned online snapshot is never a license.
- Test timeout, canceled subscription, tenant crossing, deleted account, restart and power loss. Free core and existing local records stay accessible.
- Payment enrollment requires an authoritative server quote, idempotent verified provider settlement and entitlement projection. No production payment provider is configured by this change.

## Fixture provenance
`tool/cloud_product_access_fixture.json` was generated locally from Cave Cloud commit `807fa72` using actual Cloud/MemoryStore/ProductAccessService with a fictional owner, organization and zero-value fake payment. It is not production evidence. The Dart contract test parses that exact service output as well as adversarial hand-built cases. Regenerate the fixture from the Cloud service whenever its schema changes; do not manually relax parsing to accept new authority fields.

Regenerate with `node --experimental-strip-types tool/export_cloud_fixture.mjs /path/to/cave-cloud` (Node 22+, local fake-only execution).

## Status-card milestone
Shared English/Arabic informational card now clears displayed/in-flight state on session/client/binding changes and expiry, prevents repeat requests and preserves offline messaging on failures. Restaurants services includes the unconfigured card; POS component is not wired into the legacy Shops billing screen. No live Cloud transport exists yet. Cloud registration/runtime/auth, dynamic-catalog entitlement bridge and installation ownership remain prerequisites.
