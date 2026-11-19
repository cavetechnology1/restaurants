# Restaurants commercial integration qualification — 2026-11-19

Source implementation and fictional test evidence only. No live Accounts,
merchant/provider activation, real customer data, app-data changes or deployment.
The existing inspected `55f3c15` beta is separate immutable native evidence.

The generic Cloud models, strict native gateways, schema2 online status,
subscription/payment/history/renewal/cancellation controller, exact durable
attempts and EN/AR cards are ported from the reviewed POS commercial source.
[Per-file provenance](commercial-component-port-provenance.json) records exact
committed inputs and product/prefix adjustments. Restaurants keeps its own native
identity, operational schema, owner permissions and Restaurant service map.

Closed native modes default disabled. Qualified source uses the Restaurants
cloud-customer purpose and its separate CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256.
Beta/offline remain off. Native grants use the public Cloud origin; the managed
Accounts receiver audience participates in backend binding only. Both directions
of qualified HTTP bind the same digest before data use/domain work. All private
intent families carry it, preserving same-target upgrades and rejecting copied
foreign/legacy attempts. Unsigned online status is not offline paid authority.
See [the exact profile](cloud-qualified-release.md).

Three new no-network cases passed through actual temporary SQLite under
unavailable, invalid-signature or expired fictional Cloud evidence. The flow
creates local owner/one cashier, tracked menu stock/customer, a two-item table,
one exact kitchen dispatch with preparation/ready/served transitions, split cash
payments, EN/AR PDF receipts and an owner-only idempotent restock return. Reopen
and ZIP backup/restore preserve exact table/kitchen/sale/tender/credit/staff/stock
rows. A working HttpClient canary proves zero network client construction during
all local operations. No physical printer or provider is called.

Initial commercial/lifecycle/workspace/product tests exposed a copied fixture
that still expected /native/pos; the assertion now expects Restaurants. A new
composed page fixture needed the app localization delegate; it now uses actual
EN/AR localization with unchanged owner/no-request assertions. Final focused
checks and the whole-source matrix are recorded after their completion.

Final focused qualification passed 266 checks with one gated pairing case; that
case was then explicitly configured and executed successfully against the actual
qualified Cloud export. Analyzer is clean. Independent composed UI checks passed
20 Restaurants and 17 POS widget/workspace cases; four actual composed EN/AR
desktop/narrow render cases produced 16 source previews; independent image review
is recorded separately. These are not
installed Cloud-native or live-payment acceptance.

The later professional local-UX and checkout follow-up passed **61/61** focused
Restaurants checks, including the actual runtime opener, core commercial flow,
local employee presentation, capability guidance, Daily Summary direct-route
permissions, first-run routing, composed services and free offline SQLite flow.
The actual native broker uses its owned loopback callback with fictional Accounts
and Cloud responses. Obtaining checkout opens no checkout browser; an explicit
current apex or fictional collection checkout opens once. Changed URLs, cleared
older checkouts, revoked context, disconnect and disposal cannot reopen it.
Both product analyzers report no issues after the awaited opener correction.
The preserved committed component inputs and the explicit checkout follow-up
hashes are recorded separately in the per-file provenance. This focused result
precedes the exact committed whole-source run; it does not replace that gate.

Both product pairings passed against clean frozen Cloud
fc9b6abc55d96a2d221af2b9d1d712a67e18d0fd, expanded source digest
b4fcfdc20a6b99480ee512905501ec069ce9f17eeb9a71dd5837e0ad803a1a25,
rechecked at shutdown. They invoke the actual raw qualified `createNativeExport`
boundary, native application/domain services and installed SDK 13.10.0 on the
explicit `127.0.0.1:8799` emulator. The target namespace is unique and fictional;
Accounts workload/grant responses and Whish merchant/provider replies are injected
fictional dependencies, never live provider evidence.

The qualified Dart workspace accepts the public Cloud-origin native grant and
rejects the managed Accounts receiver audience. Cloud's managed workload token
uses that separate receiver. Missing/foreign target headers on otherwise valid
organization-create requests return 403 before the export loads its SDK or
creates an organization. Correct response targets are checked before body use.

Existing lost preparation reply→file reconstruction→exact same order retry,
qualified fixture settlement/schema2 status, nonoverlapping renewal coverage,
period-end/keep-active/immediate cancellation history, unknown provider dispatch
without another create, revocation, viewer and tenant/product/installation
isolation assertions remain active. A product-bound token cannot authorize the
other product's raw native route. No bearer or checkout URL is persisted.
The same-source tests also exercise more than 31 requests without the old shared
pilot bucket. Broader whole-source qualification is recorded separately.

Database close/reopen and app-private file flush/rename are not OS power-cut,
directory-fsync, multi-isolate, native installer or hardware acceptance. Native
55f3c15 acceptance, eventual newly built bytes and publication are separate.

Exact-artifact native acceptance is tracked in [the native record](native-acceptance-2026-11-19.md).

## Whole 6b682c7 baseline and owned process recovery

Exact clean 6b682c7343def4af488098724da193579ee8bd8b / Cloud
aef9b04adf6a386eddd38ebd1743baabddfe387e passed all274 test files: 2,888
cases, zero failures and one unchanged missing external Shops prerequisite.
Actual qualified Cloud pairing executed with digest
434fa04a41b46b20d77eed9a95d419569158d401031eba79de76e33f8282bfeb;
analyzer reported no issues. All36 marker-qualified owned test-process SIGKILL
and separate SQLite-process reopen boundaries passed across ten modes. All666
source/test/tool/asset inputs, including34 production assets, and both HEAD/clean
guards remained unchanged before/after every step. Result SHA-256:
f52f8c46215e94ddf89e89cac1ceeede54f0fd2f9e9c8b91d63b6a5e98712adc;
evidence index:73e089ace309646d354df96270ef149c8ed1e3882e46542f17f075ea3937469a.

Later actual POS native testing found a shared new cash-entry precision gap;
three-decimal USD input could be retained raw while paid money rounded differently.
This baseline remains scoped to6b682c7. Both products need the reviewed financial
correction, subsequent qualification and fresh native artifacts/acceptance. No
historical ledger is rewritten and no real payment/provider was used.

## Cash precision source correction — 2026-11-19

New physical tender values and paid amounts must fit the declared currency grid
(0–4 places), allowing only binary representation noise. Invalid/unknown currency,
negative/nonfinite/malformed values and the observed USD4.505 input are rejected.
The dialog gives localized EN/AR feedback, safely presents missing/duplicate
currency definitions, selects prefilled input and rechecks current text on click.
Change now uses the selected currency precision instead of a fixed0.005 cutoff;
unrepresentable change holds confirmation. Deliberate partial/due flows remain.

Persistence validates inside the transaction after existing exact replay/fences
and before financial/stock effects. Current base identity/precision must remain
coherent; source currency grids and aggregate converted net must agree with paid
money. Foreign converted fractions retain the existing aggregate rounding policy.
Historical rows are never repaired and completed exact replay precedes new-entry
validation. No item-price, weighted-quantity or overpayment policy was changed.

Restaurants additionally preserves the existing immutable offered-payment
contract: original FOREIGN grids may come from the validated frozen offer, while
current DB BASE context remains mandatory. Only a validated full Whish quote may
use its promised paid-base amount instead of generic converted net. For example,
a fictional USD2.01 quote at EUR0.3 accepts the offered EUR0.60 while retaining raw
converted USD2.00. Exact offer/context/physical settlement is revalidated; cash,
card and unquoted Whish remain strict. This is local till quotation policy, never
Cloud provider settlement or paid entitlement authority.

Final combined financial cohort:225 passed; final analyzer has no issues. The41
new service cases include that coarse quote and six counterfactual denials; all
nine original FX regression assertions remain unchanged. The44-case UI/helper
cohort and existing table/ingredient/journal/stock/free-offline cases passed.
Independent financial and frozen-offer reviews are clear. Earlier fixture and
compatibility failures remain separate historical logs; no business assertion was
removed or weakened. The complete committed matrix/recovery, fresh artifact and
native financial acceptance follow. The source CI workflow now uses pinned
actions and actual Node/Flutter/Dart/Python/proof/website commands, with only its
two explicit external prerequisites skipped; hosted success remains unverified.

## Complete payment-producer closure — 2026-11-19

The exact d45c353 POS matrix passed2,283 retail cases (three existing conditionals)
then stopped in legacy mode at236 pass / one unchanged external Help skip / one
new-record fixture failure. Later phases were not run or attributed to that
aggregate. The due/no-journal fixture supplied a stated LBP90000 conversion but
never installed its currency metadata. The repair adds only that explicit setup
in both original test files; all original business assertions, names, skips and
legacy gates remain unchanged. Both files then passed26 cases each.

The producer audit found and closes ordinary partial-card raw base conversion,
ordinary due falling through to card entry, and manual Whish using display-only
FX fallback. Card entry now validates original physical currency money, normalizes
only proven binary source noise, retains the same-source raw FX witness and
canonicalizes paid base money once. Deliberate partial/overpaid policy is retained;
Restaurants' frozen quote/snapshot and recipe/table/journal fences are unchanged.
This records an observed terminal payment and never charges a card.

Ordinary due retains zero paid without a card dialog and preserves required
customer/permission checks. One awaited immutable full currency/profile snapshot
precedes pricing/payment instructions; active physical choices derive from the
existing settings policy. An inactive base can supply calculation metadata
without becoming an offered tender. With no effective preference, checkout uses
only an actual active choice; explicit invalid FX stays blocked. Strict Whish
quote validation happens before paying preview, uncertainty or instructions,
without changing manual full-total policy or claiming provider settlement.
Captured actor/session, customer, method, cart and pricing inputs are checked
again after asynchronous boundaries and before effects.

Actual component-to-service cases passed10 per product; real PosScreen-to-SQLite
context/debt/Whish cases passed21 per product, including EN/AR, delayed metadata,
inactive base/no-preference and late customer/method/session changes. Cash/base
component cohorts passed55 per product. Their final combined producer/financial
cohorts passed210 POS and267 Restaurants; these overlap the component counts,
which must not be summed as independent tests. No source guard or retained
business assertion was weakened to make fixtures pass. Current full matrices,
new artifacts and native financial acceptance remain separate gates.
