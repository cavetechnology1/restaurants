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
