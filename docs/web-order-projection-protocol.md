# Non-economic web-order receipt protocol v1

Implemented on the isolated POS roadmap branch; NOT enabled in a release, UI,
network adapter, or production. Backend code is coordinated separately.

Protocol: `cave-restaurants-web-order-projection-v1`.
The original Shops order already owns stock, revenue, payment and debt. A POS
copy is an informational receipt projection, never another sale. Do not pass it
to staffCheckout, OrderService, payment/return services or ordinary order import.

## Storage and retry

`WebOrderProjectionStore` uses separate `web_order_projection_requests` and
`web_order_receipt_projections` tables. It never writes orders, order items,
products, customer balances, payments or financial reporting views. Consequently
it cannot overwrite a pending local sale with the same remote order ID.

Receipt ID is SHA-256 of JSON `[shopId, orderId]`, matching the backend. The
prepared request records shop/order, enrolled register, branch, authenticated
actor and source revision. Prepare before network access. Recover the original
request from SQLite after process loss with the same authenticated scope. Changed
source/register/account context requires review, not an overwritten intent.

Server input contains only shopId, orderId, registerId, branchId, sourceVersion.
Actor identity must come from authenticated transport, never the request body.
The future transport performs claim then record/replay and returns
`{receipt, replay}`. No concrete transport is shipped here. The coordinator
rechecks context after the response; a real adapter must serialize identity/shop
switches and enforce authorization on receipt reads. Client shape checks are not
a substitute for backend authorization.

The immutable acknowledgement must match the exact request plus:
- state=`recorded`, canFinalize=false
- economicOwner=`shops-original-order`
- stockAction/paymentAction/bookkeepingAction=`none`
- top-level enrolled branch; snapshot branch is the same for branch inventory,
  and null or the same enrolled branch for global inventory.

The backend's canonical snapshot is retained, not repriced locally. Status is
paid/partially_paid/unpaid; invoiceId may be null or a string. Receipt replays must
match the original acknowledgement; altered receipts never replace it silently.

## Economic import defense

Ordinary reconciliation rejects projection protocol markers (including unknown
versions), economicOwner or bookkeepingAction before touching economic rows.
Real projection documents belong only in backend `posOrderProjections`, not
`orders`. This is defense in depth, not a new polling path. Existing ordinary
remote POS sales continue through the existing reconciliation flow.

## Cross-product verification

`test/fixtures/pos-order-projection-v1.json` is an exact synthetic fixture generated
by the backend's operation-key/snapshot implementation. POS verifies the receipt
ID and snapshot match. Tests cover concurrent retries, request/ack persistence,
lost response/restart recovery, account/register mismatch, malformed response,
immutable acknowledgement, same-ID pending local sale preservation, and rejection
of a misrouted projection before economic import. Existing two-till reconciliation
regressions run alongside these tests. No live customers, charges or refunds used.

## Required before activation

Authenticated transport and exported backend endpoints remain off. Complete
server-enrolled register lifecycle, identity-switch serialization, all order-writer
fences, authorization for offline receipt reads, UI/receipt rendering and actual
cross-process end-to-end acceptance before enabling. This does not yet replace
the legacy QR cancellation workflow or claim the whole POS roadmap is finished.

Verification on 13 November: 66 projection/import/two-till regression tests
passed; focused new-code analysis clean. Existing reconciliation-test file has
pre-existing style-only lint findings; no runtime or compilation finding in the
focused check. No full suite, production transport or native installer tested.

## Disabled authenticated-session and receipt preview increment

Added `WebOrderProjectionSession`: FIFO serialization for projection work and
explicit identity/shop/register transitions. Failed operations do not poison
queued sign-out. The disabled-by-default authenticated operations adapter checks
the authenticated actor before claim, before record and after record, whitelists
the five server fields, and bounds auth/claim/record waits to 15 seconds each.
A late claim response after timeout cannot start recording. A timed-out record
may already exist server-side: recover the original persisted request and replay,
never create a compensating sale. The future native invoker should cancel its
underlying HTTP request when possible; timeout alone cannot undo server work.

The adapter is injected, not a concrete live HTTP endpoint. No tokens, endpoints,
route bindings, account service changes or backend exports were introduced.
Every actual context transition must use the shared gate before activation;
external auth revocation is also checked but still requires server enforcement.
Offline receipt reads must be authorized before passing a projection to the UI.

The new read-only receipt widget displays the original Shops invoice snapshot
with explicit no-new-sale wording. EN/AR RTL, narrow320px and 2x text-scale widget
tests pass. It exposes no checkout/payment/return/print callbacks and has no route.

23 focused store/session/widget tests passed, including a fake authenticated
operation through the session and isolated SQLite, repeated acknowledgement,
same-ID local sale preservation, sign-out and hung-request recovery. This is
fake end-to-end acceptance, NOT live-provider or backend emulator integration.
Server fences/enrollment, native session wiring, scoped receipt access, backend
endpoint export and cross-process acceptance still gate activation.

Follow-up alignment with Shops backend `5c9ff72`: precision is restricted to0–4;
weighted fractional line totals remain raw (0.335 + 0.335 keeps server aggregate
0.67, never sums rounded display lines). A scoped client/session receipt read
checks current context before and after load, persisted actor/register/branch and
source revision. Views must still close on context changes once routes are wired.
The isolated Shops callable mapping names `claimPosOnlineOrder` and
`recordPosOrderProjection` are injectable, not live bindings; backend exports
remain off. Existing native Shops Firebase callable transport is the intended
bridge, not the Accounts API. Follow-up27 focused synthetic tests passed, analysis
clean; no native acceptance or live network requests performed.

Native bridge increment: `NativeShopsProjectionOperations` uses the existing
Shops Firebase callable origin and current product token. It is default-disabled,
unwired and never called by a released UI. It verifies actor/shop/branch/register
before dispatch and after response, captures the checked token for the request,
and rejects failed/malformed callable responses. The server still verifies actual
authentication and transactional admission; decoding a local JWT is only a scope
precondition. Five isolated fake-HTTP tests passed, including context mismatch,
response-time context change and server rejection. This is NOT a real-provider
qualification. Shared gate wiring across every identity/branch/restore path must
still be reconciled with the separate beta identity candidate before activation.

Native-session guard follow-up: adapter instances capture central and legacy auth
generations, central session revision and database identity; they also bind the
credential revision on first token acquisition. Same-UID replacement or immediate
auth cancellation invalidates pending response acceptance. Seven fake-HTTP tests
pass. This preserves existing immediate cancellation rather than putting browser
sign-in behind FIFO. Audit identified remaining explicit commit/restore gates:
createShop writes a link before linkShop; branch refresh also saves; backup restore
replaces SQLite and credentials. These must be integrated together, recreating
clients after restore, not patched only at an Account-tab button. No assertion
that all lifecycle transitions are now wired.

## Cancellation preflight, still disabled

Local `web_order_projection_releases` stores an immutable scoped request before
any release network call. Pending and released states both block new claim/record
preparation and late record acknowledgements transactionally. Release retains
original request, saved projection and all economic tables. A lost response stays
pending and may retry only the same release; it never reclaims automatically.
The exact Shops `cave-restaurants-web-order-release-v1` fixture validates release status,
actor/register/branch/version, no-finalization and deferred-events-review flags.
Unknown/economic fields fail closed. The default-disabled native mapping calls
only proposed `releasePosOnlineOrder`; no route or endpoint activation.

38 focused tests passed; cancellation tests include real SQLite close/reopen,
late acknowledgement fences, unchanged fake sale/debt/stock, exact replay and
forged tombstone rejection. Focused analysis clean. UI cancellation status and
human recovery for deferred events still require integration; released is not an
automatic authorization to replay financial operations.

## Synthetic account revocation continuity

`pos_account_revocation_continuity_test.dart` adds two client-side acceptance
cases: existing central session with expired or denied admission, failed reconnect
and discarded replacement, blocked product/order uploads with no product API
calls, and unchanged local orders/products/staff/settings. Uses real client
admission parsing and vault logic with synthetic browser/HTTP responses only.
Both tests pass; focused analysis clean. This does NOT prove backend account
deletion propagation or immediate revocation during an already-valid cached lease.
