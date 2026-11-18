# Isolated macOS beta candidate tool

`tool/isolated_beta_macos.py --source-revision <exact-reviewed-commit>` is a
separate build-and-inspect candidate tool. It never launches, installs, signs,
notarizes, alters quarantine, creates a ZIP, grants acceptance, uploads or releases.
Existing canonical packagers and native configurations remain unchanged. A source
review and passing fake tests do not authorize using a dirty worktree or establish
that a real build will pass.

## Preconditions and preserved outputs

Use a newly created clean, independently reviewed **detached** checkout containing the full
beta changes. The tool refuses unexpected revision, dirty/untracked source,
missing tracked lock/config inputs, any preexisting ignored files, existing native build or candidate output,
linked/dangling ancestors and concurrent locks. It checks the Git top-level path,
requires a linked worktree .git file, and refuses sparse/hidden-index states.
This is a verifiable initially empty generated-input state, not a claim to know
when a person created the checkout. It requires **5 GiB free**, both
initially and after preparation. This is a starting/preparation threshold, not a
continuous disk-space reservation. It never cleans unrelated files or previous
artifacts. Current low disk capacity can therefore remain an explicit blocker.
A failed run retains its new native tree/candidate diagnostics; inspect them and
use a fresh checkout for another attempt, not an automatic cleanup/retry.

The child environment is minimal and explicitly constructed, not forwarded.
HOME comes from OS account metadata; Git system/global configuration is disabled,
locale/temp/Xcode selection are fixed and tool commands use trusted absolute paths.
Inherited PATH, shell, proxy and arbitrary cache/compiler settings are not passed.
The default `--environment-profile strict` refuses protected Git/compiler overrides,
including empty values. The closed CLI/API profile choice also supports an explicit
`--environment-profile managed-build`: only CPATH, LIBRARY_PATH, SDKROOT and
GIT_PAGER may be discarded by name. Their values are never read, forwarded or
logged. The child environment, trusted commands and app flags remain unchanged.
The candidate records only the selected profile and sorted discarded key names.
For the approved managed host, invoke
`tool/isolated_beta_macos.py --source-revision <exact-reviewed-commit> --environment-profile managed-build`.
The actual invocation still examines `os.environ`; it does not supply an empty or
pre-sanitized environment. Unknown profiles fail. GIT_SSH_COMMAND and every other
protected override, including empty FLUTTER_XCODE_* values, XCODE_XCCONFIG_FILE,
DART_DEFINES, LUCI_CI and CI, still stop before any command under either profile.
Never remove protected variables to make a run pass. Neither profile changes OS,
sandbox or network policy. No arbitrary command arguments are forwarded.
Tool locations/hashes are recorded and rechecked.

Sparse checkout/index checks use only effective `git config --includes --type=bool
--get` probes for core.sparseCheckout and index.sparse. Global/system config remains
disabled; local/includes/worktree precedence is respected. No broad config dump
is collected. Exact binary true/false/absent results are accepted; invalid or
unreadable results fail with sanitized status, without raw values or diagnostics.
The selected SDK is the actual qualification SDK at the Homebrew Caskroom path
whose directory is named 3.29.3 but whose verified version is **Flutter 3.47.6 /
Dart 3.13.5**, with explicitly pinned framework/engine revisions. The separate
Development/flutter installation is not selected. An SDK update requires a new
review of this pin and its generated metadata contract. In particular --ci is unsupported: the installed
Flutter CI path can disable sandbox entitlements. Default Flutter build directory
is required without changing global config.

The process-local XCODE_XCCONFIG_FILE points to the exact tracked Beta.xcconfig,
whose only accepted assignments are the product-specific name and ID variables
and the separately authorized beta-only CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO.
Canonical project/configuration and explicit entitlement files remain unchanged.
The normal lib/main.dart entrypoint uses explicit isolated-beta intent, source
version/build, CAVE_ISOLATED_BETA=true and all nine incompatible flags=false.
No old acceptance digest is embedded or reused.

## Preparation and inspection

The tool uses `flutter pub get --offline` from the clean detached tree, rather
than copying package configuration from another checkout. Missing cached packages
fail without an online pub fallback. This does not promise global offline
building: Flutter cache/update checks and CocoaPods may still use network. No
network setting is altered. After preparation, ignored files may appear
only in .dart_tool, macos/Flutter/ephemeral, macos/Pods, build, the exact
.flutter-plugins-dependencies file, or the bounded platform outputs below. Unexpected ignored paths fail closed. This
bounds source preparation; it is not hermetic dependency attestation or protection
against a malicious actor modifying shared caches during the build.

The installed Flutter source supports `build macos --config-only`. This runs
project migration and CocoaPods preparation without compiling the application.
Any tracked source/Podfile.lock drift stops before compilation; it must be reviewed
and committed separately, followed by a fresh candidate. There is no checksum-only
exception or restoration of an old lock to hide generated changes. The actual
Pods/Manifest.lock must match. The same checks repeat after compilation. Generated source/entrypoint/defines
and ignored-output inventory are validated after config-only, before compilation.
Preparation must not already have produced the target app. The six exact
framework metadata defines are checked against the pinned Flutter version output.
The two additional automatic FLUTTER_BUILD_NAME/FLUTTER_BUILD_NUMBER defines must
match the exact source version/build supplied on the CLI. Both groups are recorded
separately from app flags; unknown/duplicate/missing keys fail. The pinned SDK can
also add default-flavor or enabled runtime-feature metadata; neither is qualified
for this lane, and both are refused rather than opportunistically allowed.

Inspection checks generated source/entrypoint/defines/version/output, exact beta
bundle/executable identity including CFBundleDisplayName precedence, and
refuses localized InfoPlist.strings overrides pending separate review. Signature
identity and actual entitlements are inspected separately for arm64 and x86_64,
plus deep strict signature integrity across the bundle. Actual entitlements must equal the tracked release entitlement input,
including sandbox=true. Unexpected added entitlements stop the lane for review;
the tool does not normalize or change signing to make it pass. Every detected
Mach-O component must have arm64+x86_64. Each named slice is queried separately
and must have exactly one recognized macOS deployment command no newer
than the declared, currently reviewed macOS 12.0 minimum. Unrecognized metadata
fails closed rather than claiming support. These checks have not yet been
qualified against a real beta build.

The deterministic bundle manifest includes regular-file hashes, sizes, modes,
directory modes and internal symlink targets. Absolute, escaping/dangling links and special
files are refused; standard relative internal framework links are preserved. A second manifest proves the bundle did not change during
inspection. Toolchain output, exact command/defines, source tree/input hashes,
generated configuration and Pods manifest hash are recorded. The complete
candidate.json is published with a no-clobber hard link **last**, after required
diagnostics and owned lock cleanup. Diagnostic failure cannot publish success. It says
`inspected-candidate-not-accepted`; a partial or missing record is not success.
Commands/outputs, when successfully recorded, remain only under this invocation's created candidate
folder; failed early runs may leave incomplete diagnostics but never acceptance. These local records are provenance bookkeeping, not cryptographic
attestation or proof that evidence is true. The guards target accidental aliasing
and concurrency, not a malicious same-user administrator racing filesystem calls.

## Still required before distribution

- Review and qualify this source and the complete beta application source.
- Resolve capacity, tracked lock/migration differences or native inspection
  failures without relaxing gates or changing production identities.
- Run first-use/sale/return/quit-reopen/upgrade/backup/restore and secondary-window
  native acceptance with owned synthetic records and no real printers/providers.
- Bind independent acceptance to these exact source/flags/bundle bytes. Rehash
  after acceptance; altered bytes require a new candidate and renewed checks.
- Implement/review a separate no-rebuild archive/publish lane. It must reject
  non-beta/validation intent, missing/stale acceptance and changed bytes; archive
  the same accepted application, validate ZIP contents and no-clobber publication,
  then verify GitHub prerelease uploaded/downloaded bytes and checksums.

The wrapper never issues a signing command; the existing Xcode build process
may perform its configured ad-hoc signing. Apart from the explicitly reviewed
beta-only base-injection assignment below, no canonical settings, explicit
entitlement files or other signing inputs are changed to make inspection pass. Ad-hoc integrity is not Developer ID signing or notarization. Gatekeeper may
refuse distribution. This tool does not run or bypass Gatekeeper, and successful
inspection is not an installation or usability claim.

## Fake orchestration tests only

`python3 -m unittest discover -s tool -p test_isolated_beta_macos.py` uses temporary
synthetic files and a fake command runner. A patched subprocess runner raises if
any real command is attempted. The tiny Mach-O-tagged fixture files are not apps
and are never executed. Tests cover refusal/preservation and successful metadata
orchestration, not actual compiler, signature, entitlement, architecture or native
runtime acceptance. No Flutter SDK lane is consumed by these Python tests.

These new Python tests are a separate explicit command, not already wired into
existing CI/check_all_modes. Their passes are not a CI-green or native-build claim.

Native component minimum OS values are recorded per named architecture and
compared with the advertised app minimum. Different architecture minima are not
conflated; the tool never rewrites targets or Info.plist. Metadata inspection does
not establish runtime qualification on either architecture.

## Beta-only base-entitlement hardening

The installed Xcode CoreBuildSystem specification declares
CODE_SIGN_INJECT_BASE_ENTITLEMENTS default YES. Its macOS BaseEntitlements.plist
contains get-task-allow=true. The retained owned f303e306 validation build's
Release .xcent is exactly its tracked release entitlements plus that dictionary;
no original entitlement values differ. This supports the explanation of the
prior overlay, but does not prove a new beta's signed entitlements.

Only Beta.xcconfig sets CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO. Because the explicit
xcconfig applies to the invocation's targets, this disables that base injection
for this beta build, not canonical builds or OS settings. It grants no new
entitlement, strips no built signature and does not enable hardened runtime.
After configuration preparation, the tool runs the installed Xcode's documented
non-build -showBuildSettings for Runner/Release with the fixed
generic/platform=macOS destination used by the pinned Flutter release compile,
and verifies effective beta
identity, source root, release entitlement input, ad-hoc identity and injection=NO.
Missing/unexpected/ambiguous settings stop before costly compilation; the settings
are checked again afterward. Actual signed entitlements must still exactly match
the tracked release input independently in both architectures. No debugger
entitlement exception is accepted. This source/mock evidence is not a real beta
build or confirmation that Xcode obeyed the setting in a distributable artifact.

## Cross-platform outputs from offline pub preparation

Pinned Flutter packages.dart:409 calls project.dart:388–400 regeneration for
existing platforms. Android local properties and registrants, iOS configuration,
registrants and three debugger/native integration helpers are generated even
before the macOS config-only step. The saved first-run inventory strongly
supports this explanation for its refusal; the exact exception was not retained.

The nine exact paths in GENERATED_PLATFORM_FILES must be ordinary files with
nonlinked ancestors. No whole Android/iOS platform or ephemeral prefix is allowed.
Linux/Windows permit only immediate symlinks under flutter/ephemeral/.plugin_symlinks,
with unique valid names and literal targets matching their platform entries in
the generated dependency descriptor. Duplicate JSON keys/names, malformed paths,
missing targets and neighboring files are refused. Each link must also match a
unique package_config root and a package name in the unchanged reviewed lock.
After pub, nonmac file hashes/modes and link targets/modes are frozen and rechecked
after config-only and compilation; additions, deletions or changes stop the lane. SDK flutter_plugins.dart:
1178–1207 and 1254–1282 define those plugin links.

This is output-shape validation, not hermetic cache/dependency attestation. The
descriptor and external plugin targets are generated/cache inputs, not trusted
source provenance merely because they agree. Initial ignored-input refusal,
tracked-source and locked-input checks remain unchanged.
