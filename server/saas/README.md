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
Local employee/owner roles and request-supplied scope grant no authority. The source-only trusted approval creator below composes this port. There
is no deployed approval endpoint or operator enrollment here.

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

Still missing: real Restaurants admission adapter/registration, trusted production proposal/operator
management, production key custody, chosen catalog/features
and commercial policies, bounded network dependency handling, client integration
and release enablement. Prices and billing are deliberately absent. The existing
free offline application remains unchanged and must never wait for this workflow.

The retained emulator log includes Java deprecation messages and transaction
lock-timeout warnings during concurrent operations; transaction retries completed
and acceptance assertions passed. This is not warning-free or performance
qualification. Emulator memory was not exported: unchanged business data is
verified by the acceptance assertions, not a later independent database dump.

## Read-only Accounts admission boundary

`createRestaurantsSessionAdmission` follows canonical product admission fields
from Accounts `912a1ff7905a136683b5f16469e0ab1335a61a38`: revoked-token verification
(`verifyIdToken(bearer, true)`), exact product issuer/audience and custom provider,
required rollout mode, central-managed product admission, matching positive epoch,
current product/central session identity, expiry and revocation. Any deletion
access-operation latch is terminal, including a null-valued property. No pilot
or legacy bypass, exchange, custom-token mint or profile write is included.

The injected Auth adapter must be bound to the exact Restaurants project.
`createRestaurantsAdmissionStore` separately exposes only read snapshots of
`caveAuthPolicy/rollout`, `accountAdmission/{uid}` and `caveSessions/{sessionId}`.
Its explicit version-1 projection includes only needed canonical authority fields;
unrelated cleanup timestamps never escape as SDK objects. It is not the SaaS
store and cannot read or mutate entitlements, business records or profiles.

A product mirror is not proof of independent central freshness. Therefore the
lease factory also requires an explicit trusted `verifyCentralCurrent` read-only
port returning bounded `{current:true, checkedAt, expiresAt}` evidence. Bare boolean
results are rejected; the captured expiry is rechecked after all final awaits and
caps the returned lease. Accounts commit `b26e8db` provides a separate unmounted
`product-session-current-v1` source contract, not a live endpoint. **No live
implementation or invented HTTP protocol ships**. `/broker/redeem` is a one-time exchange and is not reused
as an introspection call. Tests use a clearly fake central authority.

After that awaited check, the product mirror and revoked-token verifier are
checked again, followed by a final coherent mirror/time check. The adapter captures
verified identity/expiry immutably. Explicit trusted `timeoutMs` bounds the whole
response and late results cannot grant a lease; it does not cancel injected SDK
work. All dependencies must be read-only. These checks detect observed retirement
races, not a cross-service atomic revocation guarantee.

## Trusted approval creation and resolution

`createRestaurantsLifecycleApproval` consumes fresh authenticated admission,
explicit permitted plan IDs and a maximum validity-window policy. There are no
default durations or prices. A request selects only a backend-owned proposal and
operation ID. Action, register hierarchy, plan, revision and dates come from the
active proposal. A backend-owned operator record must bind the admitted product
and central identity, permitted registers and explicit actions. Local employee
roles, an operation ID, or a client-provided role confer no authority.

Creation appends an approval and matching audit atomically using a separate
`createRestaurantsApprovalStore` with native create-only preconditions. This port
cannot write entitlements or enroll operators/proposals. Exact retry validates
both records and canonical command/principal identity, independent of Firestore
map-key order. The lifecycle resolver rechecks proposal, operator, hierarchy,
approval/audit integrity and fresh matching admission inside the issuing
transaction. Revocation or changed sessions/revisions fail closed. A new admitted
session needs a newly authorized operation; old operation knowledge is not a
transferable credential.

Authority decisions span admission and product storage; double-checking does not
make those stores globally atomic. The admission port must remain bounded and
read-only even when invoked during a transaction retry. Production enrollment,
proposal creation and their authorized UI/API remain unimplemented.

The expanded pure suite passes **90 tests** covering bounded admission, late
revocation, immutable token inputs, create-only approval races/rollback, audit
corruption, field-order robustness, and strict separate adapter scopes. Synthetic
ports do not qualify real Firebase authentication or Accounts registration.

The separate explicit loopback
`server/saas/scripts/check-restaurants-authority-emulator.cjs` also passed in a
fresh owned emulator for the same demo project. It composes actual product-mirror
projection (including an SDK cleanup Timestamp), mandatory **fake** central and
Auth checks, trusted create-only approvals/audits, issuer and reader. It tests
concurrent exact creation, operator/proposal/audit rejection, retirement during
the central-check await, deletion latch and missing central authority. The business
sentinel remains unchanged by assertions. The process was stopped; source hashes
and logs are retained locally. This does not exercise real Accounts, IAM/rules,
production credentials, operator enrollment or client onboarding.

## Product-side Accounts current adapter (source only)

`restaurants-accounts-current.cjs` is default OFF and injects a trusted authenticated
transport. It sends the original verified source bearer only in a new-purpose
request with the captured exact session tuple. No fetch, URL, token logging,
storage, response cache, service credential or endpoint is included. A production
transport must verify the intended Accounts origin and authenticate the service
for the configured audience, reject cross-origin redirects, and never log the
bearer; matching metadata alone proves neither. There is
no permission to send a real token until that transport and separate reader grant
are reviewed. The source contract rejects unsupported native-bound sessions.

Only the exact minimal current response is accepted, with safe clock values,
matching tuple and explicit <=10-second freshness/expiry and <=2-second timeout.
The result is frozen bounded currentness evidence, not an indefinite boolean.
Admission forwards its per-call bearer and preserves central expiry through final
product checks. Epoch must remain >=1 here (deliberately narrower than Accounts'
>=0 schema). This is a point-in-time check, not atomic cross-service revocation.

Fresh qualification of the structured-currentness change: all 102 fake server
unit tests passed. The changed authority emulator script was rerun successfully
on owned loopback `127.0.0.1:18091`, project `demo-restaurants-saas`, with real
Firestore transactions and fake central/provider authority. Its source hashes
were unchanged during the run and the owned emulator stopped afterward.
Separately, five hash-pinned Accounts/Restaurants source-composition cases passed
in the Accounts review branch: expiry-limited success, bearer mismatch, central
revocation, expiry during final product checks and epoch-zero denial. These do
not qualify a live route, real authentication or grant enrollment.

## Total plan-resolution deadline

The signed plan resolver now captures `config.timeoutMs` (default 15,000 ms;
integer range 1–15,000). One budget covers signature processing, both admission
reads and all snapshot reads. A monotonic elapsed-time guard accompanies the
response timer. Timeout returns `free_offline`; late callbacks cannot start
further reads or return a grant, and completion retires callbacks and clears the
timer. Already-started read-only dependencies are not canceled. Synchronous code
that blocks the Node event loop cannot be forcibly interrupted by this timer.

The combined fake suite passes 119 tests, including 17 deterministic deadline
regressions. An independent review and rerun passed. These tests use no live
services or persistent signing keys. This closes the resolver's unbounded-wait
gap, not the remaining actual transport, Accounts proof authority, enrollment,
production signing-key custody, plan policy or deployment gates described above.
