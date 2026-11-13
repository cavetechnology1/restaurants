# Free-offline core preview (13 November 2026)

Isolated future-feature branch `feature/pos-free-offline-core`, based on 6756a8e.
Not a release candidate or deployed build. The separate identity guard worktree
contains uncommitted changes; do not replace it with this branch.

## Implemented scope

- Local products and customers have no count cap even with no Cave account,
  no shop link, no cached registration and no internet.
- The registration upsell already hides when local catalog capacity is unlimited.
- Account screen labels now describe local catalog capacity instead of implying
  that unlimited capacity proves account registration. English/Arabic Free plan
  text states that cloud connection is optional.
- Preserve the existing one-cashier guest / three-cashier registered allowances
  and signed paid employee allowances. Their commercial redesign is not decided.
- No database migration, token deletion, shop remapping or production changes.
- Existing receipt and shift PDF footer already includes Cave Restaurants and its website;
  this patch does not change printing or invent a paid branding removal option.

## Before integration or distribution

Reconcile with the final Accounts identity guard commit. Review remaining legacy
activation help, subscription feature descriptions and employee upsell UX. Cover
fresh desktop setup, repeated/cancelled optional connection, actual installed
upgrade, restore and EN/AR receipts on supported desktop platforms. Existing
fake-data backup tests are not proof of an installed-client upgrade.

Partner codes, monthly/yearly access, paid module boundaries, multi-register
server coordination, multi-branch stock and order-to-sale reconciliation are
separate work. No prices, paid gates or automatic two-way sync were added.

## Verification

Focused isolated suite: 97 tests passed (catalog and employee policy, license
expiry, accountless and linked offline sale/stock journal, fake-data backup and
restore, activation/profile UI, concurrent catalog writes and printing/money).
Static analysis of changed source/tests passed. Independent review found the
subscription summary incorrectly inferred registration from unlimited products;
fixed with neutral local-catalog wording and the actual employee allowance.
Reviewer rechecked that fix with no additional finding.
No full suite, native installer, customer-device upgrade, or production test.
