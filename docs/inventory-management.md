# Inventory controls and sale returns

Open **Products → Inventory** for tracking status, guided physical counts,
movement history and sync review. English and Arabic use the existing app
localization and role model.

## Authority and counts

For a standalone catalog, an active owner or manager can explicitly enable or
disable stock tracking. Enabling requires confirmation that opening quantities
have been reviewed. Nothing enables tracking automatically. For a linked shop,
the tracking setting remains authoritative on web/mobile; POS shows the setting
and can refresh it. Catalogs retaining cloud product identities cannot silently
become independently managed local stock.

Existing product quantities are changed through guided counts, with a required
reason. CSV imports still use the normal catalog update path and identify the
importing actor. A linked physical count uses the existing canonical stock-count
operation and its observed quantity precondition. Network retries retain the
same operation. An explicit recount obtains a fresh observation, checks for
pending sales/receipts and actor/shop/branch changes, then atomically preserves
the old intent as superseded and creates a new one. It does not force an old
conflict through or reinterpret an operation for another shop/account.

## Movement history

Schema 27 adds an append-only local ledger. SQLite triggers capture every local
stock insertion/change, including system reconciliation. Sale, receipt, guided
count and return services add their source reference, reason and actor snapshot
inside the same transaction. A failed transaction leaves neither a quantity
change nor a phantom movement. Repeated purchase receipt acknowledgement does
not receive stock twice. Receiving also invalidates the product cache.

Existing products get a **history starting balance**, without changing their
quantities or inventing historical actors/events. History can be paged beyond
the latest 100 entries. A cloud pull is labelled system reconciliation: it is
an aggregate observation, not a reconstructed remote sale or receipt. This is
a device-local audit, not a shared cross-device stock-movement API.

## Local returns and manual refund credits

An active owner can open **Orders → Returns and refunds** on an original local,
fully paid sale. Select partial or full quantities, choose restocking per item,
enter a reason, preview the credit and confirm its manual payment method.
Restocking defaults off and requires an existing product and stock tracking on
the original sale. A non-restocked return records a zero-stock-change event.

The credit allocates the original discounts, tax and service charge in currency
minor units. Cumulative partial credits cannot exceed sold quantities or the
original amount. A stable operation ID and request fingerprint make a repeated
request idempotent; conflicting reuse is rejected. Credits, item records, actor
audit and stock changes commit atomically. Original sales and returned sale
items remain immutable. No payment-provider refund is executed.

Analytics, accounting/CSV credit lines, profit and the recording owner's cash
drawer include these credits at the return's date. Restocked costs reverse;
the cost of goods not returned to sellable stock remains a loss. Original
receipt reprints remain the original sale.

## Linked returns (schema 28)

The `idempotent-order-returns-v1` protocol adds online owner-authorized previews,
manual credit recording, bounded ledger reads and pending-request resolution.
POS never patches order money or product stock directly for a linked return.
Original item array positions identify lines, including repeated SKUs at different
prices. The server allocates original currency/discount/tax/service/delivery
snapshots, bounds cumulative quantities and amounts, and commits the operation
receipt, credit ledger, customer/analytics adjustments and optional stock revision
in one transaction. Original financial fields and items remain unchanged.

POS writes the frozen request before delivery. A lost acknowledgement remains
pending: do not pay a second refund or add stock again. Verified credits import
once. Product quantities come from a current canonical pull, never by adding a
saved receipt's restock delta or overwriting stock with its historical after-value.
The local movement history records the canonical reference; the following stock
pull remains an aggregate system reconciliation. Other tills' credits import using
contiguous ledger sequences only when a fresh order snapshot announces a newer
return version. Foreign-till credits are not attributed to this till's cash drawer.
Imported original lines and delivery fees also feed profit/product reports, avoiding negative-only
credit totals for cloud receipts.

A fresh authenticated capacity response must advertise the protocol before sync
can migrate existing local credits. Migration uploads original sales first and
then sends credits chronologically, preserving every original local header/item
and its historical timestamp/actor. Historical stock effects are not added locally
again. Original/current actor IDs are both retained: cloud authorization uses the
current owner, while the immutable local note retains its recording actor.
Missing original identity, incompatible money or missing stock-deduction proof
stays visible as a reconciliation conflict. Local history is never dropped to
make sync appear successful. Product pulls and physical counts preserve/wait
for unresolved local restocks.

New server checkout receipts record stock mode and actual per-line deduction.
Older receipts without that proof support explicit **no restock** credits;
ambiguous restocking, loyalty-ledger sales, closed/deleted/archived sales and
changed base currencies require review. Linked previews require connectivity;
a new offline preview is not fabricated. A request already saved from a verified
preview survives offline/restart and is retried with its original operation ID.

**Inventory → Sync review → Resolve** asks for confirmation. The server either
returns an already-committed credit, or atomically tombstones an uncommitted
request so a delayed retry cannot commit it later. The frozen request and audit
record remain. Already-applied legacy local credits cannot be cancelled this way;
their financial history requires reconciliation rather than silent deletion.

Schema 28 preserves delivery fees separately on originals and credits. Old imported
receipts recover that fee from their frozen cloud snapshot. A full return therefore
conserves sale, tax, service, delivery and profit totals without changing sold-item
quantities. Shipment cancellation after a credit does not erase the paid original
from financial reports.

**Rollout boundary:** backend source is implemented, but this does not deploy or
enable production returns. `appConfig/posReturns` defaults to disabled/missing.
Follow the Shops `docs/pos-return-protocol.md` approval and compatibility steps.
Account sign-in and license-only linking retain their normal behavior.

## Sync review

The inventory view distinguishes pending operations, failed retryable attempts
and conflicts requiring review. Safe retry sends existing saved operations.
Purchase errors are device-local metadata; they are not added to server receipt
payloads. Recount does not erase the old intent's quantity or precondition.

## Validation and future repair integration

Focused checks live in `inventory_ledger_test.dart`,
`inventory_reconciliation_test.dart`, `inventory_ui_test.dart` and
`sale_returns_test.dart` and `linked_sale_returns_test.dart`, alongside existing receipt/count replay, offline,
backup, archive and financial tests. Tests use temporary fixtures and mocked
cloud responses. Run the full suite, analysis and target-platform builds before
release. Native Windows/Linux validation requires those hosts.

Repair software has no integration in this change. A future contract needs
canonical job/product/shop/branch identities, authenticated actors, immutable
quantity and cost snapshots, idempotent operations, reservation/consumption/
return semantics and server-side authorization. Direct SQLite adjustments or
the local audit ledger are not a shared inventory write contract.
