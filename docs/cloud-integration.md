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

## Authenticated HTTP transport (source integration, not activation)

`HttpCloudStatusTransport` implements the existing CloudApiBoundary
`POST /v1/entitlement` contract. The production application does not instantiate
it yet: a qualified HTTPS Cloud origin and trusted Cave Accounts session broker with
explicit audience/client scope are prerequisites. Cloud has no Firebase Auth
project or duplicate authentication user in this architecture. Never forward a POS, Restaurants or
Shops Firebase token as Cloud identity, and never fabricate a session from local
staff, email or decoded client claims.

Inject an abort-capable `http.Client` and `CloudSessionProvider`. Session keys are
unique non-reused generations, rotated synchronously on logout, replacement or
revocation, including A -> B -> A. Lease tokens remain in memory, are sent only
as bearer headers to the configured exact origin, and are never serialized or
logged by this adapter. No cookies, redirects, retries or enrollment writes.

The adapter bounds total time (8 seconds default, maximum 10) and response bytes
(64 KiB, including unknown-length streams). It rejects cacheable/non-JSON/error
responses and validates exact product/organization/instance scope and freshness
before returning anything. Session changes discard results at the next check;
stalled requests abort at the timeout, not an immediate revocation signal. The
injected client must support AbortableRequest. Returned status is unsigned,
display-only and cannot activate paid/offline rights.

Fake HTTP tests use the service-generated response fixture, assert zero HTTP for
missing/wrong-issuer/audience/client/expired/session-mismatched leases, and cover redirects,
auth failures, streaming overflow, timeouts, abort signalling and account changes.
No deployed endpoint, real login, billing or customer data was used.

### Tenant-native catalog contract

The HTTP transport now targets the native catalog enrollment contract from Cloud
`79acf69` (original native shape introduced at `0648277`): pending/canceled only, empty features,
null paid expiry. Legacy active snapshots and fake settlement must not appear as
native activation; the transport rejects them. The generic legacy parser remains
separate for historical contract testing and is not a paid-rights authority.

`tool/cloud_native_status_fixture.json` captures actual tenant application wire
responses for this product, including fake-active denial. Regenerate with
`node --experimental-strip-types tool/export_cloud_native_fixture.mjs /path/to/clean/cloud/repo PRODUCT`
where PRODUCT is `pos` or `restaurants`. The generator refuses dirty source and
uses only Cloud's in-memory test fixture and fake central Accounts introspection, never deployed data.
The native HTTP tests replay captured response status, headers and body.

### Accounts-only identity correction (2026-11-16)

Cloud authentication belongs exclusively to Cave Accounts. The native transport
no longer expects a Cloud Firebase project token. Its injected session lease must
be supplied by a trusted Accounts broker and match the exact Accounts issuer plus
explicitly qualified Cloud audience/client ID. Local metadata checks are not JWT
verification or proof of admission; the server remains authoritative. Do not
construct leases from user-entered claims or reuse product Firebase tokens.

The external Accounts broker/token protocol is still unqualified. No login URL,
token exchange, client ID default or production audience is guessed or activated
here. Tests use fixture-only audience/client values. Existing pinned native
response fixtures establish response shape only, not approval of live authentication.
The current generator uses direct Accounts fake introspection, not Firebase admission.

### Central Accounts contract refresh (2026-11-16)

The native fixture exporter now executes `createDirectAccountsCatalogApplication` from Cloud source `79acf69`, using fake server introspection with the central Accounts issuer, Cloud audience and client. This supersedes the earlier historical Firebase-admission fixture. Generated pending/canceled snapshots, fake-active denial, unknown-organization denial and revoked-session denial are replayed through the product HTTP adapter. No real login, introspection endpoint, Firebase Auth initialization, production request or customer record is used.

This qualifies the source response boundary only. The native login/session provider and audience-to-endpoint deployment mapping still require qualification; no endpoint is activated and no paid entitlement is granted. Free offline operation remains unchanged.

### Product plan request journey (source-only)

The services screen now keeps an explicit Free offline / no Cave account card. An injected `CloudPlanJourney` can load a scoped published catalog, display exact minor-unit prices and billing periods, and confirm a pending enrollment request. Catalog plans and acceptance fixtures are generated from Cloud `1060fd1` using fake central Accounts introspection. UI never calls this a paid activation, collects money, or changes license limits.

Signout, account/catalog change during confirmation, disposal, repeated clicks, bounded timeouts and ambiguous enrollment are fail-closed. After an attempted request, uncertain state needs reconciliation, not blind resubmission with a new subscription ID. Source-only gateway implementations must check operation.current before network dispatch and use the same subscription ID. No production gateway or login action is configured by default. Native Accounts issuance, API exposure, authoritative settlement and signed offline paid entitlement remain separate release prerequisites. Do not seed catalog prices or interpret local unlimited sentinel zero as Cloud capacity zero.

### Native composition boundaries (source-only, 2026-11-16)

`AccountsCloudSessionProvider` is an in-memory lifecycle implementation around a trusted injected `CloudAccountsBroker`, NOT a native login protocol. It clears local authority on expiry/signout, gives replacement sessions fresh generation keys, revokes the previous grant before replacement, prevents concurrent issuance and discards/revokes late or invalid grants. Failed remote logout is explicitly unconfirmed; disposal is local cleanup only. The broker must separately qualify native registration, system-browser callbacks, issuance and remote revocation. Do not reuse the web-only `cave-cloud-web` client, cookie or grant. Local lease metadata checks are not server authentication.

`HttpCloudPlanGateway` implements exact scoped `catalog.plans` and `catalog.accept` commands with explicit origin/audience/client configuration, matching current Accounts leases, stale-operation/session checks, bounded abortable response reads, no cookies/redirects/retries and pending-only acknowledgement. It remains unmounted. A composed fake test covers session → catalog HTTP → pending request → logout; total focused suite is85 per product with clean analysis. No deployed/native sign-in or charge was tested. Public read-only catalog access does not authorize the enrollment command, and a web sign-in pilot does not qualify native clients. Free offline operation remains unchanged; customer subscription still needs reviewed native handoff, API admission and real settlement/entitlement boundaries.

### Native callback isolation and empty catalog (source-only)

`CloudNativeCallback` is reusable local callback plumbing: secure state and S256 PKCE material, IPv4 literal loopback ephemeral port, strict single-use callback parsing, explicit cancel/dispose and bounded timeout. Tests use real loopback sockets with synthetic codes only. It opens no browser, contacts no Accounts/Cloud service, registers no client/callback and redeems no code. `/oauth/callback` is a candidate local receiver path, not an approved server redirect. The existing product native broker exchanges Firebase custom tokens and must not be reused for Accounts-only Cloud. Cloud internal service-authenticated session routes must not receive desktop calls or embedded service credentials. Native client registration/redirect/issuance still needs a separately reviewed server contract.

The confirmed unpublished catalog result `{product, revision:null, plans:[], availability:'not_published'}` is strictly validated and displayed as no published online plans, with free offline use retained and no request action. Published contract and pending-only enrollment are unchanged. No live native integration or payment qualification is implied.

### Native PKCE composition implemented (source-only)

`NativeCloudAccountsBroker` now implements the separately defined Accounts native launch/redeem/revoke protocol, using clients `cave-pos-native` and `cave-restaurants-native`, fixed central Accounts authority, `/auth/cave/callback` loopback and exact full lease validation. System-browser opening is injected; no service credentials, Cloud Firebase users, web-client grants or browser cookies are reused. The receiver retains its redirect after socket closure for redemption. Native resources are `/native/{product}/v1/commands` and `/native/{product}/v1/entitlement`, without Origin/Cookie; fixtures are generated from actual native Cloud source `ac200a0`. Earlier web-route references above are historical and superseded.

`CloudProductAccess.native` composes broker → in-memory session → native HTTP gateway → plan journey. Services screens accept this opt-in composition and provide explicit connect/cancel/disconnect controls; default remains unconfigured and offline. Signout clears local access immediately and reports unconfirmed remote revocation honestly. HTTP timeout may leave server issuance outcome unknown; no automatic retries occur. Real native client registration, callback consent, resource mounting and admission are not enabled by this source code.

First-paid-setup is not complete: safe organization discovery/selection and explicit installation binding remain server-contract work. Current composition requires a trusted scoped binding; never derive an organization from UID or invent tenant records. Settlement, signed paid entitlements and final installer/end-to-end acceptance also remain separate. Development tests use fake external HTTP plus actual local loopback sockets, not real Accounts sign-in or customer subscriptions.

### Actual Accounts native lease fixture qualification

`tool/export_accounts_native_fixture.mjs` executes the committed Accounts native
core and HTTP adapter with an isolated in-memory store and synthetic central
identity. `tool/accounts_native_fixture.json` records source commit
`7d82bd8e69360ff9725998f7cd82d6b77708d995` and launch/redeem/revoke outputs.
The native Flutter broker tests consume the actual redeemed lease shape instead
of hand-maintained token metadata. Regeneration requires a clean Accounts checkout
with its existing esbuild dependency; no listener or network is used by export.
All fixture tokens are ephemeral synthetic values, already revoked in that memory
store. They are not production credentials. Focused broker/callback checks pass
16/16 for each product. External HTTP remains mocked; real local loopback is
exercised. This is not native production registration or installer acceptance.

### Native membership discovery and explicit binding transport

The source gateway now supports `workspace.organizations` and acknowledged
`installation.bind` on fixed product-native routes. It validates indexed coverage
as `known_memberships_only`, bounded revision/offset paging and current roles.
`not_indexed` and `repair_needed` remain distinct unavailable states, not proof of
an empty account. There is no automatic organization assignment, global scan or
reconciliation. Binding requires explicit acknowledgment and a caller-retained
stable key; uncertain writes must not be retried with a fresh key.

Actual source fixtures now come from Cloud
`0df79d836e016bd7d1fc2203e975b196de1c0902` and bind the synthetic installation before
pending enrollment/status. The combined focused native suite passes 117 tests
per product. No production endpoint, registry, membership seed or payment changed.
The selection UI and durable installation-intent storage are still separate
composition work: callers must not fabricate a known organization or mount the
native flow merely because the transport tests pass. Free offline use is unchanged.

### Optional native organization setup UI (source only)

`PosServicesPage.cloudWorkspace` accepts explicit `CloudWorkspaceAccess`; no
production app supplies it by default. The bilingual UI connects Accounts only
on request, lists known memberships with a partial-coverage notice, and requires
separate confirmation to link an installation. Optional new-organization creation
is shown only when a durable creation-intent provider is supplied. Creation does
not auto-select, bind, enroll, charge or grant paid rights. Contract fixtures use
Cloud `cbc72ca2b15ffe723e55d970ef88188a53bf3964`.

Changing organization immediately disposes the previous plan journey; the bound
organization name and ID are displayed with plans. Cancel/continue-offline,
sign-out and widget replacement invalidate pending work. Stale prepare/network
results cannot install a journey or continue discovery on an old session.

Local intent files contain non-secret product/organization/installation/request
identifiers only, never tokens. Use separate app-private files for installation
and new-organization intents. Exact-name hashes bind organization-creation retries.
Changed/corrupt/partial intents fail closed and need explicit reconciliation;
there is no automatic reset or new retry key. The store supports one app isolate,
with canonical-path serialization across instances. OS nonblocking lock contention
fails closed. Multi-isolate concurrency, directory-fsync/power-cut durability and
actual installer filesystem behavior remain unqualified. These files are not
licenses or membership authority. No production native registration was changed.

### Actual settings route and default-off development composition

The normal services settings route now mounts `CloudNativeServicesPage`, which
preserves the existing offline page unless `CAVE_NATIVE_CLOUD_SETUP_ENABLED` is
explicitly enabled in a non-release desktop build. The flag defaults false and
is ignored for release, web and mobile builds. No build invocation or production
flag was enabled by this source change.

The enabled development route owns one `CloudNativeRuntime`: the existing native
Accounts broker opens only the system browser, the in-memory session is scoped
to the route, and disposal invalidates pending work and closes its HTTP client.
Construction makes no HTTP, browser or directory calls. After an explicit choice,
local non-secret intents use separate `installation.json` and
`organization-create.json` under the product-specific app-support directory.
Reopening the route requires an explicit connection again; saved IDs do not convey
authentication or paid access. Existing settings permission gates remain intact.

This makes the source flow composable through the actual app route, not a live
native release. Server registration/mounting, deployment, real desktop browser
acceptance and installer/offline power-cut qualification remain separate gates.

Route disposal and stop-waiting clear local authority only, not verified remote
revocation. The owned client closes; an already issued native grant may remain
valid until expiry. Explicit Disconnect performs the bounded remote revoke and
reports when it cannot be confirmed. Synthetic runtime tests do not qualify real
native login, OS installer behavior or production browser acceptance.

### Pending enrollment reconciliation and cancellation

Native plans now expose explicit status refresh and separately confirmed pending
request cancellation, pinned to Cloud source
`30bedd83c89751522c07d541c54d18c19556be51`. The confirmation names the exact
organization, product and immutable subscription. Cancellation keys are derived
from the complete immutable binding, so uncertain outcomes retry the same scope
and key rather than creating another request. Canceled request IDs cannot be
reused for another enrollment; that remains a separately reviewed new-intent flow.

Only verified pending/canceled, unsigned online snapshots are displayed. Active
or paid-right outputs fail closed in this source lane. A failed status read is
not proof that no subscription exists. A cancellation response must explicitly
report paymentChanged false and canceled revision1; malformed/paid-effect outputs
remain uncertain. Refresh/retry never automatically enrolls, activates paid
features, changes local access, refunds or cancels an external payment.

An in-flight provider payment is outside this contract. No live native endpoint,
provider interaction or production subscription was changed. Session loss and
widget replacement cannot apply late cancellation state or authorize an old
tenant's confirmation. Free offline operation remains available.

### Explicit fresh request after confirmed cancellation

A separate confirmation can prepare a new request identity only after a fresh
online canceled-status read for the current session, organization, installation
and old immutable subscription. It performs no enrollment or payment. Local
compare-and-swap requires the old persisted scope/subscription to still match;
only the subscription UUID changes. Organization, product, installation and
installation-binding key remain unchanged. Competing or stale rotations fail
closed, and reopening reads the same newly persisted identifier.

Logout, tenant changes and repeated clicks cannot install a stale journey or
silently create multiple requests. Local persistence can still finish after a
client timeout: no remote enrollment is started, and a stale retry must not
replace the new saved identity. Reconnect/reopen setup to load the saved intent
when local completion is uncertain; do not delete the intent or fabricate a fresh
key. This retains the single-isolate/private-path and no power-cut guarantee.

### Cross-project native runtime fixture

The fake-only fixture generator now executes Cloud runtime source `5bcafaf`,
including its actual transport, verifier and fixed native application routing.
Only the in-process fixture explicitly enables the otherwise default-off runtime.
Managed OIDC and Accounts HTTP are synthetic injections, not real credentials or
network calls. The fixture covers disabled dependency isolation, wrong web-client
identity rejection, admission denial without token work, current membership,
binding and pending/canceled requests. Existing Flutter product/settings tests
consume the resulting exact response bodies. This qualifies source composition,
not raw HTTP ingress, deployed native endpoints, OS browser login or full E2E.

### Explicit known-membership list repair

The native settings page can now repair its navigation hints from up to 100
unique organization IDs the signed-in person explicitly supplies. Confirmation
precedes a fresh discovery revision read and revision-checked self-reconciliation.
No directory scan, guessed IDs, new organization, membership grant, installation
bind or subscription is performed. Missing/repair markers use null revision; a
conflict fails without automatic retry. The list is reread only after success.

The current plan journey is cleared before repair. Logout, replacement and stale
responses cannot restore an old workspace. A sent repair can complete server-side
after cancellation; that only repairs navigation hints subject to current canonical
membership checks, not access. Reconnect and explicitly refresh rather than assume
a failed response proves no change. Free offline use is unchanged.
