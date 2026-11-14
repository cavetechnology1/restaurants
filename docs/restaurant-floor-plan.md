# Local restaurant tables and floor plan

Cave Restaurants provides local table ordering without a Shops license or connection. This capability does not unlock unrelated premium features or define future SaaS pricing.

## Flow
1. Open Tables. On first use, enter a table range or name using the existing local table setup.
2. Tap a table to open its existing till/bill. Existing checkout, tax, stock and payment accounting remain the only sales path.
3. Owners and managers with the existing shop-settings permission can use Edit layout to move tables to match the dining room. Save commits only local layout preferences; Cancel discards layout edits.
4. An occupied table displays its open-bill information. Tables removed from the configured list remain available while a bill is open.
5. Layout changes do not rename tables, transfer bills, create sales, or change stock.

## Storage
Versioned layout JSON is stored under restaurant_floor_plan_v1 in the local preferences database. Coordinates are normalized and bounded. Unrecognized saved table positions are retained so reopening a table does not lose its placement.

## Limits
This is a single-device local floor plan, not multi-register coordination or reservations. No waiter assignments, course sequencing, ingredient recipes, automatic cloud sync, or remote printer guarantees are introduced. Restaurant release qualification and asset-license review remain outstanding.

## Waiter workflow safety
Table bills are local drafts, not sales. Changes are serialized per table. Returning to Tables waits for persistence and retains the cart when saving fails. Loading a different table must finish before editing its bill.

Full or partial payment uses the existing order transaction. Persisted bill contents must match the expected snapshot, and paid plus remaining lines must conserve its quantities, prices, discounts and notes. The order, tenders, stock changes and table closure/remainder update commit together or roll back together. A stale or missing table bill must be reloaded and reviewed rather than charged again.

Kitchen tickets are separate from payment accounting. A failed print is not marked sent; physical printer delivery remains subject to printer acknowledgement and operator review. No claim of distributed/multi-register synchronization is made.

Validation for waiter-safety increment: 45 combined fake-data regression tests passed, including SQLite transaction rollback/concurrency, split/session persistence through route replacement, layout/Arabic coverage and ordinary tender regressions. Static analysis reports no errors or warnings (four inherited style notices). Route tests use the real shared providers with a lightweight navigation harness, not full POS end-to-end automation. Full-app manual smoke tests and native builds remain release gates.

## Current-bill service states

The floor plan now separates open-bill occupancy from service attention. Queued,
preparing and ready counts describe persisted kitchen tickets for the validated
current fulfillment bill ID, never all historical tickets with the same table
label. Earlier paid orders remain separate in the kitchen board. A failed status
read is shown as unknown, not as an empty or ready table.

Signed-in staff with the existing sell permission can explicitly mark or clear
waiter attention and bill requested. The UI labels these as **staff-marked**:
they do not prove that a customer called, that food was served, or that payment
was requested or received automatically. Each action records its actor, time,
bill ID and immutable operation key in a local append-only audit. Expected bill
and signal revisions reject stale sheets; retries retain the same operation.
If a save response is uncertain, refresh or retry rather than assuming failure.

These actions require an established current fulfillment session from the
existing cashier table-order workflow. An open legacy or not-yet-synchronized
cart without that identity still shows its open-bill information but cannot be
marked implicitly. Closing or reusing a table does not delete historical marks
or carry them onto its next bill. No stock, money, payment, printer output,
customer-call integration or waiter assignment is changed by service marks.

Focused qualification uses fake SQLite and widget tests for replay, stale and
reused sessions, role/session changes, read-only status lookup, immutable audit,
Arabic large text and nonmutation. This does not qualify a customer call system,
multiple registers or physical hardware.

## Actual-screen acceptance, 2026-11-14

Four isolated real `TablesScreen` widget cases pass on the host and in the
separately named/signed macOS QA application at source
`f7bc4ac0a6e39c05431a32be5ac30acf53878f5a`. These activate hit-testable controls
for staff waiter/bill marks and clearing, refresh actual queued/preparing/ready
states, reject a stale dialog after table reuse, redact a replacement session,
and exercise Arabic at 360 logical pixels and 2x text. Each fixture checks
unchanged economic records and zero HTTP/printer calls. The application database
is redirected to a newly owned disposable fixture before initialization; product
startup and real customer storage are not used. Fixtures are retained as evidence.

The native framework reported all four cases plus teardown passing. Bundle
manifest SHA-256:
`a68cf7fee88f1066b60b186420a349abbe95c06d7f12bbe5d89f0e41f020b82c`.
The wrapper checked exact QA bundle identity, strict deep signature, source and
bundle integrity, disk reserve and the exact owned process before cleanup.
Evidence is retained locally under `restaurants-native-floor-only-20261114`.
Initial multi-window plugin and SQLite test-factory warnings remain; this is not
a warning-free log claim. This verifies isolated packaged UI behavior, not
physical touch input, real printer output, multi-register coordination, process
kill/restart of table signals or the entire product's release readiness.

## Table-and-floor visual refresh (2026-11-14)

The actual floor-plan widget now draws top-down tabletops and decorative chair
shapes on a subtle floor grid, with non-color state icons and a localized legend.
Chairs illustrate furniture only; they do not assert a configured seat capacity.
Existing normalized physical coordinates, table identities, bill opening and
staff service-review actions are retained. RTL changes text direction, not the
physical room layout. A narrow viewport scrolls the room horizontally.

Edit drags use a dedicated draggable to avoid competing with room scrolling.
Save single-flight and role revocation guards remain; larger text expands the
furniture and detail footprint. Keyboard Enter/Space, separate service actions,
full semantic status, dark-theme/RTL positioning and original drag/cancel/save
regressions were tested. An independent five-file suite passed 26 tests; the
implementation's overlapping suite passed 27 including dialog tests. Focused
analysis passed. These are host widget/fake-local-data checks, not physical
hardware or packaged-native qualification. No schema or payment changes.
