# Ingredients: integration contract and release gate

## Current scope
Automatic ingredient sale consumption remains disabled in normal app use. Owner/manager manual inventory and recipe management is available locally. A test-only opt-in OrderService constructor now qualifies atomic sale consumption with fake local data. Normal checkout does not consume ingredients, change its existing product-stock behavior, alter costs/prices/tax, or automatically restock returns. No production/customer data is initialized. Existing checkout and accounting remain authoritative.

## Units
Mass, volume and count are separate dimensions. Supported deterministic conversions are grams/kilograms, millilitres/litres and count. No implicit cup/spoon, density, package or yield conversion is allowed. Quantities must be finite, positive where required, precisely representable at the documented fixed precision, and within integer bounds. Unsupported units and excessive precision must fail rather than silently round.

## Recipe history
Recipes reference local products and ingredient identifiers. A version is immutable once recorded; later edits create another version. A future consumption event must record which version and ingredient quantities it used. Changing the current recipe must never rewrite past consumption.

## Before enabling sale consumption
1. Explicitly choose recipe applicability and whether stock of a prepared product is tracked separately from raw ingredients. Avoid deducting equivalent stock twice.
2. Compute the recipe/version snapshot and ingredient deltas inside the existing local sale transaction. Sale, product-stock policy, ingredient movements and order/table state must commit or roll back together.
3. Use unique operation keys tied to the originating sale/line. Retrying the same operation returns its original result; changing payload under the same key is an error.
4. Decide and document insufficient-stock policy before activation. Do not silently assume negative stock is allowed or invent substitutes.
5. Qualify fractional quantities, multiple lines using one ingredient, simultaneous sales, cancellation, split bills and restart/retry scenarios using fake data.

## Returns and waste
A refund/payment reversal does not imply that food returned to usable stock. Restocking must be explicit, with a physical quantity and an auditable reference. A future reversal uses original consumption quantities, not the latest recipe; total reversals must never exceed original consumption. Waste is a separately recorded decrease, not an automatic second deduction for an already consumed sale. No money movement is created by this foundation.

## Remaining release work
Chef-specific permission policy, automatic recipe applicability, receiving/purchasing workflow, and full end-to-end sale qualification are still required. The current manual inventory screen uses existing owner/manager catalog permissions; kitchen, waiter and cashier roles gain no new access. Do not describe ingredient consumption as active until those gates are completed.

## Implemented foundation API
The local foundation stores integer millionths of its base unit, bounded to ±9,000,000,000,000,000 micro-units. Recipe amounts are per one local product unit. Recipe creation seals the version and its lines in one transaction; history updates/deletions and later line insertion are rejected.

Manual ledger reasons are opening balance, adjustment and waste. Balances cannot become negative or exceed the exact-integer bound. A correction can reverse one historical opening/adjustment entry exactly once; a positive correction requires explicit restock approval. Reversals use the original quantity, cannot reverse another reversal, and cannot restock waste. There is deliberately no executable sale-return API yet.

The foundation APIs require an explicitly supplied local database. The dormant sale adapter is reachable only through the explicitly named qualification constructor; no app startup or UI enables automatic consumption. The manual inventory screen invokes only foundation operations. `automaticConsumptionEnabled` remains false. An eventual chef UI must enforce permissions and collect explicit quantities/reasons rather than treating this low-level service as an approval system.

## Dormant sale qualification
`OrderService.forIngredientQualification()` accepts an explicit product-to-recipe-version map and a stable request key. Ordinary `OrderService()` rejects these parameters. The app capability remains false, and there is no UI activation.

Only fully paid/completed sales with finished-product stock tracking OFF and an explicit sealed recipe for EVERY sale product are qualified. Partial recipe maps reject; mixed recipe/non-recipe sales need a separate explicit policy before activation. Due orders and mixed finished/raw stock are rejected rather than inventing economic behavior. Insufficient ingredient stock rejects the entire sale. Finished-stock policy is rechecked inside the sale transaction before new writes; a concurrent OFF-to-ON change rejects rather than proceeding under stale policy. An already committed exact retry returns its original receipt without new stock movement. Existing ordinary sale semantics remain unchanged.

Recipe quantities and sold quantities use exact integer millionths with BigInt multiplication and exact divisibility. Consumption snapshots record the actual inserted order-item ID, sealed recipe version, ingredient/base unit and quantities. Sale, tender, consumption, request receipt and table settlement commit in one SQLite transaction; failure rolls all back. Identical request replay returns the original order; changed payload rejects. Order-level sealed manifests reject partial replay or appended consumption.

No automatic ingredient restoration is wired to refunds, returns, canceled orders or waste. A future explicit return adjustment must reference original consumption and enforce quantity caps. Cancellation before sale commit causes no deduction. No external payment or live provider is invoked by qualification tests.

Remaining activation gates include chef permissions/UI, explicit recipe applicability, due-payment policy, branch/register behavior, native restart and full cashier/split/waiter UI qualification. Local unit/integration tests alone do not authorize release activation.

Validation for this dormant increment: 64 combined fake-data tests passed across floor plan, table sessions/queues/settlement/tabs, tenders, ingredient foundation, consumption and actual OrderService integration. The ten OrderService tests include concurrent same-request replay, changed cost/name and recipe rejection, insufficient-stock rollback, table-conflict rollback, default-off rejection and ordinary-path behavior preservation. Static analysis reports no errors or warnings and four inherited style notices. This does not qualify live activation.

## Manual inventory UI
Owners and managers can create ingredient identities, view exact balances, record explicit opening/adjustment/waste movements and save immutable per-product recipe versions. Quantities retain all six supported decimal places. Manual movements require a reason/reference and record the operator identity. This is a local UI role boundary, not protection against someone directly editing the database. No automatic sales, refunds, return restocking or financial purchasing is enabled.

Manual UI verification: 80 combined fake-data tests pass, including seven widget/SQLite adapter cases. Coverage includes unauthorized access, cancellation, repeated in-flight submission, changed user, stable retry identity, persisted exact balances/recipes/history, and all three dialogs at 360px width with Arabic 2× text. Independent review approved the manual UI scope. Static analysis has no errors/warnings and four inherited style notices. Native desktop smoke testing and automatic-consumption activation remain outstanding.

## Cashier bridge gate
The current cashier screen still calls the ordinary disabled service. Backend SQLite qualification is not proof of cashier UI completion. Before activation, a checkout attempt must durably freeze its request key, exact cart/economic payload, selected sealed recipe versions and expected/remainder table snapshots before committing. Restart must resume that same attempt or reconcile its committed receipt, never issue a new key or select a newer recipe silently. Paid/partial split UI, dismissal, interrupted commit and receipt navigation must be exercised with that bridge.

Additional dormant qualification: 86 combined fake-data tests pass, including 16 actual OrderService integration cases. Full table settlement and sequential partial split settlement preserve expected balances and table state; disk SQLite close/reopen keeps request replay and historical recipe snapshots stable. Incomplete/wrong-product recipe maps, insufficient partial stock and a deterministic stock-policy OFF→ON race reject without sale effects. Independent review approved these backend guards. SQLite close/reopen is not a native process-crash or cashier UI test, so activation remains disabled.

## Dormant durable checkout coordinator
A qualification-only coordinator now freezes the complete typed checkout payload into a local immutable pending attempt before calling OrderService. The scope is one local register across all users/tables, so switching users cannot replace an unresolved attempt. Snapshot fields include product name/cost, quantities/prices/discounts/notes, tenders, actor/customer, table full/remainder, explicit sealed recipes and base-currency precision. Inputs are validated before prepare; unsupported quantity precision, wrong recipes, malformed tender totals and guest dues are rejected without taking the slot.

The bridge accepts base-currency amounts only. A new commit rejects monetary-context drift inside its transaction. A committed-but-unacknowledged attempt reconciles its exact original receipt manifest without using changed current currency settings. Receipt acknowledgement verifies request key, order and exact manifest. A simulated crash between commit and acknowledgement leaves the original key pending for retry; it never invents another key. Failed unresolved attempts cannot be deleted or replaced automatically.

This is NOT yet wired into the cashier UI. A deliberate safe review/terminal disposition for genuine failed attempts, recipe-selection/recovery screens, cashier split lifecycle and native-process interruption tests remain activation gates. No automatic return restocking or live services are involved. SQLite reopen tests are not a claim of native process-crash coverage.

Durable coordinator verification: 101 combined fake-data tests passed, including four attempt-store and eleven coordinator cases. Coverage includes concurrent retry, commit-before-ack interruption, SQLite close/reopen, original recipe/cost snapshots, actor changes, currency/precision drift, malformed input preflight and tender consistency. Independent review approved only the dormant scaffolding. Analyzer reports no errors/warnings and four inherited style notices.

## Dormant recipe selection and recovery UI
Standalone Flutter widgets now let an authorized cashier explicitly choose a sealed recipe version for every product and inspect its ingredient quantities. No latest version is silently selected. Cancel produces no selection or durable checkout. A concrete local adapter can freeze that selected map into the unchanged draft and hand it to the qualification coordinator.

The recovery panel shows the original actor/table, amount/currency and item snapshot only to the originating authorized actor. Retry/reconcile is bound to the exact request key displayed: a stale panel cannot execute a newer attempt. The panel never discards, edits or regenerates unresolved requests. Its default provider is disabled, and there is no normal cashier route/navigation wiring.

Verification: 112 combined fake-data tests pass, including eight Flutter widget tests and three concrete SQLite adapter tests. Tests cover complete explicit selection, cancellation, repeated submit, failed retry, recipe-load retry, actor changes, stale two-attempt rejection, and Arabic 360px/2× scaling. Independent review approved only this dormant UI scope. Native/full cashier integration and safe terminal disposition remain unfinished; automatic consumption stays OFF.

## Explicit uncommitted terminal recovery
The dormant recovery panel now offers a separate review action with a required reason and an explicit Keep pending alternative. It clearly states that releasing a request does not refund money or restore stock; uncertain payment must stay pending for review. The original actor can release only the exact displayed request.

The attempt remains permanently recorded with immutable payload/key and actor/reason/time. A local transaction refuses release if any request-to-order mapping exists, even a dangling mapping, or if an order is attached. An abandonment tombstone permanently prevents that key from executing. The pending slot is freed only by this guarded terminal transition. Sale versus abandonment serializes on the same SQLite transaction boundary: sale-first forbids abandonment; abandonment-first forbids sale. No history deletion, financial reversal or restocking occurs. Full cashier/native integration remains gated and OFF.

Terminal recovery verification: 120 combined fake-data tests pass, including legacy schema migration, both serialized race orderings, actual OrderService sale/abandon race, reopen/permanent old-key rejection, immutable audited retries, dangling receipt refusal, and UI Keep pending/confirmed reason flows. Independent review passed for this default-off increment; analysis reports no errors/warnings and four inherited style notices.

## Default-off cashier integration (qualification only)
The actual `PosScreen` now has an explicit false-by-default ingredient gate. No setting or entitlement activates it. With test overrides only, startup and foreground-resume check the original durable request before table entry, autosave, cart-empty checks, or tender collection. An unresolved request blocks the cashier and offers original-key recovery rather than a second payment.

New qualification checkout requires explicit recipes for every product, frozen precision/table snapshots before recipe/tender interaction, and durable prepare/resume inside the existing table queue. Recovery uses the shared checkout lease and invalidates the original table's queued-save generation. It does not run printing, loyalty updates, discount-use writes or other normal post-sale effects. Table recovery reloads authoritative local contents; unrelated carts are not automatically discarded. An untabled recovered receipt leaves an in-session review lock; clearing the current unsaved cart requires a separate explicit confirmation, with a Keep for review alternative.

Qualification evidence: four bridge tests cover the disabled default, shared lease, ambiguous-failure generation invalidation and untabled review. Eight actual `PosScreen` widget tests cover empty-cart recovery, remount without automatic execution, actor isolation, foreground rechecks, preservation of newer cart/Keep for review, prevention of stale table writes while pending, serialized recovery refresh, and successful fresh table entry after stale actor loads are discarded. A concrete SQLite adapter test also verifies that the committed observer records an outcome before a subsequent actor-change rejection, without duplicating the sale. These use fake SQLite and adapters, not native customer payment devices. Existing component/coordinator tests also remain applicable.

**Not yet qualified for activation:** final receipt acknowledgement and the subsequent in-memory review observer are not a single durable UI-state transaction. Native process death in that final acknowledgement-to-observer interval has not been tested or proven safe for cashier continuation. The review provider protects route replacement within a live process, not a native restart. End-to-end fresh tender selection/payment and all native suspend/crash windows still require qualification. Automatic consumption remains OFF; this increment is not a release-readiness claim.

Current qualification UI additionally rejects Whish/card/due methods before presenting tender; only the local cash workflow is in scope. A shared in-session uncertainty lock is set before durable preparation after cash tender. If preparation fails before a durable request exists, the cashier remains blocked for manual payment review rather than inviting another collection. This case has no automatic refund or discard path and remains an activation blocker. The table recovery refresh holds the shared checkout lease, is single-flight, and rechecks request key, original cart identity and queue generation; session/lifecycle changes invalidate pending table loads.

Final dormant-cashier verification: 133 combined fake-data tests pass. Independent review approved this default-off increment after fixing overlapping recovery refreshes and stale table-load ownership. Static analysis reports no errors or warnings, with four inherited style notices in unrelated sync tests. No native build, deployment, customer-data change, real payment, or automatic return restock was performed.
