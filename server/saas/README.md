# Optional Restaurants SaaS workflow (unconnected source)

This is a **disabled-by-default, unconnected workflow**, not a deployed backend or release
activation. No Flutter application imports it. Free offline sales, restaurant
operations and local records remain unconditional; every result includes
`offlineCore: true`. Invalid or unavailable online authorization returns the same
immutable `free_offline` result. No price, add-on or actual paid feature is chosen.

Run the synthetic acceptance suite with installed Node only:

```sh
node --test server/saas/test/*.test.cjs
```

The ordinary Node suite uses ephemeral in-memory RSA keys, fake coherent stores,
fake SDK transactions and fake Accounts leases. It neither writes keys nor calls
services. A separate explicit loopback emulator script qualifies the injected
Firestore adapter; neither suite qualifies real Accounts or production.

## Trusted composition, not caller configuration

`createRestaurantsPlanContract` requires explicit `enabled: true` plus all of:

- Reviewed actual Restaurants project ID and audience, product `restaurants`,
  namespace `restaurants-v1`, and a `restaurants:`-prefixed key ID. There is no
  default Firebase target, environment auto-enable or caller-selected project.
- Dedicated RSA public key (at least 2048 bits), its exact SPKI DER SHA-256
  fingerprint, and a nonempty trusted list of other-product key fingerprints.
  The pin must match and must not equal any listed other-product key. Deployment
  must establish that this list is complete/current and the key is genuinely
  Restaurants-owned. Metadata cannot prove ownership or detect an omitted key.
- `sessionLease(bearer)`, implemented by a genuinely Restaurants-bound Accounts
  adapter, freshly checking central admission, token issuer/audience, session
  revocation and retirement. It returns exact configured `projectId`, `audience`,
  kind `restaurants-session`, admissionState `central-managed`, product UID,
  central UID, session ID, positive integer admission revision and expiry in epoch milliseconds. This module does not authenticate
  raw Firebase tokens itself and must never receive a caller-built lease.
- A project/namespace-bound trusted `readSnapshot(callback)` store. Its `get(path)`
  must read one coherent current backend-owned snapshot, not a client cache.
- A trusted plans-only Map with entries `{enabled: true, features: [...]}`. No
  pricing/add-on fields are accepted; optional grants come from this captured
  catalog, never claims or request-supplied roles/features. No real catalog ships.

The returned function accepts only a bearer, installation selector and signed
entitlement. Central Accounts remains canonical identity/profile; this contract
has no profile copy/write, local employee role, membership provisioning or auth
exchange. Local `owner` status does not authorize online plans.

## Separate signature and current scope

The two-segment token is payload-base64url + signature-base64url, but the signed
bytes are **`cave-restaurants-plan-v1.` + payload-base64url** using RSA/SHA-256.
This deliberately does not accept POS's signing envelope even with an incorrectly
reused key. No algorithm, public key or trusted configuration comes from a token.
Claim kind is always `restaurants-plan`; exact configured audience/project/key ID
and the current entitlement ID/revision/plan/scope/time window must all match.

Only these read paths exist:

- `restaurantsInstallations/{installationId}`
- `restaurantsOrganizations/{organizationId}`
- `restaurantsBranches/{branchId}`
- `restaurantsRegisters/{registerId}`
- `restaurantsMemberships/{organizationId}/users/{admittedProductUid}`
- `restaurantsEntitlements/{entitlementId}`

Every row must have the exact project/namespace, `state: active`, and explicit
`revokedAt: null`. Membership must explicitly include the register; no wildcard,
owner-role or POS membership is substituted. Entitlement rows match all signed
comparison fields. There is no authorization cache. Admission is freshly rechecked after awaited store reads with the same original
product UID, central UID, session ID and admission revision. Lease and entitlement expiry
are rechecked after that second admission read; errors, missing rows and nonboolean results
fall back offline. As with the POS reference, supersession must update the stable
entitlement record/revision. This reader does not provision or enforce one
entitlement ID per register.

## Provenance and remaining work

Read-only design references: POS checkout at
`72475e10a2c37863cfe475bb6d390fb7146329f3`, specifically
`server/pos-online-plan-gate.cjs`, `pos-installation-authorizer.cjs`,
`pos-current-entitlement.cjs`, `pos-plan-entitlements.cjs`,
`pos-entitlement-signature.cjs`, and Accounts bridge contract in
`pos-accounts-bridge.cjs`. This is an independent Restaurants implementation,
not a POS store/credential/namespace import.

Still required before any use: authoritative product/project/audience/key review,
central Accounts registration and verified admission adapter, isolated read-only
store adapter/security review, coherent revocation delivery, bounded dependency
latency/cancellation, membership and entitlement lifecycle policy, production integration qualification and explicit enablement/deployment approval.
The bounded local emulator qualification below does not satisfy those gates.
No HTTP endpoint, SDK initialization, production signer/private key, billing,
provisioning, cloud/security configuration or paid service is included. A portable
trusted issuer and injected SDK adapter are described below. The local
app must never wait on this optional online decision to permit offline work.

## Point-in-time authorization limitation

The second authoritative admission read closes the tested stale-first-lease
window. It does **not** make Accounts admission and the product membership store
one atomic cross-service transaction. Revocation after either completed read is
possible; callers must not treat the result as a durable authorization or use it
to bypass fresh authorization for a later action. No cached entitlement grant is
provided here. A future composed backend must define its consistency and
revocation guarantees explicitly before use.

Shared SaaS, partner programs and a shared administration panel are deferred.
This separate, disabled source contract is not approval for a shared store,
shared keys, shared memberships, deployment or application wiring.

## Trusted issuance, renewal and revocation

`createRestaurantsEntitlementLifecycle` uses portable `store.atomic`, `approve`
and `signBytes` ports. All are trusted server composition, never request fields.
The only request selector is an operation ID. Knowing that ID is not permission:
`approve(tx, operationId)` must authenticate the server caller and read current
backend-owned operator/approval scope and revocation within that transaction.
Local employee/owner roles and request-supplied scope grant no authority. There
is no production approval creator, operator enrollment or HTTP endpoint here.

One hashed entitlement ID is stable for a Restaurants project/org/branch/register
scope. Issuance, renewal or revocation and its operation receipt commit together.
Expected revisions reject competing stale commands; exact retries return the
original result without extending dates. Replayed receipts are checked against
the entire approved command, current row and pinned signature. Corrupt, expired,
not-yet-valid, revoked or superseded retries fail closed. Renewal is an explicit
approved later expiry, not an automatic charge or inferred subscription. Revoked
records cannot currently be reactivated by this module; a separately reviewed
policy/workflow is needed rather than silently guessing commercial behavior.

The synchronous signer must be local, side-effect-free and safe for transaction
retries. Only synthetic ephemeral keys are used in tests. Signed tokens use the
same Restaurants domain-separated envelope and trust pins as the existing
reader. No POS credentials, memberships, keys or product store are reused.

## Injected Firestore port

`createRestaurantsFirestoreStore` accepts an already-created client and exact
trusted Restaurants config, with explicit `enabled: true`. It imports no SDK,
looks up no credentials and selects no default/environment project. Its portable
`readSnapshot`/`atomic` callbacks expose only bounded plain-data get/set operations.
Only entitlement and operation-receipt documents are writable. Installation,
organization, branch, register, membership and lifecycle approval/operator paths
are read-only; business, profile and authentication documents are inaccessible.
Handles expire after each transaction callback/retry. Reads must finish before
writes; no deletes, merges, transforms or raw SDK handles are exposed.

This is application-side scoping, not a replacement for backend IAM/security
rules. Store binding and the trusted approval adapter must be reviewed in the
actual backend before activation.

## Verified bounded acceptance

The combined synthetic suite passes **58 tests**. Independent review found and
fixed weak stored-receipt replay validation before acceptance. The loopback-only
`server/saas/scripts/check-restaurants-emulator.cjs` also passed against the
already-installed Firestore emulator in an owned process using hardcoded
`demo-restaurants-saas` on `127.0.0.1:18091`. It verifies actual transaction
concurrency, stable renewal, membership/operator revocation, stale revision
rejection, post-write rollback, issued-token round-trip through the reader,
forbidden business writes and retired handles. The fixture business sentinel
was unchanged. Caller/Accounts admission are fake; keys exist only in memory.
The emulator was stopped and logs/source hashes retained locally.

To reproduce, deliberately start an isolated emulator for that exact demo
project/loopback port, then set `FIRESTORE_EMULATOR_HOST=127.0.0.1:18091` and
`RESTAURANTS_FIREBASE_ADMIN_PATH` to an existing installed `firebase-admin` module
path before running the script with Node. The script rejects missing/different
endpoint configuration. Do not point it at a live project. No SDK installation
or live fallback is built into the script.

Still missing: real Restaurants admission adapter/registration, trusted approval
creation/operator management, production key custody, chosen catalog/features
and commercial policies, bounded network dependency handling, client integration
and release enablement. Prices and billing are deliberately absent. The existing
free offline application remains unchanged and must never wait for this workflow.

The retained emulator log includes Java deprecation messages and transaction
lock-timeout warnings during concurrent operations; transaction retries completed
and acceptance assertions passed. This is not warning-free or performance
qualification. Emulator memory was not exported: unchanged business data is
verified by the acceptance assertions, not a later independent database dump.
