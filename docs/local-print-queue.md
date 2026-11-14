# Local printer routing and output audit foundation

This is hardware-unwired source, not an integrated cashier printing feature. It does not modify existing receipt paths or invoke a real printer. The ordinary cashier is not being changed to require a manager: this initial service is explicitly manager-controlled until role-scoped job integration is reviewed.

`LocalPrintQueue` receives an explicit local destination catalog and an injected output callback. Owner/manager route revisions separate cashier and kitchen destinations. Jobs freeze their original destination and payload; changing routes affects only future jobs. Missing destinations fail closed, never silently fall back across roles.

Every attempt is durably recorded before the callback. A callback error, crash or missing result leaves an unknown physical outcome. A successful callback is labelled `submitted_not_confirmed`, not proof of paper. There is no automatic dispatcher, retry, startup replay or exactly-once physical-output claim.

A further attempt requires the original attempt reference, an explicit possible-duplicate acknowledgement and a reason. The predecessor uniqueness rule prevents spending the same review twice. Current local role/session checks guard reservation and emission. Main-process same-database in-flight coordination is not a multi-computer or cross-process printing guarantee.

Review is paginated, so later queued/ambiguous work is not permanently hidden behind the first 200 records. Eleven fake SQLite tests cover role/routes, frozen destinations, reserve-before-output, session changes, duplicate prevention, explicit reprint review, file-database reopen and pagination. Independent source review approved this bounded contract. No UI, hardware adapter, real output, customer data or production acceptance is claimed yet.
