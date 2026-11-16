# Device-scoped trusted license state contract (unmounted)

`DeviceScopedCloudLicenseStateStore` adapts a separately supplied trusted platform
backend to the v2 verifier. With no backend it denies paid checks; free offline
checks never access it. It supplies no file store, key, OS entitlement, provisioning,
reset or reinstall recovery mechanism.

The runtime pins the exact license scope and a trusted device-incarnation value.
A reinstall cannot invent a fresh incarnation or virgin record. A separately
reviewed provisioning/recovery authority must restore or issue the binding.
Backend reads and CAS must enforce that binding, authenticate records, compare the
entire expected record atomically, and acknowledge only durable completion. A plain
SQLite/file/keychain blob alone does not prove monotonic anti-rollback custody.

The wrapper validates record shape, exact scope/incarnation, monotonic version,
revision/digest and clock, sticky revocation and exact CAS receipts. It remembers
an in-instance floor, rejects concurrent calls while work is outstanding, and
checks current context again after asynchronous work. Exceptions/unknown results
deny paid use; a lost commit reply is recovered by reading, never by reset.
A restarted wrapper can read the same injected backend in synthetic tests, but
this does NOT qualify real OS persistence, process crash or restored backups.

The existing v2 verifier's post-CAS clock observation remains only instance-sticky.
This wrapper does not solve durable observation fencing across restart. Production
needs a trusted clock/checkpoint protocol that durably records observations without
an endless read-clock/write-clock loop or claiming an ordinary wall clock is trusted.
No production anti-rollback guarantee or paid activation is claimed.

Remaining action integration: customer display owns long-lived windows/LAN outputs;
loyalty participates in checkout; legacy sync uses unrelated network credentials.
Their legacy UI flags are not approved Cloud capability mappings. Do not enable
those paths from a guessed key. The existing `canUseCloudPaidFeature` seam is the
explicit, freshly verified decision point for a reviewed caller mapping. A display
recheck/close policy and checkout boundary must be agreed before mounting it; local
restaurant printing/tables and existing sales must not be interrupted as side effects.
