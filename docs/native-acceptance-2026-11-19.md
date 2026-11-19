# Restaurants native acceptance — 2026-11-19

## Compact table checkout and local order-time source corrections — 2026-11-19

This follows source `fe7203f99fbda39bbf4cad2996c216a7d3c304ef`. Its exact beta's
native acceptance remains blocked by the observed compact table/split header;
partial cash/return/kitchen observations and the blocked app remain preserved.
The original whole profile was restored byte-identically (restoration receipt
SHA-256 `2590d0bfb8ee8a361c657c032feceb28e7c59c52b337c0ce7c655e08302ed583`).
No profile is currently staged; no Restaurants native PASS/package is claimed.

The table toolbar now gives its title a readable single line with full tooltip,
places the split notice across the pane and wraps actions at narrow cart widths.
Within `pos_screen.dart`, all four callbacks/disabled expressions and every byte
outside `_tableBar` are preserved. Six old-source EN/AR cases failed the original geometry check; eight
current cases include two additional wide-row controls. The focused/adjacent cohort
passed **34/34 (eight new plus 26 existing)**, zero skips/errors, with analyzer clean.
Actual SQLite/table/split/cancel/navigation checks retained the bill and made no
order, tender, stock, kitchen, printer or network effect. Shipped fonts, original
1000/1200-by-680 cases and 2000-by-680 wide controls are used; wide pane width is
646.8 and all current short titles are 26 pixels high.

Layout qualification
`/private/tmp/cave-restaurants-table-bar-compact-20261119/final-qualification.json`,
SHA-256 `029816d8b392d200e39fcfbb14ab03f24744e54ef088bbee14232de9bd86a97f`;
final independent review SHA-256
`39248b6eb90938359560a509c5a23bbc984b2c04c9e20da4b6ec54269c264084`.
These source results do not relabel the unchanged fe720 binary as accepted.

The native sale timestamp is SQLite's full-second, space-separated UTC default.
The earlier presenters treated it as local time: for example, a recorded UTC
`16:41` appeared as `16:41` on a UTC+2 device. A new order-specific reader now
converts that known representation and explicit-zone ISO instants to the device's
local time for receipts/PDF/preview, dues, WhatsApp receipt text and history's Today
filter. Historical naive ISO T, minute-only and date-only forms keep their local
interpretation; invalid formatter values remain raw and invalid WhatsApp dates
retain their existing omission. Stored timestamps, IDs, amounts and schema do not
change. The generic formatter and shift/subscription date behavior are unchanged.
Financial reports using SavedRecordDate retain their separately labeled as-written
calendar-date contract; those report days may differ from local receipt/history
days near midnight.

Actual OrderService/temporary SQLite and public presenters reproduced eight wrong-
date/Today failures plus a correct nonzero-timezone control in each product at both
UTC+2 and UTC-5 before the correction. The final new cohorts passed **13/13 in each
of four product/timezone runs**, with zero skips/errors, independent local-date
oracles, unchanged selected raw/economic rows and no real network/output. Both
whole-project analyzers report no issues. POS's adjacent cohort passed 255 cases
with the one unchanged `archived local review await cancels output after host
disposal` skip; Restaurants passed 258 with zero skips. The adjacent results precede
only two unused-import removals per product, whose exact reverse-hash proof and
final focused/analyzer checks are retained. Counts across these cohorts overlap.

Source qualification:
`/private/tmp/cave-order-time-final-qualification-20261119/final-qualification.json`,
SHA-256 `828bf66bf031c62263ca83ec917fcbb8aa5a408fe379603198edf907d77fdd0b`.
Independent actual-source peer review SHA-256
`10af4c957054de8ee5723e13082c8219e6e621202f52dab48953551d7b301c37`;
root combined review
`/private/tmp/cave-native-order-time-layout-root-source-review-20261119.json`,
SHA-256 `5eec6c202757e68f4718184e21c55f5bacf98f81ebe1b79904fe94ce60c7f6a0`.
The decisive RED source copies were reconstructed afterward and match their
contemporaneous hashes exactly; the report discloses that provenance and the four
brace-only test lint edits. Initial fixture-authoring failures remain separate.

This records a reviewed **source milestone**. A new committed-source whole run,
new ten-OFF beta, independent physical inspection and actual native acceptance are
still required. No earlier binary or acceptance inherits this source correction.
No source/default/beta paid or online activation gate is enabled. Real provider,
Accounts/project access, hosted CI and actual signed paid OS custody remain
separate gates. The owner keeps `cave-cloud-34d0f` and explicitly chose continued
local work with project access resolved later; no new access or deployment is
inferred. Work continues without Developer ID as previously instructed.


## Captured notification lifetime and receipt-review readiness — 2026-11-19

Restaurants `0b34ed83` completed its whole Flutter phase with 3,202 passes,
one unchanged external Shops skip and one failure. The split-checkout test had
already verified committed sales, tenders, ingredients and table remainder, then
tapped receipt review before the asynchronous recovery UI became actionable.
Its fixed short drain did not establish readiness. A separate late callback
subsequently accessed the captured notification messenger after disposal.
The failed whole run is preserved, and no downstream phase is claimed as run:
`/private/tmp/cave-native-final-restaurants-0b34ed83a3bc-20261119/result.json`,
SHA-256 `a7c127e14733c97b188a2bb5c0ae738c58227c95b393ed47294d945280fa4fd1`.
An unchanged focused pass did not clear or relabel this failure.

The shared notification helper now returns before its first context access when
the captured messenger is no longer mounted. Actual widget regressions captured
a real messenger, disposed its widget tree and completed a held asynchronous
operation: each product first reproduced the original error while its live
positive control passed, then both passed after the three-line guard.
Restaurants now waits for the actual enabled receipt-review button before both
split receipt taps using the existing bounded 80-by-100ms helper. Every original
financial and journal assertion and the timeout budget remain intact.
No service, schema, financial, paid-policy or custody behavior changed.

POS passed both focused lifecycle cases; Restaurants passed all 13 split and
notification cases, with no skips. Both whole analyzers and the retained legacy
proof passed (165 methods, 11 parts, 12 families, 705 expectations, 136 retained
cases, zero differences). Qualification report SHA-256
`2064c659bf0a454737deeca90d30bbb476b6c6525ba2a23572db2edca7b8b594`;
independent final peer review
`eb880f5e9a5bf528d1e8bbc9c374788d6bb22dd07dcf879c914b70964d417842`.
New exact committed-source whole qualification and artifacts remain required.
The owner has no Developer ID and requested continuing without it for now;
private local beta work continues, while signed release and actual paid Keychain
custody remain unqualified. No bypass or live activation is introduced.


## Offline product creation and partial-save correction — 2026-11-19

Actual POS `396be83` first-use testing found a blocking Quick Add failure: a
two-product offline list stopped at 50%, leaving only the first product with an
empty SKU. The schema correctly requires unique non-null SKUs; both Quick Add
producers supplied the same empty value and lacked save-error cleanup. Real
widget-to-ProductService/temporary-SQLite tests reproduced that exact constraint
failure in both products, plus the same optional/hidden ProductForm defect.
Default required/manual identifiers and historical rows remain distinct contracts.

The correction generates an IMP-prefixed UUID only for new missing identifiers
in the supported flows. It preserves required/manual and edited identifiers,
including historical blanks, without changing ProductService, schema, uniqueness,
payment, license or existing financial behavior. Saves freeze validated input and
actor before awaits, disable busy edits/duplicate dispatch and hold Escape/back.
Only explicit read-only pricing preflight errors remain editable. Every error
after entering persistence holds for Close/review, even if its text resembles a
validation failure. Quick Add reports confirmed rows honestly, preserves category
and product side effects, refreshes both consumers and never automatically
retries an uncertain row or restarts a partly completed batch.

Both focused cohorts passed 38 cases with zero skips: 21 new actual-widget/SQLite
and lifecycle cases plus 17 unchanged adjacent regressions. Owned analyzers and
diff checks are clean. Final source/test checkpoint
`/private/tmp/cave-quick-add-product-form-final-checkpoint-20261119.json` has
SHA-256 `4317c9c62271cce58aaff55b75a34c263e4b4fdd4fb2167d18a46dff3c2c60f0`;
independent peer review `8e8fde6ba8ae7cef5ab1784cfe975240da5198c9aa26e42dbe892bf175c3b3dc`.
Original causal red assertions/logs and the pre-fix source snapshot are preserved.
New committed-source whole qualification, fresh exact artifacts and actual native
catalog/financial/staff/backup acceptance remain required.

The actual failed native report is
`/private/tmp/cave-native-396-ff4-acceptance-20261119/pos-396be83-native-quick-add-blocker.json`,
SHA-256 `bf28709a8e7d19c2e073a966ba09fc41f8f816c1afb64d92b29f51c62d74d4a8`.
Root quit with verified backup, preserved the failed fictional fresh profile and
restored the complete original profile byte-identically; restoration proof
`178711ce642fd893692aba8bf25dba1bca0bedbd7933d5be868843e025370a3b`.
Original seven sales/three returns, stock and history were retained. The old
396/ff4 source and physical passes retain their exact scope; neither artifact is
relabeled fully native accepted. No credentials/recovery key, live payment,
customer signing/custody, public deployment or real customer data was used.


## Plain-Dart configuration regression and correction — 2026-11-19

The complete POS `1aa85163` run stopped naturally after its retail phase with
2,490 passed, three explicit skips and 16 failures. All failures were retained
plain-Dart identity/configuration probes: public intent validation had imported
Flutter-only runtime dependencies, and copied-source CLI fixtures lacked the
new transitive modules. Source, tracked inputs/assets, HEAD and tree were unchanged
throughout the run. Both actual Cloud commercial and signed-management pairings
ran and passed in that phase; those scoped results do not make the whole run green.
The preserved failure report is
`/private/tmp/cave-native-final-pos-1aa85163b786-20261119/result.json`, SHA-256
`92bef090e0346e637ffc5a5c57fb04cec7dd6fec17f76c9833e2c1e7a785e9d4`.

The shared correction extracts pure public flags/profile/trust validation from
Flutter composition. Normal main explicitly checks runtime/platform eligibility
before bindings, locale and SQLite startup; that validation constructs no device
store or authority. Disabled/default paths return before configuration parsing or
paid IO. Existing positive and negative CLI assertions are unchanged; the copied
fixture now includes the actual required pure modules. The bounded corrected
cohorts passed 106 POS and 84 Restaurants cases, including new actual plain-Dart
and pre-binding checks. These counts overlap earlier focused cohorts.

Current source freeze SHA-256
`5335cbb72e93a6ebbbaffe8787b560bb4dc5d8f2dbb05a4f9d9496201b94f7ec`
binds the 15 corrected source/test paths. A fresh complete qualification against
the corrected committed source is required before a new candidate build. The
failed run, older physical artifacts and their accepted workflow scopes remain
unchanged. Current generic beta instructions now describe ten OFF flags; historical
nine-flag physical evidence retains its original source binding. No production
activation, signing/entitlement, live provider or real customer-data change occurs.


## Reviewed signed-management source milestone — 2026-11-19

This source milestone implements target/product/installation-bound signed employee
allowances, per-paid-period issue/refresh eligibility, exact uncertain-request
resolution and explicit existing-installation/device replacement. The primary
owner plus one employee and useful core operations remain permanently free
without Accounts, Cloud or a subscription. Existing staff and operational records
are retained when additional employee creation/reactivation is held.

The current qualified checks are separate overlapping cohorts, not an additive
whole-product total:

- 110 paid core/provider/service/transport cases per product, clean selected
  analyzers and macOS-12 Swift typechecking. Persistent OS custody is unqualified.
- Both actual Dart clients paired with clean Cloud
  `19d73c7efc57b1c4047e8ac90eeb9d56628d630f`, installed Admin 13.10 and explicit
  loopback Firestore. Canonical closure, lost-response recovery, same-installation
  fresh-key replacement without another payment, signed denial and a new paid
  period with a retained old head passed. Keys, Accounts and provider inputs are
  fictional/ephemeral; this is not a live provider or native Keychain result.
- 135 final UI/workflow cases per product with zero skips and clean owned
  analyzers. Separate unselected purchase-availability consent, exact recovery,
  staff/context replacement, view interruption/reopen, first-use restart and
  read-only customer-label history behavior are covered. EN/AR source fixtures
  render at 920px available width with readable references and unchecked action
  confirmations; Arabic explicitly describes used employees out of the total.
- Both explicit Cloud-requested and qualified paid-OFF modes passed their three
  actual provider/SQLite cases per product. The chosen Cloud edition ignores
  legacy cached allowance authority even while paid delivery is OFF. Existing
  default/explicit legacy assertions, valid RSA verification and cached bytes are
  retained. The POS existing-mode cohort passed 23 cases per mode and Restaurants
  passed 30 per mode; no historical entitlement is globally revoked or rewritten.

Evidence: `/private/tmp/cave-native-paid-owned-final-followup-qualification-20261119.json`
(SHA-256 `1a567eb5bce3ffe3ccfa6b0b3a1cf2cfc949a1abfa6fc77eb547594bf5057964`)
and `/private/tmp/cave-paid-management-ui-final-checkpoint-20261119.json`
(SHA-256 `1a7a4e85ff50b826d33df1ba628b2aed4319b7231c0df9d617bf5e892bdbe570`).
These reports bind precise source/log/render hashes; private fixture harnesses are
not product entrypoints. Root independently reviewed representative final EN/AR
paid, device and terminal-resolution captures.

Whole exact-commit matrices, guarded fresh artifacts and their actual native
acceptance remain the next required qualification. The exact older native
artifacts below retain their original accepted workflow scopes and hashes. Actual
customer signing/access-group custody, owner production policy, Whish merchant
contract/origins/finality, real Accounts/authority/ingress, hosted CI and explicit
activation/release review remain separate gates. Default/release/beta paid gates
stay OFF; no entitlement change, signing identity, live key/provider, public IAM,
deployment or real customer record was used in this source milestone.


## Exact 3ffde13 cashier boundary and fresh first-use — 2026-11-19

The exact pushed 3ffde13 startup beta was independently inspected and exercised without modifying its bundle. Candidate-record SHA-256 `b5fe14da3f25996caa8f30c6ddc7611463d19a32e7ef25729f43e3fdb5f4ffcc`; 267-entry bundle `f4e03b054e8e3e8a4dd2e147035727e01f19e81c9897c96a4e91f6ed5d7b3711`. Fifteen universal/minimum-macOS-12 components, actual ad-hoc/no-Team signatures, five entitlements and the original nine disabled flags passed; later paid source is absent from these bytes. Both hashes remained unchanged after use.

Actual Arabic owner use retained all earlier fictional history. Table 2 saved and sent one tea; the separate chef window showed the queued ticket. Switching the main app to cashier locked that same child window and removed its actions. The cashier reopened the exact table, recorded one USD 3.00 cash sale, and stock moved tea 9 to 8 once. Cashier history showed only that employee's sale, with no return action or kitchen mutation controls. Owner then advanced the ticket through preparing, ready and served. Cold restart retained five orders, one return, no dues, net USD 24.00, soup 17 and tea 8; all four tables were free. Graceful exit verified backup (4 of 4), and app inventory confirmed no running beta. Scoped report SHA-256 `95b343c473d4d533b50742964dcf07768cf44c6f97e7378812c50b6128fdb509` at `/private/tmp/cave-restaurants-native-startup-3ffde13f-session-workflows-20261119.json`. Earlier b569695 owner split/return/ZIP observations below stay bound to that earlier artifact.

The same exact 3ffde13 beta separately passed fresh English-to-Arabic open-shop setup, fictional owner/shop creation, restaurant starter choice and cold restart without Accounts or repeated setup. Recovery-key value was never output or copied. The complete original fictional profile was restored byte-identically after the reversible fresh-profile run. First-use report SHA-256 `d7edde61e17a58d9fbf03b6a2c5334f4d825734e964aa5348d209c3105030592`; restoration proof `67ad70744ce3151401ef42f83c34fc077345a41a4187a63f0852d26d7b9a322d`. A small shared shop-details progress mismatch after restart is assigned for source correction; shop name persisted correctly. Default-off paid native source/UI management and final current matrices/artifacts remain separate unfinished work. Actual signing/custody, merchant/Accounts/authority, hosted CI and release approval are still gates. No live payment, printer, customer-data or deployment action occurred.


## Exact b569695 native owner workflows — 2026-11-19

Current status: the following scoped workflows passed on the unchanged inspected
b569695 beta. Full acceptance still requires the shared startup-route correction
and cashier/session checks on a fresh exact artifact. Candidate-record SHA-256
`48e6c27f5da358cf4081ef6f7e2ded766ff91b31754cabb35b383e5403ea29e8`;
267-entry bundle SHA-256
`35d27f0d066588ca062934a98c4800546d7e16d0c404c5008580ed501d3cd53b`.
Both hashes were rechecked unchanged after native use. Signing remains ad-hoc;
there is no Developer ID, notarization or Intel/macOS-12 runtime claim.

- Upgrade preserved the fictional owner, soup menu item and four tables. A second
  menu item immediately refreshed the catalog. Opening stock was reviewed before
  enabling local tracking.
- Two soups sold for USD 12.00, tender 20.00/change 8.00; the generated receipt was
  readable. One partial return recorded USD 6.00, restocked one unit and left one
  returnable unit. No physical printer was used.
- Table 1 retained two soups and a note. Sending unchanged items twice created
  one kitchen ticket. The actual separate chef window moved queued → preparing →
  ready → served, with no payment or stock changes. The table stayed unpaid.
- A local card record USD 6.00 plus cash USD 6.00 closed the item split and table;
  each paid unit deducted stock once. USD 6.005 card input was visibly rejected.
  The dialog truthfully says the app records a terminal result and does not charge
  the card. All records were fictional; no terminal/provider was contacted.
- A customer's tea sale recorded paid USD 0.00/due USD 3.00 without a card dialog.
  Collecting the existing debt cleared it without a new sale/stock deduction.
- One free local cashier was created. An attempted second employee was refused
  with the allowance explanation, and no overflow record was saved.
- A manual database-and-images ZIP was created, then a marker customer added.
  Restoring that exact ZIP removed the marker and preserved the credit customer,
  staff, four orders, one return and stock. Cold restart retained Arabic, no dues,
  net USD 21.00, soup stock 17 and tea stock 9. Post-restore read-only checking of
  only the marked fictional beta confirmed one kitchen ticket/two soup units,
  all four status revisions through served, empty table bill and one USD 6.00
  return. No historical ledger was rewritten.
- Final graceful exit showed automatic backup verified (4 of 4); app inventory
  confirmed no beta remained running. English/Arabic controls and receipts were
  observed at the compact desktop size; platform coverage remains scoped.

Partial native report SHA-256
`e233d40295c3b902281eefec11bde0363c3de413d722413bdb6f97aa822b73a8`
at `/private/tmp/cave-restaurants-native-producer-partial-20261119.json`.
Post-restore kitchen/history proof SHA-256
`e6b74b902bb2bec7b22aa30fb99aad685a726e4c30ab49dc70d1518892caca23`.

The POS-discovered default `/login` route also mounts a hidden workspace in this
source. The single-initial-route correction now passes both products' focused
startup/navigation checks and clean analyzers. Two durable actual-PosApp EN/AR
regressions ensure login mounts no operational workspace or data reader. Named
routing and secondary entrypoints remain byte-identical to the frozen source.
Cashier/session-boundary native acceptance and fresh artifact qualification remain
required. Foreign-card component/service cases passed separately; no foreign-card
native case was run here. Cloud and legacy stayed off. Paid-delivery source,
actual Accounts/provider/signing qualification and release remain separate.

## Historical baseline and original acceptance checklist


Current status: updated-source native acceptance is pending. Source tests,
rendered fixtures, an inspected app bundle and an accepted native workflow are
separate evidence. Use only the isolated beta and its disposable fictional shop;
the normal installed application and canonical data remain untouched.

## New shared cash precision follow-up

Before the first updated Restaurant build, actual POS native testing found that
new USD input4.505 could be accepted for a4.50 sale, retaining a raw tender4.505
while paid money rounded to4.51. The fictional POS record is preserved; no
Restaurant payment or customer data was used to diagnose it. Both products need
the entry/persistence correction and new qualification before native acceptance.
The complete6b682c7 source/recovery baseline passed separately; it does not resolve
this later finding. The checklist below remains pending against eventual corrected
bytes.


Source correction now passed its focused financial cohort and clean analyzer,
with independent review. This does not change the inspected old app bytes or mark
the native blocker resolved: the corrected source still needs a fresh inspected
artifact and actual invalid-entry/correct cash/change/return/restart/restore
acceptance. See the commercial qualification record for exact source scope.


The subsequent producer audit also corrected card FX canonicalization, ordinary
due-to-card fallthrough, invalid manual Whish quote fallback and asynchronous
currency/intent context handling. Actual screen/component-to-database regression
cohorts now pass in both products. The eventual native pass must exercise zero-paid
customer debt and valid card/cash recording, in addition to rejecting USD4.505.
Existing observed app bytes and fictional anomalous history remain preserved.

## Observed baseline

The existing source `55f3c154459ede3e53f289f528f6c5e0eabe87ae` isolated beta
was rechecked unchanged and launched through native controls. Candidate record
SHA-256: `09fe47f5a45922cc1045134cae12a452fd24ba50d452e71d7713fb768b0695a9`.
Its 267-entry bundle-manifest digest is
`b4337031b4f3cb2574325f91b9818a9553ad534467f9e0e0581aa724fbf6c411`.
Identity: `technology.cave.restaurants.beta`, version 1.2.1 (5), ad-hoc signed.
There is no Developer ID, notarization or Intel/macOS-12 runtime claim.

Local open-shop setup created a fictional owner and “Cave QA Restaurant” without
an online account. Restaurant starter categories and four local floor tables were
created. One “QA Lentil Soup” item, SKU `QA-R01`, was saved once: cost USD 2.00,
price USD 6.00, stock 20. A safe read-only check of the marked isolated database
confirmed that exact single row and zero orders. The dashboard and table checkout
retained an empty cached menu; no duplicate or sale was used as a workaround.
The app was gracefully closed with a verified automatic backup.

Updated source now refreshes the shared product provider after a successful save,
offers only available online setup, and gives local restaurant/table guidance.
Its new menu/setup/first-run tests pass. These are source fixes until the new
artifact is built, independently inspected and exercised below. Recovery keys
were not copied, photographed into this record or stored in source/notes.

## Updated artifact acceptance checklist

Record actual values and failures against one unchanged new artifact; do not
infer success from a click or passing source tests. Confirm exact source, support
identity, flags, record/bundle hashes, signatures, entitlements and executable
path before launch, then rehash the bundle after acceptance.

- [ ] Upgrade preserves the existing owner, menu item and four tables. Creating a
  second fictional item from Dashboard immediately refreshes counts and checkout.
  Local use requires no Accounts sign-in, Cloud response or subscription.
- [ ] Explicitly review opening stock before enabling tracking. A fictional cash
  sale has exact units, recorded currency/precision, tender/change and one saved
  receipt. Generated local PDF output is readable; it is not a physical print.
- [ ] An owner-only partial return records exactly one credit and the selected
  restock, leaves the original sale/history intact and retains the correct
  remaining returnable quantity after reopen.
- [ ] A saved table bill reopens with its exact items/note. Explicit Send creates
  one local kitchen ticket; repeated unchanged Send creates no duplicate food.
  Preparation updates do not change payment or finished-product stock.
- [ ] Split payment creates the exact selected receipt and leaves only the unpaid
  remainder. Paying the remainder once closes the bill without duplicating or
  losing the kitchen history. Tracked stock reflects paid quantities exactly.
- [ ] A named local cashier can perform core sales; owner-only administration and
  return actions remain unavailable to that selected role. No credentials need
  to be entered for the disposable open-shop fixture.
- [ ] Graceful restart preserves menu, floor, bill/ticket state, financial history
  and stock. EN/AR controls, compact/desktop layouts and a saved receipt remain
  readable with unchanged amounts.
- [ ] A manual database/images ZIP is created, restored through the owner UI and
  reopened. Verify exact snapshot restoration of sales, returns, stock, staff,
  tables and kitchen history using only this beta's own backup.
- [ ] If supported by the actual platform, explicitly open the separate kitchen
  window, verify ticket/session updates and child closure. Otherwise record the
  limitation; do not count an unsupported window as a passed workflow.

Do not use hardware discovery, Close Shift, unqualified manual print controls,
physical printers, real provider payments or live Accounts activation. Beta
receipt output is contained; that does not imply every printer control is safe.
Recipe consumption remains unavailable unless this exact build explicitly admits
it. Source/fixture process recovery is separate from native crash/OS power-loss
acceptance. No beta archive, publication, deployment or paid offline authority is
established by this record.
