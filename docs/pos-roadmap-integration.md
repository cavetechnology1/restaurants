# POS roadmap integration, 13 November 2026

Work-in-progress feature branch, not a release/readiness declaration.
The beta identity candidate is separate and must be reconciled before builds.

## Data ownership and offline operation

Each register keeps its own local database and durable pending operations.
Do not point multiple computers at a shared SQLite file or backup directory.
A network switch alone is not a synchronization service. Local checkout must not
wait for a cloud round trip. Keep stable installation/register, branch, sale and
operation IDs; retries replay the original operation, not a newly generated sale.

Free local product/customer catalogs require neither account nor linked shop.
Optional Cave Accounts sign-in supplies identity; Shops supplies shop membership
and shop-scoped permissions. Linking is not authorization to upload every local
record or overwrite a remote catalog. Existing cloud plan quotas still apply.

## Implementation status

- Free local catalog and corrected EN/AR capacity UI: implemented and tested.
- Register identity: atomic UUID first creation, legacy identity preserved on
  upgrade, separate register name from branch name. This does not create central
  cash sessions or implement a LAN server. A database copied onto another till
  still needs a deliberate new-device registration/restore flow; do not clone
  databases as a multi-register setup method.
- Branch selection and sale branch snapshots already exist. Review switching
  safety, pending movements, inactive/missing branches, shop changes and stock
  refresh failure before claiming complete multi-branch support. No invented
  default remote branch ID: unbranched/global stock stays distinct from a real
  branch, and branch-stock mode requires an actual permitted branch.
- Partner renewals: signed client/domain foundation implemented and tested; no
  live UI, persistent redemption adapter, endpoint, pricing or paid gates enabled.
  Customer system reference does not require a customer Cave Account.
- Web order conversion: durable local staging/conflict detection implemented.
  QR import rejects missing/invalid lines before writes and prevents overlapping
  clicks. Global claim and stock handoff still need coordinated Shops backend
  implementation; the staging API deliberately cannot finalize a conversion.

## Controlled catalog synchronization contract

Products, categories, brands, customers and currencies need explicit fetch/push
preview and user-selected source authority per resource before manual mode is
exposed. A switch must cover eager service writes, scheduled sweeps and full sync,
not merely hide a timer or rename a button. Never blindly replace a catalog over
pending edits. Currency changes must not reinterpret historical sale values.
Preview specifies scope, create/update/conflict counts, stable IDs and revision;
commit rechecks that revision and fails closed if changed. Manual metadata
updates and automatic transactional movement delivery are separate concerns.

## Online order to POS sale contract

Keep the original web order, its source and audit history. Do not move it out of
its collection, mark it cancelled simply to import it, or subtract stock twice.
A linked POS sale records source shop/order ID, stable conversion ID and the
server acknowledgement. Two registers must not finalize the same online order.

Before enablement, a shop-authorized server endpoint must atomically claim the
source order, bind conversion ID to register/branch and expected source revision,
and preserve the original economic ledger. The coordinated v1 protocol now
uses a non-economic projection because the web order already owns stock, revenue
and debt; all three economic actions are `none`. It must never route through
ordinary POS checkout. Retry returns the same receipt. See
[projection protocol](web-order-projection-protocol.md). Conflict, missing product, changed totals or invalid scope
requires review, never silent partial checkout. Financial totals are recomputed
and validated server-side using the source currency precision.

Offline staging may be durable, but cannot guarantee a globally exclusive claim.
Do not show a staged order as globally converted/paid/fulfilled. Ordinary local
sales can continue offline; uploaded movements reconcile later. Global stock
overselling cannot be eliminated while independent offline registers sell from
the same balance without a prior stock allocation or online reservation policy.

## Partner and release boundaries

Monthly/yearly renewal requests require authorized partner issuance and signed,
installation-scoped backend verification. No raw pasted code grants features.
Renewal retry cannot charge twice or extend duration twice. Expiry never destroys
local history or blocks free checkout/backup. Customer display, restaurant and
advanced branches are possible commercial modules, not newly chosen paid gates.
Prices, paid module packaging, grace and device-transfer policy remain unset.

Required integration acceptance: synthetic two-register race/replay, interrupted
conversion/reconnect, branch switch and pending-stock preservation, restore into
same/new register, historical totals, partner expiry/replay/device mismatch,
optional account cancellation and final identity candidate checks. No live
customer data, real refunds, charges or production writes are test prerequisites.

## Current branch verification

Combined focused suite: 120 tests passed across 13 test files after integration.
New foundation files and touched restaurant UI: static analysis clean. This
includes prior free-offline policy/UI/backup regression coverage; it is not a
full app suite or native build. Production and customer records untouched.
