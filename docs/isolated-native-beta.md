# Isolated normal-app beta contract

This is source infrastructure, not a native acceptance record or a released
artifact. No beta build, launch, package, upload or production-data access is
established by these tests.

## Explicit channel

`CAVE_ISOLATED_BETA` defaults to false. The normal `lib/main.dart` app and
business services remain in use. The explicit beta identity is
`technology.cave.restaurants.beta`, named **Cave Restaurants Beta**. `Beta.xcconfig` selects the explicit beta identity and uses build-only
`CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` for applicable beta targets. It does not
select itself, change canonical configs/entitlement files, alter macOS security
policy or change existing Cloud/payment/ingredient flags. The final beta artifact
still requires its own signature/entitlement inspection.
The existing canonical packager is not a beta-flavor packager and must not be
weakened to accept this identity.

On macOS, a small local Flutter plugin reports only `Bundle.main` metadata. It is
registered in the main and secondary engines. Normal startup verifies the exact
compiled channel identity before locale lookup, SQLite/restore or vault access.
Both mismatches fail: beta define with canonical identity, and beta identity
without beta define. An unavailable or hung identity channel stops macOS startup (the native call
has a three-second timeout).
The existing login/sidebar/account version label carries an Isolated Beta marker
only in beta. Receipts, business data and canonical labels are not relabeled.
After positive canonical identity proof, the existing canonical version/name
label fallback remains unchanged. Other canonical platforms keep their old path.
Beta requires its exact name and populated, non-unknown native version/build.
It does not compare against an expected version/build at bootstrap; the later
packaging manifest binds those exact values. Unknown metadata cannot fall back
to a production backup identity.

## Persistent private data

A noncreating native Foundation/Bundle candidate is the sole beta root authority.
The old eagerly-creating support getter is never called in beta. After validation,
a private provider supplies the defaults. The root must be absolute, canonical,
unlinked and
end in `Library/Application Support/technology.cave.restaurants.beta`. It is not supplied
through HOME, a CLI path or a preference. An empty root receives an exclusive
`.isolated-beta-owner.json`; existing nonempty unmarked or incorrectly marked
roots are refused without adoption. The marker persists across app versions. Existing owned roots are fully checked
for data/path/journal refusal before any private child directory is added.
Support/cache/tmp/documents/exports defaults resolve beneath that root.

Database, WAL, SHM, rollback-journal, restore-marker/work and backup links are
refused before the relevant database/recovery access. The Restaurants beta never adopts a POS database or locale. Refusal is not repair or deletion. These
guards do not defend against a malicious same-user administrator racing every
filesystem operation.

Both direct native credential gateways use the beta service
`technology.cave.restaurants.beta.vault.v1`, with separate beta-prefixed SecretStore and
Accounts keys. No canonical service/key fallback is attempted. Existing
production service/options/keys remain unchanged. Direct beta vault operations
before readiness fail without native dispatch. Outbound dart:io HttpClient construction is denied and counted
in beta; raw sockets/DNS, inbound HttpServer listeners, native plugins and
external browsers are outside that HTTP interception. Native acceptance keeps
LAN display, browser/account and printer/provider routes off.

## Backup channel

Beta inner metadata, outer archive format and publication directory namespace are
distinct from production. Production rejects beta markers without an expanded
allowlist. Beta rejects canonical, foreign and unidentified input, legacy aliases
and flat legacy autodiscovery. Only a private just-created live-data snapshot
can receive a missing beta marker; public stamping cannot adopt an unmarked input.
Input/destination/worker paths must remain owned and unlinked. Worker isolates
independently revalidate their transferred root and paths. Backup staging is
private; package metadata failure cannot silently label beta data as production.

## Deliberately limited I/O claim

Path-provider defaults are not a universal filesystem jail. Existing explicit
CSV save/import, image picker, backup/history export, URL launcher and native
print APIs can return or act on user-selected external targets. This phase does
not claim those routes are all redirected. Native acceptance must use only owned
synthetic destinations, reject unknown/symlinked destructive targets, never open
canonical customer inputs, and never submit a real printer/provider action.
No OS network, keychain, Gatekeeper, quarantine or permission setting is changed.
Actual signed-entitlement/native-plugin behavior remains to be qualified.

## Synthetic checks and later native acceptance

Run the eight `test/isolated_beta_*_test.dart` files in both default mode and with
`--dart-define=CAVE_ISOLATED_BETA=true`, alongside unchanged canonical regressions.
All fixtures, credential canaries and canonical siblings are owned synthetic data.
Bootstrap reset/database close-reopen proves the persistent namespace contract,
not a native process quit/relaunch, installer, crash or hardware power cut.

After independent source review, a separately reviewed packaging lane must bind a
fresh artifact to its exact clean commit, flags, bundle ID/version, architecture,
minimum OS, actual signature/entitlement inspection and native acceptance evidence.
Native first-run/sale/return, full quit/relaunch, owned historical upgrade and
backup/restore tests remain required on the exact beta artifact.

The eventual artifact manifest must record archive size/SHA-256, bundle manifest
hash, source revision, toolchain, build channel/flags, inspected entitlements,
architectures and acceptance references. Explicitly distinguish ad-hoc signature
integrity from Developer-ID signing and notarization. Unsigned/not-notarized
status may cause Gatekeeper refusal and is not runtime qualification.

A source push is not an uploaded release. Only actual verified artifacts may be
attached to an authorized GitHub prerelease, with checksums/manifests and exact
commit provenance; verify uploaded/downloaded bytes before sharing links. No
placeholder release or deployment is authorized by this document. The coordinator
owns GitHub release delivery and Obsidian updates.


## Recovery refusal is preservation, not a repair UI

The beta checks every restore entry and artifact type before recovery mutates
anything. Empty/duplicate/incomplete entries, absent work directories and
ambiguous states are refused with an exception during prepare(), before the
normal splash. No actionable recovery screen is implemented or claimed.
Artifacts remain for review; this is not a guessed repair.

Version-1 journals do not record rollback progress. A crash partway through
rollback can be indistinguishable from a malformed journal. Those ambiguous
states stop without deleting DB/sidecars/journal/work. Valid forward states
emitted around the install renames can roll back. Crash-during-rollback
availability and its actual native failure UX remain unqualified.

Customer-display automatic promo deletion is limited to owned promo assets in
the private customer_display directory. This does not turn unrelated
user-selected read/export routes into a universal filesystem jail.

## Beta compile-input refusal

Beta refuses online/QA opt-ins before identity/path/vault dispatch:
CAVE_ACCOUNTS_ENABLED, CAVE_POS_CANONICAL_PROFILE_ENABLED,
CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED, CAVE_POS_LEGACY_SHOPS_ENABLED,
CAVE_NATIVE_CLOUD_SETUP_ENABLED, CAVE_POS_RESTAURANT_ENABLED, CAVE_POS_QA,
CAVE_NATIVE_INGREDIENT_RESTART_QA and CAVE_QA_INGREDIENT_ACTIVATION.
These checks do not change canonical flag behavior and are not a claim that
HttpClient interception covers arbitrary native/raw-network APIs. The dedicated
runtime negative test is run with each incompatible input separately.

Persisted promo paths are not fresh picker consent. Beta excludes unowned, linked
or non-promo paths before constructing FileImage or forwarding display/LAN
configuration, while retaining the saved preference for review. Local receipt
fallbacks preflight their parent and both output paths before any mkdir/write.

The native acceptance lane keeps LAN listeners off and uses owned synthetic
non-promo logos, product pictures and QR assets. Those other persisted asset
readers are inventoried but are not claimed to be a universal read jail in this
batch. The receipt writer also refuses an early beta call before even obtaining
a support path; no old eager provider is invoked before beta readiness.

## Synthetic acceptance: local receipt files, not printer acceptance

The isolated beta receipt route retains the real receipt PDF renderer and guarded
local PDF/PNG output. It branches before printer enumeration and never falls
through to a printer job or OS print dialog if saving fails. Native PDF
rasterization is still used for the local PNG; it is not a printer submission.
Local receipt success proves neither paper nor printer compatibility.

Legacy kitchen ticket output may generate local files but must not report a
physical submission. Restaurants' exact-device adapter refuses the beta route
before plugin capabilities, catalog or output; the real kitchen action leaves
the durable job queued with an explicit no-submission notice. Chef-board/send/
cook acceptance is separate from physical print-attempt qualification. A local
preview/export must not create a print-attempt row or mark it submitted/failed.

This is not a universal printer sandbox. Native acceptance must not open the
Hardware printer settings (which directly enumerate on load), printer discovery,
barcode-label printing, manual statements, shift/test-page printing, backup
history PDF printing, maintenance/archive printing or subscription PDF printing.
Those routes remain outside this narrow beta guard. Do not submit any real
printer/provider action. Physical printer behavior and those controls remain
unqualified.

The **Close Shift** action is explicitly excluded, not just a separate shift-report
print control: both real Close Shift handlers automatically call
`printShiftReport` after committing. For native acceptance, quit and reopen the app
**without closing the shift**. Do not open Hardware printer settings or printer
discovery.

Returns are tested as real local credit-note/stock operations; no
automatic native return-print path is claimed.

The canonical native-channel test canary proves printer-method dispatch and a
synthetic completion acknowledgment, not macOS FFI document transfer. The pinned
plugin's onLayout native FFI symbol is absent from flutter_tester; no FFI symbol
is fabricated. Beta tests separately inspect the real generated PDF submitted
to rasterPdf and use synthetic RGBA to exercise real PdfRaster PNG encoding.
Real native PDF rasterization/transfer remains a later artifact-bound check.
