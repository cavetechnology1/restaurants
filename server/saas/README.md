# Optional Restaurants SaaS plan contract (source only)

This is a **disabled-by-default, unconnected contract**, not a backend or release
activation. No Flutter application imports it. Free offline sales, restaurant
operations and local records remain unconditional; every result includes
`offlineCore: true`. Invalid or unavailable online authorization returns the same
immutable `free_offline` result. No price, add-on or actual paid feature is chosen.

Run the synthetic acceptance suite with installed Node only:

```sh
node --test server/saas/test/*.test.cjs
```

The tests use ephemeral in-memory RSA keys, a fake coherent store and fake
Accounts leases. They neither write keys nor call services. They establish source
contract behavior, not Firebase, central Accounts or production qualification.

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
latency/cancellation, membership and entitlement lifecycle policy, fake emulator
and integration qualification, and explicit enablement/deployment approval.
No HTTP endpoint, Admin SDK, signing/issuer function, private key, billing,
provisioning, cloud/security configuration or paid service is included. The local
app must never wait on this optional online decision to permit offline work.

## Point-in-time authorization limitation

The second authoritative admission read closes the tested stale-first-lease
window. It does **not** make Accounts admission and the product membership store
one atomic cross-service transaction. Revocation after either completed read is
possible; callers must not treat the result as a durable authorization or use it
to bypass fresh authorization for a later action. No cached entitlement grant is
provided here. A future composed backend must define its consistency and
revocation guarantees explicitly before use.

The proposed shared SaaS architecture across Cave products is still undecided.
This separate, disabled source contract is not approval for a shared store,
shared keys, shared memberships, deployment or application wiring.
