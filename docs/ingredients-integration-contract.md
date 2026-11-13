# Ingredients: integration contract and release gate

## Current scope
The first ingredient/recipe increment is a local, inactive foundation. It does not consume ingredients when a sale is entered, change product stock, alter costs/prices/tax, or automatically restock returns. No production/customer data is initialized. Existing checkout and accounting remain authoritative.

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
A chef-facing ingredient inventory/recipe UI, receiving/waste workflows, permissions, transaction integration and full end-to-end qualification are still required. Do not describe ingredient consumption as active until those gates are completed.

## Implemented foundation API
The local foundation stores integer millionths of its base unit, bounded to ±9,000,000,000,000,000 micro-units. Recipe amounts are per one local product unit. Recipe creation seals the version and its lines in one transaction; history updates/deletions and later line insertion are rejected.

Manual ledger reasons are opening balance, adjustment and waste. Balances cannot become negative or exceed the exact-integer bound. A correction can reverse one historical opening/adjustment entry exactly once; a positive correction requires explicit restock approval. Reversals use the original quantity, cannot reverse another reversal, and cannot restock waste. There is deliberately no executable sale-return API yet.

These APIs require an explicitly supplied local database and are not wired into app startup, checkout, product stock or screens. `automaticConsumptionEnabled` remains false. An eventual chef UI must enforce permissions and collect explicit quantities/reasons rather than treating this low-level service as an approval system.

Validation: 54 combined local fake-data tests passed (including nine ingredient/model/SQLite cases plus waiter, settlement, floor-plan and tender regressions). Independent review approved only this inactive foundation. Static analysis has no errors/warnings and four inherited style notices. Automatic consumption remains unqualified and disabled.
