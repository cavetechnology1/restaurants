# Online order conversion safety, 13 November 2026

This is an isolated implementation increment, not a released cross-device
order-to-sale feature. No production data, cloud functions or stock rules changed.

## Implemented

`OnlineOrderConversionStore` prepares an immutable source snapshot separately
from POS sales. Shop ID + source order ID identify a stable operation. Concurrent
and repeated calls return the same intent; a changed source requires review.
Snapshot map key ordering is canonicalized. Invalid IDs/non-JSON/nonfinite data
fail before a write. The snapshot survives database reopen. A transaction failure
leaves no half-created intent. Staging makes no network call, sale, stock change,
payment, source cancellation or deletion.

Status is deliberately only `awaiting_server_claim`; `canFinalize` is always
false. The table is created transactionally on first use, without rewriting
existing database rows or advancing the shared schema version. This component
is not yet wired to a customer conversion button or background upload.

The existing restaurant QR import now resolves the **complete** cart before
writing the bill, printing or changing remote status. Missing products reject
all lines rather than partially charging and closing the full source order.
Invalid quantities/prices and empty sources also fail before side effects.
English/Arabic warnings tell the operator nothing was added and to sync/retry.
A synchronous busy guard serializes QR imports on this screen, including clicks
before the next frame. This is not durable deduplication after restart/retry.

## Required before end-to-end conversion is enabled

1. Shops must atomically claim `(shopId, sourceOrderId)` across all registers,
   authorize the current actor/register, and return the same result for retry.
2. Bind the reviewed source version, branch, canonical currency/amounts,
   payment state and explicit stock-applied/reserved state. A changed source
   requires review. Never infer these from a local cart or stale product price.
3. Preserve the original online order. Link its conversion to exactly one sale,
   rather than moving/deleting it or using cancellation as a conversion marker.
4. Commit local sale, source link and exact-wire retry intent in one transaction.
   Preserve existing identity/stock safeguards; do not automatically enroll old
   historical rows or silently upload an unbound staged conversion.
5. Reconcile server stock/payment exactly once. Offline cash checkout remains
   possible for normal local sales, but offline global ownership cannot be
   proven. A conversion needs a prior valid reservation or explicit review mode,
   not a false guarantee against two disconnected tills selling the same order.
6. Test network loss before/after claim, lost response, process restart,
   duplicate devices, account/shop/branch switches, source edits, returns and
   existing web stock before enabling the conversion UI.

## Existing QR flow limitation

The older QR table importer still marks a source `cancelled` after adding it to
its local table bill, and does not provide a shared global conversion claim.
That legacy flow was not redefined here: simply removing cancellation without
settling web stock ownership can double-deduct stock. The complete mapping fix
prevents one concrete partial-charge bug but does not make that path a finished
order-to-sale solution. Migrate it onto the contract above before promoting it
as safe multi-register conversion. Kitchen printer failure/retry also needs a
separate print-delivery state; successful local import is not proof of printing.

## Verification

20 focused tests passed: staging concurrency/dedupe, snapshot conflicts and
immutability, shop isolation, reopen persistence, invalid input and rollback;
complete cart mapping; existing table bill and accountless/linked offline stock
regressions. No native builds, production tests or full suite performed.
