<p align="center">
  <img src="docs/readme-assets/product-icon.png" alt="Cave Restaurants icon" width="240">
</p>

<p align="center">
  Powered by&nbsp;
  <a href="https://cave.technology"><img src="docs/readme-assets/cave-mark.png" alt="Cave logo" height="22" align="middle"></a>
  &nbsp;<a href="https://cave.technology"><b>Cave</b></a>
</p>

<h1 align="center">Cave Restaurants</h1>

<p align="center"><strong>Keep the counter moving, even when the connection stops.</strong></p>

<p align="center">
  <img src="docs/readme-assets/stack.svg" alt="Project technology labels">
</p>

<p align="center">
  <a href="#status-and-verification">Release status</a> · <a href="#highlights">Highlights</a> · <a href="#get-started">Get started</a> · <a href="#project-map">Project map</a> · <a href="#engineering-reference">Engineering reference</a>
</p>

---

> **Independent Restaurants development snapshot, not a customer release.** Tables, local kitchen tickets and bills use the free offline checkout. Optional Cloud commercial source is integrated behind a closed default-disabled profile; live providers, updates and deployment targets remain inactive. Restaurant branding/screenshots inherited from POS are placeholders. See [bootstrap provenance and limits](RESTAURANTS_BOOTSTRAP.md).

<img src="docs/readme-assets/dashboard-sample.webp" alt="Cave Restaurants dashboard using synthetic sample shop data" width="860">

<sub>Existing application capture with synthetic sample data; not a live customer account.</sub>

## Highlights

| Focus | What is in the source |
| --- | --- |
| **Offline checkout** | Local SQLite data, staff access and point-of-sale workflows. |
| **Branded startup** | English/Arabic splash during local startup, with recoverable errors and the existing fullscreen preference. See [startup presentation](docs/startup-splash.md). |
| **Inventory controls** | Guided counts, local movement history, sync review and owner-recorded local returns. See [scope and backend limits](docs/inventory-management.md). |
| **Optional Cloud services** | Explicit Cave Accounts organization, plan/subscription, payment, renewal and history workflows, with target-bound private recovery. Default disabled; free offline operation stays independent. |
| **Desktop workflow** | Receipts, backups and release tooling for macOS, Windows and Linux. |

## Get started

```sh
flutter pub get
flutter run -d macos
# Or use the configured Windows / Linux target.
```

Local owner/staff access is separate from cloud sign-in. Platform toolchains are required; see the engineering reference below.

## Project map

| Location | Purpose |
| --- | --- |
| `lib/features/` | Checkout, catalog, reporting and settings |
| `lib/core/services/` | Local auth, cloud sync, licensing and secret storage |
| `website/` · `tool/` | Product website, update feed and installer tooling |

[Release guide](docs/RELEASING.md) · [Website](website/README.md) · [Customer display](docs/customer-display.md)

## Engineering reference

<details>
<summary><strong>Implementation, authentication, verification and release notes</strong></summary>

## Status and verification

As of the 25 October 2026 documentation review, the owner identifies **Cave Shops as the only deployed Cave product**. This repository contains desktop source, release tooling and a configured POS website. Historical release and workspace notes describe hosted artifacts/services; their current availability and installed-client state have not been independently verified here. Cave Marketing has not started; the POS product website in this repository is a separate existing component.

This review inspected committed source only. No application tests/builds, cloud writes, deployments or account changes were performed. Linked test/release records describe their original dates, not fresh verification.

## Authentication and offline operation

Tables, local kitchen tickets, cashier checkout, stock, receipts, returns and
backup/restore remain useful free offline workflows without an account, Cloud or
a subscription. Local staff use the existing hashed password/PIN or configured
open mode. The current free employee policy remains owner plus one employee;
this port does not invent a new paid boundary.

Cave Accounts is the sole online identity provider. Optional native commercial
source connects current organizations and exact product/installation-scoped
subscriptions, billing requests, explicit Whish checkout, reconciliation,
renewal, cancellation and history. Cloud owns commercial records; restaurant
operational data stays in this product's local database. Unsigned online status
is display-only, never a paid offline license.

The [closed Cloud profile](docs/cloud-qualified-release.md) defaults disabled;
beta and offline modes force it off. Qualification/release targets bind a
stable backend digest in both HTTP directions and every private write-intent
family. Source/evidence upgrades for the same target retain pending operation
IDs; another namespace cannot reuse them. Native grants target the public Cloud
origin. The managed Accounts receiver audience is a separate server backchannel.
No bearer grant, provider receipt or checkout URL is persisted in recovery.

The retained Shops protocol is isolated for synthetic compatibility tests; it
is not the Restaurants runtime or a shared production backend. No live Accounts
registration, merchant contract, customer deployment or installer is established
by source tests. See [commercial qualification](docs/commercial-integration-qualification.md)
and [port provenance](docs/commercial-component-port-provenance.json).

<details>
<summary>Historical inherited identity notes (not current runtime configuration)</summary>


**Current source:** local staff access uses password, PIN or the configured open mode. Passwords/PINs are hashed locally. Cloud email/password login and browser device pairing are separate from the local session. Pairing opens the Shops device-link page and receives a custom token for the existing Shops UID; it can use Cave Accounts when the web flow offers it. This does not make POS Accounts-only today.

Cloud Auth, Firestore and Storage use **`cave-shops`**. The `.firebaserc` project **`cave-restaurants`** is for the POS website; it is not a separate cloud user/data store for the till. Shops retains ownership, staff-role and plan authorization. Local SQLite IDs, pending sync records and signed licenses must remain valid through future sign-in changes.

**Target:** Cave Accounts owns cloud sign-in and account security; local staff access and offline checkout continue to work. Preserve existing product UIDs, shop links and pending work. Prove account switching, cancellation, recovery, session refresh/revocation and offline reconnection before removing any cloud login method. Accounts' optional offline-permission adapter is not currently integrated into this app.

`lib/core/services/secret_store.dart` prefers OS secure storage, but falls back to SQLite settings when it is unavailable; backup logic strips the token keys. Verify storage behavior on signed target-platform builds. Do not assume immediate central sign-out enforcement: the shared Shops authorization layer still has an integration gap.

The workspace data contract is `../shared/docs/shared-data-contract.md` (outside a standalone clone). Shared feature/navigation generators live in the Shops repository and expect the current sibling folder names. The app ID is `technology.cave.restaurants`; keep that, its signing identity and database/update compatibility independent of GitHub presentation changes.


</details>

## Website (pos.cave.technology)

- A complete deployable static website package is available under `website/`.
- It includes landing pages, legal pages, support page, and update feed endpoint (`website/updates/latest.json`).
- Deployment and release-feed instructions: [website README](website/README.md) and [release guide](docs/RELEASING.md).

## Supported Platforms

- macOS
- Windows
- Linux

## Versioning and Releases

- App version is defined in `pubspec.yaml` under `version`.
- Use semantic versioning:
	- Major: breaking changes
	- Minor: backward-compatible features
	- Patch: backward-compatible fixes
- Recommended release tag format: `vX.Y.Z`

Example:

- `version: 1.2.0+5` in `pubspec.yaml`
- release tag: `v1.2.0`

## Build and Package

### Prerequisites

- Flutter SDK (stable)
- Platform toolchains configured:
	- Xcode for macOS
	- Visual Studio Build Tools for Windows
	- GCC/CMake toolchain for Linux

### General Build

1. Install dependencies
	 - `flutter pub get`
2. Run static checks
	 - `flutter analyze`
3. Run tests
	 - `flutter test`

These commands are documented for development; they were not run during this review. Ordinary Flutter tests do not establish real cloud behavior. `test_live/cloud_e2e_test.dart` uses the real Shops backend and creates/cleans up accounts and data; it requires separate authorization and is not a harmless documentation check.

### macOS

- Build: `flutter build macos --release`
- Output app bundle under `build/macos/Build/Products/Release/`
- For customer distribution, sign and notarize the app or package in a DMG/PKG.

### Windows

- Build: `flutter build windows --release`
- Output under `build/windows/x64/runner/Release/`
- Distribute via signed installer (MSIX/EXE preferred).

### Linux

- Build: `flutter build linux --release`
- Output under `build/linux/x64/release/bundle/`
- Package as AppImage/DEB/RPM according to your target distro.

## Install and First Run

1. Install the app from a trusted release artifact.
2. Launch app.
3. Complete local owner setup or sign in using the configured local access mode.
4. Immediately review:
	 - Shop profile and base currency
	 - Backup destination and schedule
	 - User accounts and roles

## Updating the App

The implemented release scripts stage installers in `website/files/` and update `website/updates/latest.json` plus the downloads page. Installed apps read `https://disabled.invalid`; the current manifest uses product-domain download URLs. GitHub Releases was an earlier README recommendation, not the binding implemented by this feed.

Use `tool/build-macos-release.sh` and `tool/build-windows-release.ps1` as documented in the [release guide](docs/RELEASING.md). Unsigned beta and signed/notarized distribution have different requirements. Installers are Git-ignored; a website deployment must retain all referenced platform files. Preserve the feed URL and app identifiers during repository cleanup. Building, signing, publishing and deploying require separate release work and approval.

### Update Checklist

1. Back up data before upgrading.
2. Download installer/binary for the same platform.
3. Close app and install update.
4. Launch and verify:
	 - Login works
	 - Sales and products load
	 - Receipt printing works
	 - Backup runs successfully

## Backup and Restore

### Backup

- Open Settings > Backup & Restore.
- Configure destination and schedule.
- Create manual backup before upgrades.

### Restore

- Open Settings > Backup & Restore.
- Select backup archive and confirm restore.
- Validate restored data by checking products, customers, and recent sales.

## Troubleshooting

### App does not start

- Run from terminal to capture logs:
	- `flutter run -d macos`
	- `flutter run -d windows`
	- `flutter run -d linux`

### Backup preview/open fails

- Ensure backup files are readable by the current OS user.
- Prefer app-owned directories for backup storage.
- Retry by selecting local `.db` or `.zip` backup files.

### Version shown in UI is wrong

- Confirm `version` in `pubspec.yaml` is updated.
- Rebuild release artifacts after version change.

### Icon or branding changes do not appear

- Regenerate launcher icons:
	- `dart run flutter_launcher_icons`
- Rebuild and reinstall app.

## Release Notes Template

For each release, document:

- Version and date
- New features
- Fixes
- Database migration notes (if any)
- Upgrade instructions

## Security and Access Recovery (Operational)

- Keep at least one owner account active.
- Keep regular encrypted backups.
- Define an internal credential recovery SOP:
	- identity verification
	- controlled reset action
	- post-reset forced password change

- Keep cloud secrets and customer databases/backups out of source control. Test restore and pending-work ownership before a release or identity transition.
- Preserve Cave branding, bundled fonts and third-party notices. Repository visibility does not itself grant redistribution rights; review asset licenses and installer signing before distribution.

</details>

<sub>Documentation artwork: [source and usage notice](docs/readme-assets/NOTICE.md). Website links were checked anonymously; reachability does not verify sign-in, a deployed revision or release readiness.</sub>
