# Remaining typed entitlement enforcement map

Source audit only. No new catalog capability, paid right, issuer, key, runtime
activation or commercial policy is established by this document.

## Existing enforced source seams

- `LicenseService.prepareCreationCheck`: optional injected v2 lane. Each paid
  quantity decision verifies signed scope, clock, revision/digest and state CAS.
- `AuthService` employee create/reactivate: checks within the local SQLite
  transaction. Owner is separate; first employee remains free without I/O.
- `ProductService` create/reactivate and `CustomerService` create use that same
  prepared API. Products/customers remain unlimited local free, not a paid quota.
- Category and brand creation remain free/unlimited. Adding checks here solely
  to enforce signed finite quantities would improperly reduce the free baseline.
- Typed quantities must never be converted to legacy `localLimits` or
  `limitAllowsCreation`: their zero/null/minus-one semantics differ.

## Remaining implementation seams, not yet activated

`premiumFeatureAvailableProvider` is synchronous presentation logic. Its cached
legacy status is not a fresh v2 authorization. Do not make a one-time asynchronous
v2 boolean into a durable unlock. A future explicitly mapped feature must check
at its service action boundary, with current trusted installation context. A UI
availability hint may explain status but must not authorize the operation.

Existing identifiers such as CUSTOMER_DISPLAY, LOYALTY, DESKTOP_SYNC and
ORDER_TRACKING are legacy application identifiers, not approved Cloud catalog
keys. Customer display currently reads the provider; loyalty is checked in the
sales UI; order tracking reads legacy license state in the online-order and
WhatsApp receipt UI. The Cloud v2 `hasFeature` API is available for a reviewed
mapping, but none is inferred here. Long-running displays/sync need explicit
expiry/revocation recheck and safe-stop behavior, not an indefinite cached grant.

Legacy `CloudSyncService`, `PrintStation` and subscription display also inspect
legacy tokens. Granting a v2 feature cannot safely enable these old transports:
backend scope and authentication remain separate qualifications. Retain the
independent-product boundary. Local restaurant tables/kitchen workflows must
remain offline core; remote order polling/printing is a distinct network lane.

POS disables restaurant functionality and legacy Shops integration by default.
Restaurants explicitly includes TABLE_ORDERING as local core. Neither boundary
may be overridden merely because a signed payload contains a similarly named key.

## Explicit decisions/dependencies before further runtime wiring

1. Product-specific paid feature mapping and free baseline, including whether
   customer display and loyalty are free or paid. Existing labels are not proof
   of the new commercial policy.
2. Additional employee quantity semantics: v2 currently compares total active
   non-owner employees against a finite allowance; do not reinterpret as extra
   seats or map catalog employees/staffSeats to cashiers without an agreed schema.
3. Long-running paid operation expiry/revocation policy. Preserve existing data,
   completed sales, local printing and free offline operation on denial.
4. Verified settlement and signed issuance contract, trusted issuer key rotation,
   maximum lease/grace policy, device binding/custody and trusted state provisioning.
5. Durable clock high-water across restart/reinstall/restore is still unqualified.
   The current instance-sticky floor is not a production anti-rollback store.
6. Native registration, server mounting, OS-level offline install/restart/sale and
   full final integration acceptance remain separate, unexecuted qualification.

No payment is inferred from pending enrollment, no fake-active state grants paid
features, and no unsigned catalog/status fields are combined with signed rights.
