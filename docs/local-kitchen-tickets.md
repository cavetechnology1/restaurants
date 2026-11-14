# Local kitchen ticket foundation

This is an offline SQLite foundation, not yet connected to the cashier, kitchen board, printers, or a secondary window. No ticket operation creates a sale, changes stock, or moves money.

`LocalKitchenTicketStore` accepts an explicit dispatch with stable bill-session and line IDs, an operation key, and an expected bill revision. The caller must persist these identities before retrying. A table label alone is not a bill identity. Product/name/note changes require a new line identity. Quantities are exact integer millionths of a product unit.

An atomic send appends the ticket, lines, immutable operation receipt and initial status. Repeating the same key and payload returns the original result; changed payload or stale revision fails closed. Current persisted local roles authorize sends and status changes. Status transitions are audited with an explicit reason. Cancellation preserves gross dispatched quantities; it does not imply a refund, restock, or physical preparation outcome.

Five fake-SQLite tests cover concurrent exact replay/reopen, competing revisions, same-product distinct-note lines, cancellation without economic mutation, revoked roles and overflow, and transaction rollback when an audit insert fails. Source review found no blocking defect for this inactive foundation. Broad display/kitchen regression passes 265 tests, but is not native kitchen workflow qualification.

Before wiring: add durable bill/line identity and pending-dispatch storage to the table workflow, an explicit quantity/diff review, a local kitchen board adapter, bounded history retrieval, distinct cashier/kitchen printer selection, and a same-PC chef window. Printer attempts must be persisted before output; uncertain physical outcomes require review, never automatic reprinting or an exactly-once paper-output claim. No cloud membership, paid service, live printer or customer data is used here.
