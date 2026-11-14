# Local kitchen ticket foundation

This is an offline SQLite foundation, not yet connected to the cashier, kitchen board, printers, or a secondary window. No ticket operation creates a sale, changes stock, or moves money.

`LocalKitchenTicketStore` accepts an explicit dispatch with stable bill-session and line IDs, an operation key, and an expected bill revision. The caller must persist these identities before retrying. A table label alone is not a bill identity. Product/name/note changes require a new line identity. Quantities are exact integer millionths of a product unit.

An atomic send appends the ticket, lines, immutable operation receipt and initial status. Repeating the same key and payload returns the original result; changed payload or stale revision fails closed. Current persisted local roles authorize sends and status changes. Status transitions are audited with an explicit reason. Cancellation preserves gross dispatched quantities; it does not imply a refund, restock, or physical preparation outcome.

Five fake-SQLite tests cover concurrent exact replay/reopen, competing revisions, same-product distinct-note lines, cancellation without economic mutation, revoked roles and overflow, and transaction rollback when an audit insert fails. Source review found no blocking defect for this inactive foundation. Broad display/kitchen regression passes 265 tests, but is not native kitchen workflow qualification.

Before wiring: add durable bill/line identity and pending-dispatch storage to the table workflow, an explicit quantity/diff review, a local kitchen board adapter, bounded history retrieval, distinct cashier/kitchen printer selection, and a same-PC chef window. Printer attempts must be persisted before output; uncertain physical outcomes require review, never automatic reprinting or an exactly-once paper-output claim. No cloud membership, paid service, live printer or customer data is used here.

## Cashier and chef-window source increment (2026-11-14)

The earlier section records the original inactive foundation. The current source adds local cashier/table dispatch, a local board and an explicit same-PC chef-window launcher. This is a development checkpoint, not deployment or native/hardware acceptance.

- Cart lines receive durable identities across table save/reload and partial payment. A reused table gets a new fulfillment bill. IDs are omitted from legacy checkout payloads where absent, preserving old request hashes.
- Fulfillment intent and remaining payable cart are separate. Successful sale/table settlement changes the remaining baseline in the same SQLite transaction; it does not cancel food. Paid-before-Send intent remains available for explicit dispatch rather than being silently discarded.
- Dispatch persists its original operation and immutable quantities before creating a ticket. An uncertain acknowledgement retries the same operation. Pending dispatch is reconciled before tender, not after collecting money.
- Reducing already-dispatched quantities requires an explicit reason and does not refund, restock or infer whether food was prepared. Re-adding quantity uses a new identity only after review; normalization refuses any change in rounded sale subtotal/discount.
- Legacy aggregate sent counters cannot establish line-level delivery. New dispatch is blocked for explicit review when positive legacy sent counters lack a fulfillment record. Ordinary existing payment is preserved without inventing new unsent food.
- Local session changes are checked inside dispatch/status transactions and roll back guarded writes. A pending dispatch still requires its original active operator; manager impersonation/takeover is not implemented.
- The chef child receives only ticket DTOs and narrow status commands. The main engine owns SQLite and persisted permission checks. The launcher names the acting staff, permits monitor selection or a movable window, and locks after the captured main session changes. Nonempty malformed secondary-window arguments do not fall through to normal till initialization.
- No new kitchen path prints, charges, refunds or changes ingredient inventory. Automatic ingredient consumption remains disabled by default.

### Remaining acceptance gates

Actual paired native engines, IPC, exact status replay, session locking and child closure preserving the main engine have now passed isolated qualification; see `native-kitchen-window-qa.md`. Selected-monitor placement, touchscreen hardware and crash recovery still need qualification. Fake window/widget tests are not physical-device evidence. The child window now has English/Arabic labels and RTL layout; physical touchscreen and monitor behavior remain unqualified. Distinct printer selection and a durable ambiguous-output review queue are not implemented by this increment. Never promise exactly-once physical output.

Active fulfillment lookup and recovery discovery now select indexed current heads and replay only the selected bill histories. A transactional derived-head rebuild validates immutable history, and dirty or mismatched projections fail closed. Fake-history tests cover 1,500 closed sessions, query plans, races and rollback; this is not a real-shop latency benchmark, and a single long-running bill still requires its own history replay. Revoked-original-operator dispatch needs an explicit audited recovery policy rather than silent takeover. Legacy sent-counter adoption remains manual review. No real records or live providers are used in tests.

### Regression evidence for the source increment

An initial unchanged 30-file checkout/currency/ingredient regression run exposed four legacy settlement failures (222 passed). The cause was identity assignment during generic table reads. The fix keeps reads non-mutating and assigns identities only before an explicit new kitchen/split operation; strict new-identity validation remains. The same 30 existing test files subsequently passed **226/226 in 38 seconds**. The original failing run is retained locally; assertions were not weakened. Additional author-run legacy/core coverage passed 48 tests. These are fake-data host tests, not packaged two-window or printer evidence.

Final new UI coverage passed **22/22**: seven actual cashier Send/tender/split cases, ten board/launcher/session-guard cases and five recovery-panel cases. Coverage includes failed/cancelled tender preserving food obligations, paid-but-unsent review, ticket-commit/acknowledgement-loss recovery creating no duplicate ticket, and visible failure retention. Separate chef-window protocol/widget coverage passed eight tests. All use fake data; the launcher is injected in widget tests rather than opening actual windows.

Arabic source qualification: 21 fake chef-window/board tests pass, including Arabic locale forwarding from the real launcher dialog, 480px child RTL at 1.5x text, a 360px launcher at 2x text, locale argument backward compatibility and unchanged operation identity after an uncertain status reply. The uncertainty warning remains visible across read refreshes until the original operation is acknowledged. This does not add hardware evidence.

Indexed-head qualification: seven focused projection tests and a 49-test affected kitchen/recovery/fake-print suite pass. Original append-only history is retained; only derived head rows are replaced in an explicit rollback-safe manager rebuild. No background repair silently bypasses dirty/corrupt history.
