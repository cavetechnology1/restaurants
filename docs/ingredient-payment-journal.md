# Durable ingredient payment journal (inactive)

This backend foundation is deliberately **default OFF and not yet wired to the cashier UI**. It is not a production payment qualification or authorization to activate ingredient checkout.

## State and safety

Before presenting a cash collection dialog, a future caller must persist a true unpaid quote (`paidAmount=0`, no tender rows). A new journal entry alone permits a new dialog. Any active journal, including an identical quote, blocks another begin. The original actor owns recovery. The immutable key and quote are retained permanently with append-only audit events.

Recording explicitly received tender atomically attaches its frozen final payload and creates the existing checkout attempt with the same key. A repeated identical recording is idempotent; a different one fails. The existing transaction commits sale, tender, ingredient deduction and table settlement together. Journal guards prevent legacy prepare, abandonment and direct-sale bypass.

Cancellation or a crash never proves that cash was not collected. Before tender attachment only, an explicit reasoned no-cash declaration creates a permanent tombstone. Once tender is recorded, it cannot be declared unpaid or automatically refunded. Receipt reconciliation reads the frozen mapping and actual receipt, survives attempt acknowledgment and currency changes, and does not create a sale. An explicit receipt review is required to terminate the journal. Returns still require manual inventory review; no automatic restocking is introduced.

## Evidence

- Full selected regression suite: **156 tests passed**. Analyzer: no errors or warnings; four inherited style infos. Prior four attempt-only SIGKILL/reopen boundaries also passed.
- 11 journal tests cover immutable quote/tender data, actor checks, active blocking, atomic attachment and concurrency, stale resolutions, receipt reconciliation and audit preservation.
- `python3 tool/qualify_ingredient_process_restart.py --journal` uses only isolated fake SQLite data and verified owned Flutter test-worker processes. Six SIGKILL/reopen boundaries passed: begun, tender recorded, sale committed before acknowledgment, acknowledged, no-cash declaration, receipt reviewed.
- Reopened workers verify the original key/basis/payload, one sale/tender and exactly one 50g raw consumption, unchanged finished-product stock, and no sale after a no-cash tombstone.

## Still required

Wire the real default-off cashier adapter/UI to journal authority before tender, including audited uncertain-cash recovery and explicit receipt review. Recheck actor and expected key after awaited terminal actions before changing any cart/UI. Exercise split checkout, cancellation, navigation and reopen with the integrated UI, then packaged native lifecycle qualification. Test-worker process termination is not packaged-app qualification. No real cash, provider or printer was used.
