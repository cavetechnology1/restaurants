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
