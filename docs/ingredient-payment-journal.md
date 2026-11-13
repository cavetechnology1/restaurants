# Durable ingredient payment journal (inactive)

The durable journal is now wired to the qualification cashier UI but remains deliberately **default OFF**. It is not a production payment qualification or authorization to activate ingredient checkout.

## State and safety

Before presenting a cash collection dialog, the qualification cashier persists a true unpaid quote (`paidAmount=0`, no tender rows). A new journal entry alone permits a new dialog. Any active journal, including an identical quote, blocks another begin. The original actor owns recovery. The immutable key and quote are retained permanently with append-only audit events.

Recording explicitly received tender atomically attaches its frozen final payload and creates the existing checkout attempt with the same key. A repeated identical recording is idempotent; a different one fails. The existing transaction commits sale, tender, ingredient deduction and table settlement together. Journal guards prevent legacy prepare, abandonment and direct-sale bypass.

Cancellation or a crash never proves that cash was not collected. Before tender attachment only, an explicit reasoned no-cash declaration creates a permanent tombstone. Once tender is recorded, it cannot be declared unpaid or automatically refunded. Receipt reconciliation reads the frozen mapping and actual receipt, survives attempt acknowledgment and currency changes, and does not create a sale. An explicit receipt review is required to terminate the journal. Returns still require manual inventory review; no automatic restocking is introduced.

## Evidence

- Full selected regression suite: **171 tests passed**. Analyzer: no errors or warnings; four inherited style infos. Prior four attempt-only SIGKILL/reopen boundaries also passed.
- 11 journal tests cover immutable quote/tender data, actor checks, active blocking, atomic attachment and concurrency, stale resolutions, receipt reconciliation and audit preservation.
- `python3 tool/qualify_ingredient_process_restart.py --journal` uses only isolated fake SQLite data and verified owned Flutter test-worker processes. Six SIGKILL/reopen boundaries passed: begun, tender recorded, sale committed before acknowledgment, acknowledged, no-cash declaration, receipt reviewed.
- Reopened workers verify the original key/basis/payload, one sale/tender and exactly one 50g raw consumption, unchanged finished-product stock, and no sale after a no-cash tombstone.

## Cashier integration

- The real cashier checks durable journal state before displaying a cart or accepting another payment, even with an empty cart or fresh provider container.
- The unpaid basis is saved before opening the cash dialog. Failure to save cannot open collection. Canceling leaves an unknown cash outcome, not an automatic no-cash assumption.
- Unknown cash exposes an explicit reasoned no-cash declaration or recording of cash **already received**, never another collection. The latter accepts exact original base-currency received/change amounts with net equal to the frozen total; unsupported or uncertain amounts stay blocked.
- Recorded tender can retry only its original immutable request. Existing receipt reconciliation cannot create another sale. Successful fresh checkout and recovered checkout both remain blocked until explicit receipt review.
- Review reloads authoritative table remainder or explicitly confirms clearing the current untabled cart. Actor/key checks, queued session refresh and table leases protect navigation/session races. Customer/discount/tax/reward fields reset only for the matched reviewed cart.
- Dialogs own their controller lifecycle and validate input inline. Invalid values, blank reasons and cancellation never resolve the journal.

Additional tests exercise actual SQLite/provider reopen, original-actor isolation, dialog validation, receipt-review persistence, failed pre-tender storage, recording prior cash, and two sequential split payments with exact sale/tender/ingredient/audit counts. Independent review found and corrected stale journal callbacks, stale actor refresh and retained customer state.

## Still required

Packaged native application lifecycle qualification remains outstanding. Widget tests, SQLite reopen and test-worker SIGKILL evidence are not packaged-app qualification. Keep the shipping feature gate disabled until that evidence and review justify enabling. No real cash, payment provider, customer record, printer or deployment was used. Returns remain manual inventory review; no automatic restocking.
