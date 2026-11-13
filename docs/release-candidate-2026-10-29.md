# POS release candidate — 29 October 2026

Source version `1.2.1+5`, schema 26. Review branch only. Do not deploy Hosting, enable the central client, or publish
an installer until the approval and device acceptance below are complete.

The till now persists canonical shop-base amounts with a currency-precision
snapshot. New local sales cannot be relabeled by a display/tender selection.
Foreign-currency catalogue prices/costs are converted before entering the cart.
Invoice/cart/split subtotals use the same rounded-line/component policy.
New sale lines retain the original unit price, quantity and discount inputs so
their canonical rounded total can be reproduced on sync. Percentage service
quotes use exact decimal multiplication at the base currency's precision after
the rounded invoice discount; JOD 1.005 at 10% therefore records 0.101.
Amounts settle in integer minor units; true zero due no longer depends on a
floating-point comparison. POS and Shops exchange `currencyDecimalPlaces` on
new orders, and subsequent due payments use the order's snapshot. New local collection is blocked
when the known shop base differs; money already collected remains queued for
owner reconciliation, with no conversion or historical relabeling. If the linked
shop's authoritative precision has changed, first sync is rejected for
reconciliation; the saved receipt remains local with a clear EN/AR review
message instead of silently repricing history.

Schema 26 adds reconciliation snapshots, nullable receipt/branch metadata,
stable payment IDs, stock-count baselines and stock-count intent history.
Existing receipt amounts, item rows, tenders, staff and cloud IDs are retained.
The original precision/operation-ID migration remains additive. Historical
ambiguous currency labels need an owner reconciliation decision, never an
automatic financial rewrite. Back up before upgrade; an older binary must not
open a schema-26 working database. Recover with the prior binary and a suitable
pre-upgrade backup in a separate profile, retaining any newer unsynced work.

Orders import from other tills by their exact cloud ID. Two tills may display
the same invoice label while local uniqueness keys stay distinct. Imported
receipt lines use their first immutable snapshot even if a catalogue product
has since disappeared; no fake product or stock rows are created. Remote payment
history is stored separately and only the local pending operations missing from
that history are overlaid. Lost responses/restarts reuse stable IDs. Closed,
contradictory, deleted or overpaid order states stay available for review while
collection is blocked. Tombstones retain local receipts and pending money.

Catalogue acknowledgement checks the uploaded snapshot. An edit made during a
request remains pending; an interrupted create recovers its stable mapping and
requires the update path before acknowledging newer data. Every named sale,
including fully paid sales, needs its customer's own cloud mapping first.
Currency imports normalize common-USD catalogue/custom rates to the shop base;
explicit shop-relative rates take priority. Missing/invalid rates fail without
partly changing the local currency basis or historical money.

Absolute stock counts have their own immutable operation ID, original observed
quantity, actor, shop and optional branch. Existing-product metadata uploads
never write stock. Counts use the paired canonical global/branch RPCs; sales
and purchases use their own canonical operations. Unknown baselines, changed
counts/actors or an unresolved local sale quarantine the count instead of
calculating an absolute value from uncertain stock. Pending received purchases
also quarantine an absolute count. Operators must sync and resolve pending sales
and supplier receipts before taking a fresh physical count. Historical count
conflicts require owner review; an automatic dependency/watermark workflow is
outside this release. An observed untracked global quantity remains an explicit
null precondition rather than guessed zero.

New sales and new-product initial stock retain their creation branch, independent
of the branch selected later. Branch mode requires a saved selection. Older
unbound branch receipts/products remain pending for reconciliation. Offline
local POS without branch mode remains available. After successful order and supplier-receipt replay,
a final catalogue pull refreshes acknowledged canonical stock. A known-cloud SKU
update requires the remote record to exist; a deleted SKU cannot be recreated by
stale metadata. Complete catalogue reads quarantine missing products from scans
and checkout while retaining their history and pending edits.

New supplier receipts snapshot their original currency, precision, shop, actor,
inventory mode and branch. Received purchases use the paired
`idempotent-purchase-receipts-v1` capability and canonical `receivePurchase`
transaction, with the same receipt ID/body after a lost response or restart.
Exact receipt contents must match before local acknowledgement; no direct stock
transforms or receipt-conflict acknowledgement remain. Old purchases missing
currency/precision or branch ownership require review before receiving, and
mixed-currency purchasing requires an explicit future FX contract. Expiry batches
use the separate canonical `receiveStockBatch` API and persist their original
operation/body; the expiry screen exposes saved receipts for retry or review.
No stock is incremented again merely because a receipt response is retried.

Local due collection rejects invalid/nonfinite amounts, overpayment and stale
settled/closed orders atomically. Reusing one operation ID returns its original
row; conflicting reuse fails. Re-entry is blocked from checkout/due-dialog
preparation through completion. Cloud payment retries continue to use stable
local payment IDs and the actual stored amount. The first order upload carries
the same stable IDs for dues collected offline before that upload, so later
replay cannot add them again; an absent cloud order leaves its payment pending. Recording a card/Whish payment
is still an operator confirmation, not independent processor settlement.

A false/canceled native printing result follows the same receipt fallback path
as an unavailable printer. PDF fallback is a saved receipt, not proof of paper
output. Native print, kitchen print and shift-report cancellation also respect
the platform's boolean result. Local selling, staff unlock and data recovery
remain available independently of central cloud authentication.

Customer edits no longer upload local credit limits as cloud debt, and cloud
balance is no longer pulled into the local credit-limit field. Actual local due
amounts remain derived from order/payment rows. Existing ambiguous values are
not automatically rewritten; review previously synced credit limits separately.

Billing creation retries persist their request ID and original body before the
network request. An unresolved outcome blocks a changed purchase; confirmed paid
or cancelled receipts release the attempt. Cash approval requests use the canonical server RPC with a stable request ID
and immutable expected actor/amount/currency. No direct payment creation is used. Dirty entitlement
projections are never accepted as current. A projection refresh failure retains
the original request rather than creating another purchase.

New legacy sign-ins and token refreshes stage a complete token pair under a fresh
OS-vault key, verify readback, then atomically activate its nonsecret pointer and
metadata. Vault failure cannot write new plaintext tokens or activate a mixed
pair. Logout disables app credential reads before best-effort vault cleanup;
failed deletion cannot resurrect a session. Replaced/staged app keys are tracked
for cleanup, and late authentication responses cannot replace a newer owner.
Existing legacy credential rows remain unchanged by migration attempts;
a successful vault session retires ordinary plaintext fallback. Explicit
sign-out still clears its session. Backups continue to exclude legacy tokens.

## Central Accounts contract and activation gate

The compile-time `CAVE_ACCOUNTS_ENABLED` default remains **false**. No registry,
runtime environment, account flag, credential or security setting was changed.
The paired Shops review branch implements the product gateway contract:

- `POST /api/auth/cave/native-exchange`: existing client ID / PKCE code,
  verifier and redirect URI; product UID must match the Firebase lookup.
- `POST /api/auth/cave/session`: strict empty JSON body, bearer product ID
  token, `X-Cave-Request: 1`; response is
  `{ productUid, projectId, expiresAt }`, with integer UTC milliseconds.
  The UID/project must match the stored product session; expiry is bounded by
  the original one-hour admission and is not renewed by refreshing an ID token.
- `POST /api/auth/cave/logout`: same empty-body/bearer/request-marker contract;
  revokes the authenticated own product session only. Local vault deletion is
  serialized first and remains possible offline. Business data and staff stay.

Before compiling a central-enabled distribution, approve a staging/pilot client
registration for `cave-restaurants-desktop` targeting Firebase **cave-shops**, its bounded
loopback callback `/cave/callback`, appropriate product admission policy and the
gateway's allowed native-client configuration. For an existing linked profile, migration validates the old product UID through
Firebase lookup (optionally using an existing refresh token only in memory),
requires exact equality with the candidate's validated UID, checks the product
lease and the same linked shop's owner/admin membership, then commits the
binding atomically. Email is never ownership proof. Offline, missing/revoked
proof, a changed shop/UID, denied lease or vault failure preserves local work
and requires recovery review. Cancellation is fenced across the binding commit.

The current live registry/client
state was not changed. Deploy and verify the paired server/rules contract first.
Test wrong project/UID, denied/expired/revoked lease, account/shop switching with
pending work, browser return/cancel/retry and OS-vault restart behavior on signed
macOS and Windows builds. No live-account acceptance was performed here.

## Paired connected-service rollout

Before connected acceptance, stage the matching Shops functions and rules bundle
with `createCapacityOrder` canonical bookkeeping, `recordOrderPayment` stable-ID
conflict handling, `setProductStockCount`, `setBranchStockCount`,
`receivePurchase`, `receiveStockBatch`, and idempotent cash/Whish/add-on/free
billing. `getShopCapacity` must advertise `idempotent-billing-v1` and
`idempotent-purchase-receipts-v1` before these maintained purchase paths run.
Older backends fail before creating a new purchase. Coordinate installed writer
upgrades before stricter rules activate; this review branch changes neither the
live backend nor installed clients. Reconcile old queued purchases with missing
currency/branch snapshots, stock counts overlapping pending movements, and
historical dues after a base-currency change before connected use. Retain the
original receipt and operation identity during recovery.

## Distribution and owner acceptance

Existing website feed/installers remain unchanged; a source version bump is not
permission to publish or replace a working installer's URL. Use separate
versioned installer names and retain the previous download and recovery path.

1. Run analysis, the full synthetic test suite and supported-platform release
   builds from the locked dependencies. macOS on this host may need the process-
   local `RUBYOPT=-rlogger` preload for its existing CocoaPods installation.
2. The owner supplies existing approved Developer ID/notary configuration or
   their Windows signing process separately. This change does not obtain or
   install certificates/credentials. macOS release compilation alone can produce
   an ad hoc signature and must not be represented as distribution signing.
3. On the signed/notarized Mac candidate, run
   `tool/check-macos-distribution.sh 'Cave Restaurants.app' candidate.dmg`.
   The release builder currently staples the DMG; if the app itself is shipped
   separately, staple and validate that app as part of the owner signing process.
   On Windows, run `tool/check-windows-distribution.ps1 -Installer candidate.exe`.
   Record publisher, timestamp and SHA-256. These scripts are read-only gates;
   a failure must not be bypassed with an unsigned stable upload.
4. On dedicated Apple Silicon/Intel Mac and actual supported Windows profiles,
   install/upgrade an old synthetic profile and compare staff IDs, products,
   debts, stock, media and pending work. Test first launch, restart, reboot,
   offline unlock/selling and protected vault denial. No Windows-ready claim
   follows from a successful Mac build.
5. Verify USD 0.10 × 3 paid as 0.30, USD/LBP conversion and mixed tender/change,
   JOD three-decimal partial/final payments, weighted quantities, discount/tax,
   a stale due dialog, rapid button/keyboard submission and lost cloud response.
   Require one intended operation, correct stock and zero phantom debts.
6. With the actual approved printer/scanner and customer display devices, test
   EN/AR long/mixed-script receipts, QR/logo, paper widths, cancel/disconnect/
   out-of-paper, saved fallback and reprint without another sale; barcode/scale
   focus/repeated scan; display pairing, disconnect/reconnect and intended fields.
   No real printer, drawer or customer device was exercised in these tests.
7. Restore full ZIP and DB-only backups into disposable profiles. Compare amounts,
   debt/tenders, stock, media and pending owner binding. Test corrupt/future-schema
   rejection, full/unavailable drive and interrupted restore recovery. Define
   the supported return/refund policy; reporting a refunded status is not a
   completed money/stock reversal workflow.
8. Only after acceptance, approve versioned installer staging and Hosting/feed
   publication separately. Marketing readiness remains gated by these results.

## Local verification

- Final `flutter analyze --no-pub`: no issues.
- Final `flutter test --no-pub --reporter expanded`: **1,038 passed**, one existing
  help-article fixture skip requiring the historical sibling repository path.
  The suite includes EN/AR desktop screens, disposable two-till databases,
  reconciliation, backups, vault/auth races, exact money, billing and stock
  receipt retries. No `test_live` tests were run.
- Focused billing: 71 passed; expiry: 13 passed. Initial external reproductions
  caught two-till/catalogue issues, prelink stock loss, weak billing receipt
  acknowledgement and JOD precision loss. The final regressions pass. The first
  broad run also caught expiry network-loss classification; the corrected source
  passed the complete rerun above.
- `RUBYOPT=-rlogger COCOAPODS_DISABLE_STATS=true flutter build macos --release
  --no-pub`: built a 74.4 MB universal x86_64/arm64 app, version `1.2.1`, build `5`,
  identifier `technology.cave.restaurants`. Dart dependencies and native lockfiles remain
  unchanged by this pass.
- `codesign -dv --verbose=2` reports **ad hoc**, with no TeamIdentifier. This is
  compilation evidence, not distribution signing/notarization. No Windows build,
  actual OS-vault restart, real-account, printer, scanner, cash drawer or customer
  display acceptance is claimed. Those gates remain above.
