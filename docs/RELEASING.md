# Releasing Cave Restaurants

Both platforms are released the same way: a script builds the installer, stages
it in `website/files/`, and updates the download page and the update feed
(`website/updates/latest.json`). Then you commit and deploy the website.

- Version: `version:` in `pubspec.yaml` (for example `1.2.0+3`; the part before
  the `+` is what the scripts and the update check use).
- Host: Firebase Hosting, project `cave-restaurants` (`pos.cave.technology`). The
  installers are served from `https://disabled.invalid`.
- The installers themselves are git-ignored (`website/files/*.exe|dmg|zip`);
  they only exist on the machine that built them until you deploy.
- Identifiers: app ID `technology.cave.restaurants`, company `Cave`, product `Cave Restaurants`.
  The database file is `cave_restaurants.db` (an older `pos_desktop.db` is renamed on
  first launch, and older backups still restore).

## Before any release

1. `git pull`, then `flutter pub get` and `flutter analyze`.
2. `flutter test` (about 5 minutes).
3. Bump `version:` in `pubspec.yaml` and commit.

## Windows (done on a Windows PC)

Needs Flutter and Inno Setup 6
(`winget install -e --id JRSoftware.InnoSetup --source winget`).

```powershell
powershell -File tool\build-windows-release.ps1
```

This builds `build\windows\x64\runner\Release`, compiles
`windows\installer\cave_restaurants.iss` into `build\installer\`, stages
`website\files\CavePOS-<version>-beta-windows-x64-setup.exe`, and updates the
page and feed.

- The installer installs per user (no admin rights) with AppId
  `technology.cave.restaurants`. `windows\installer\cave_restaurants_setup.ico` is a classic BMP
  icon built from the Cave Restaurants artwork. Do not point `SetupIconFile` at
  `windows\runner\resources\app_icon.ico`: its PNG-compressed entries make
  Inno Setup's installer fail to start.
- The installer is **not code-signed**, so Windows SmartScreen shows "Windows
  protected your PC" (More info, then Run anyway). The downloads page says so.
  Signing needs a certificate (Azure Trusted Signing or an OV/EV certificate).

## macOS (done on a Mac)

Needs a Mac with Xcode (and its command line tools), CocoaPods, Flutter, and
Node.js for the Firebase CLI. Minimum supported macOS is 12.

```bash
git pull
flutter pub get
tool/build-macos-release.sh                 # unsigned beta DMG
```

For a signed, notarized DMG (no Gatekeeper warning) you need an Apple Developer
ID. One time:

```bash
xcrun notarytool store-credentials cave-notary \
  --apple-id <apple-id> --team-id <TEAMID> --password <app-specific-password>
```

then:

```bash
SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
NOTARY_PROFILE=cave-notary \
tool/build-macos-release.sh
```

The script builds `build/macos/Build/Products/Release/Cave Restaurants.app` (a
universal Apple Silicon and Intel build), signs it with the hardened runtime and
`macos/Runner/Release.entitlements`, wraps it in
`CavePOS-<version>-beta-macos.dmg`, notarizes and staples it, stages it in
`website/files/`, and updates the page and feed.

Without `SIGN_IDENTITY`, the app is not signed with an Apple distribution
identity or notarized. Gatekeeper may warn or block installation; do not promise
that a particular opening method works. Test the intended macOS versions and
make the limitation clear before offering the manual beta.

The script also changes the shared update-feed version and can fetch other
installers. Do not run it for a Mac-only manual beta that must preserve the
Windows download and shared update feed. Build and review that candidate
separately, then stage its distinct download with explicit beta warnings.

Already prepared for the Mac build (checked from Windows, not run on a Mac):

- Bundle ID `technology.cave.restaurants` (matches `macos/Runner/GoogleService-Info.plist`).
- App icon is the Cave Restaurants icon; name `Cave Restaurants`; copyright `Cave`.
- `Release.entitlements`: sandbox, outgoing network, **incoming network** (the
  customer display runs a small LAN server), file access and printing.
- The update check hands macOS the `download_url_macos` link from the feed.

First things to check on the Mac: the build succeeds (`pod install` runs
automatically), the app opens, a sale can be completed and printed, backup and
restore work, the customer display connects from another device, and if you
upgrade over a 1.0.0 beta, the existing shop data is still there.

## Publish

Windows and macOS can be built on different machines. A hosting deploy replaces
the whole site, so each script also downloads the other platform's installer from
the live site if it is not on that machine (the feed says which). The scripts only touch
their own platform's link, so build one, commit, then build the other on top.
Commit the `website/` changes (not the installers), then:

```bash
firebase deploy --only hosting --project cave-restaurants
```

Verify afterwards:

- `https://disabled.invalid` shows the new version and
  the platform links.
- Each installer downloads, and its SHA-256 matches the one on the downloads page.
