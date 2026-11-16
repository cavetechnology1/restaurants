# Desktop custody and offline anti-rollback assessment

Research date: 2026-11-16. Proposal only; no keys, OS permissions, platform plugin,
registration, provider or runtime activation has been installed or configured.

## Concrete proposed implementation

Windows: a narrow native bridge using user-scoped CryptProtectData/UnprotectData,
app-private files, atomic serialized writes and no LOCAL_MACHINE sharing. DPAPI
protects confidentiality/integrity and normally binds to user/computer; roaming
profiles are a documented exception. It does not establish a monotonic ledger.
[Microsoft DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata)

macOS: non-synchronizing Data Protection Keychain, explicit accessibility class
and app access control. ThisDeviceOnly is incompatible with synchronization;
macOS accessibility behavior requires the Data Protection keychain or syncing.
Use Data Protection, not syncing. Hardware-supported device identity may use a
Secure Enclave-generated P-256 key. This is separate from the public Ed25519
license-verification key; do not change the signed license algorithm to match it.
[Apple accessibility](https://developer.apple.com/documentation/security/ksecattraccessible)
[Apple Secure Enclave](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave)

Neither design by itself satisfies the existing trusted anti-rollback backend
contract. A valid old encrypted record can be authentic but stale. Hardware key
custody does not automatically provide arbitrary application counters or trusted
elapsed license time. TPM low-level commands also have Windows policy/platform
restrictions; do not bypass policy or assume every customer PC exposes a safe
counter. No supported cross-platform arbitrary monotonic counter was qualified.
[Microsoft command blocking](https://learn.microsoft.com/en-us/windows/win32/tbs/command-blocking)

Recommended split: implement OS custody as a separately named capability, never
silently advertise it as the trusted anti-rollback backend. Keep server-authoritative
installation incarnation/revision; require explicit authenticated recovery for lost
keys/state/reinstall. Do not automatically reset revision or delete customer data.
Use a reviewed paid offline lease policy, with current-process monotonic elapsed
checks and persisted observed high-water as defense-in-depth, not absolute proof.
If strict rollback resistance is mandatory, require renewed online authority when
restart/restore leaves time/state uncertain; offline free remains unaffected.

## Threat and cost boundaries

Local administrators or modified executables can bypass local checks; a complete
OS snapshot can restore authentic old state. This is an architectural limitation,
not fixed by adding an encrypted JSON file. Locked/unavailable keychains, restored
backups, account changes and TPM resets must deny paid expansion or request recovery,
never erase sales/dues or prevent the free local sale path.

Built-in OS primitives need no new paid storage service. Existing Cloud refreshes
may consume metered resources; zero operational cost cannot be promised.

## Owner decisions genuinely needed

- Maximum paid offline duration/grace and what paid-only operations do on expiry.
- Accept ordinary-device anti-tamper limits, or require online recovery after restart
  when stronger assurance is unavailable. Do not apply that requirement to free POS.
- Device replacement/reinstall license recovery and supported hardware/OS floor.

No full E2E, Windows native bridge test, real Keychain access, process-crash test,
VM snapshot restore or hardware anti-rollback qualification was performed here.
