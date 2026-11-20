# Local restaurant tables and floor plan

Cave Restaurants provides local table ordering without a Shops license or connection. This capability does not unlock unrelated premium features or define future SaaS pricing.

## Current floor workflow — 2026-11-20 source

1. Create the first named table or range locally, then use **Edit floor** (pencil) to add tables at any time. Table names are permanent identities; archiving hides an unused table while preserving its name, placement and history. Archived tables remain visible in the editor and can be restored.
2. Drag the room to pan; use zoom in, zoom out and Fit room. A narrow display starts at readable scale instead of shrinking every table. In edit mode, drag moves furniture independently of camera zoom; Save/Cancel commits or discards the complete draft.
3. **Table settings** configures room/zone, capacity (0 means unknown), round/square/rectangle furniture, size and archive state. Filter by room without mirroring physical coordinates in Arabic. Chairs remain illustrations; the displayed capacity is the configured value.
4. A single tap opens the existing table till. The guest button explicitly marks available, reserved, seated or needs cleaning. **Seat and open bill** saves guest count first, then opens the existing POS workflow. A reserved or cleaning table opens guest review before starting a new bill.
5. Reservations are one current local dated staff record per table, with optional guest name/note. This is not a future booking calendar or automatic scheduling engine. Seating before ordering does not create a bill, sale, stock movement or kitchen ticket.
6. Existing open bills and current reservations/visits prevent archiving. Settle a bill before reserving, clearing or marking its table for cleaning. Mark cleaning/available explicitly after checkout; payment does not assert that a table is physically clean.

## Storage and safety

The existing `restaurant_floor_plan_v1` local preferences JSON retains its original version and coordinates, with optional bounded furniture metadata. Old coordinate-only layouts still load. Unknown saved table positions are retained. Table list and layout save together in a SQLite transaction with current stored role/session checks and a comparison against the editor's opening snapshot. A concurrent edit is refused rather than overwritten. Legacy connected table configuration cannot be silently replaced locally.

`restaurant_floor_visits_v1` is a lazy append-only local audit. Each staff action retains its immutable operation ID, actor, UTC timestamp, table, expected revision, state and guest details. Exact retries return the same result; changed-intent retries and stale sheets are rejected. The same transaction checks current stored permissions, capacity, archive state and open bills. Cold reopen retains visits; their history is not deleted when a table becomes available or archived. Staff switching redacts visit review and closes a layout editor even when the replacement staff member has the same permission.

The floor remains useful free offline, without Accounts, Cloud or a subscription. It is a **single-device** plan: no multi-register coordination, customer booking service, waiter assignment, remote printer guarantee or automatic cloud sync is implied. These changes are source/widget qualification, not a new installer, native acceptance or deployment. Earlier dated native evidence below retains its original source scope.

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

## Source qualification — 2026-11-20

The floor increment passed **81 focused cases across 12 files**, including the real table screen, existing kitchen/service signals, split settlement/session recovery and compact EN/AR checkout. New cases exercise exact uncertain visit replay through the actual dialog, stale guest and editor sheets, replacement staff before rebuild, Arabic guest/seat inputs, camera/table gesture separation, archival/history preservation and refusal to overwrite future/corrupt layout bytes. The final targeted analyzer reports no issues and `git diff --check` is clean.

The capture helper renders the production floor, guest reservation, editor and table settings with fictional records, bundled English/Arabic fonts and Light/Dark/Black themes. These are widget renders, not installed-app or provider evidence. The original accepted private beta and all earlier native checks remain bound to their earlier source. No app/profile, deployment, update feed or real operational records were changed by this source increment. Floor configuration is bounded to 200 retained table identities; archiving preserves those identities instead of recycling their historical names.
