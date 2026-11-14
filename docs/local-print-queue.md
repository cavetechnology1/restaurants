# Local printer routing and output audit foundation

This is hardware-unwired source, not an integrated cashier printing feature. It does not modify existing receipt paths or invoke a real printer. The ordinary cashier is not being changed to require a manager: this initial service is explicitly manager-controlled until role-scoped job integration is reviewed.

`LocalPrintQueue` receives an explicit local destination catalog and an injected output callback. Owner/manager route revisions separate cashier and kitchen destinations. Jobs freeze their original destination and payload; changing routes affects only future jobs. Missing destinations fail closed, never silently fall back across roles.

Every attempt is durably recorded before the callback. A callback error, crash or missing result leaves an unknown physical outcome. A successful callback is labelled `submitted_not_confirmed`, not proof of paper. There is no automatic dispatcher, retry, startup replay or exactly-once physical-output claim.

A further attempt requires the original attempt reference, an explicit possible-duplicate acknowledgement and a reason. The predecessor uniqueness rule prevents spending the same review twice. Current local role/session checks guard reservation and emission. Main-process same-database in-flight coordination is not a multi-computer or cross-process printing guarantee.

Review is paginated, so later queued/ambiguous work is not permanently hidden behind the first 200 records. Eleven fake SQLite tests cover role/routes, frozen destinations, reserve-before-output, session changes, duplicate prevention, explicit reprint review, file-database reopen and pagination. Independent source review approved this bounded source contract.

## Isolated UI checkpoint

`LocalPrintReviewScreen` now provides owner/manager-only configuration and paginated review around the same service. The authorized `latestRoutes()` reader supplies saved selections. Cashier and kitchen destinations remain separate, and route confirmation explains that existing jobs retain their frozen destination. Cancel restores the displayed saved choice; a failed save remains visible until an explicit refresh.

Output actions require an explicitly injected adapter. Initial attempts require confirmation; reprints additionally require a reason and acknowledgement that duplicate paper may result. Unknown output remains blocked from automatic retry. Session changes redact dialogs, removing the screen closes its sensitive dialog, and adapter identity is checked immediately before emission after durable reservation. Repeated confirmation cannot spend one action twice.

Production integration remains intentionally incomplete:

- No public route or menu registers this screen.
- The production catalog provider is empty; no discovery is invoked.
- The production output provider is unavailable; no hardware adapter is installed.
- No existing receipt, kitchen printing, or legacy printer preference path is changed.
- Ordinary cashier/waiter job issuance is not wired. Its future authorization must use the trusted sale/ticket source and existing staff permissions; the manager-only prototype must not silently impose manager approval on ordinary printing.

Eleven fake-SQLite widget tests plus the eleven queue tests passed (22 total). Widget coverage includes explicit attempts/reprints, failed output, cancelled and failed route selection, session redaction, screen removal, adapter retirement after reservation, repeated confirmation, pagination, unavailable-adapter/staff denial, and narrow Arabic RTL at 2x text scale. SQL sentinel triggers verify that economic tables remain unchanged. Targeted analysis is clean.

These are isolated automated widget/service results, not packaged-native UI, hardware, paper-output, customer-data, or production acceptance. Actual receipt integration and hardware qualification are still pending.
