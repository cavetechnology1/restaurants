# Desktop updates: verified metadata and manual installation

Source standard, 2026-11-20. This does not publish a feed, distribute an installer,
create a signing key or qualify production code signing. Core offline operations
remain available when update authority is missing, the network fails, a manifest
is rejected or an update is marked required.

## Default behavior and existing releases

The new consumer requires a pinned Ed25519 public release key. No release key is
configured in source. It returns `unavailable` without an HTTP request when trust
is absent; it must never describe that result as “up to date.” Restaurants also
has no configured feed. POS preserves its historical first-party feed URL and
unsigned `website/updates/latest.json` as historical publication source. The new
consumer does not consume that unsigned format. POS Settings provides a fixed
ordinary link to the official downloads page, without a verified-update claim.
Do not copy old beta availability statements into a new release manifest.

## Separate channels and exact builds

A release build explicitly configures `CAVE_POS_UPDATE_CHANNEL` or
`CAVE_RESTAURANTS_UPDATE_CHANNEL` to `beta` or `stable` (default `beta`). Only that
channel is accepted; a stable-channel manifest cannot contain a prerelease.
Versions use strict `major.minor.patch[-prerelease]` SemVer precedence followed by
one numeric Flutter build number. Both `1.2.1+5` → `1.2.1+6` and
`1.2.1-beta.2` → `1.2.1-beta.11` are ordered correctly. Non-numeric build metadata,
leading zeroes, malformed versions and conflicting embedded/separate builds are
rejected. A lower/equal release does not offer an installer. Skipped update IDs
include the build, so skipping one build does not suppress its successor.

## Signed release envelope

Compile-time public configuration uses the product's prefix:

- `CAVE_POS_UPDATE_MANIFEST_URL` / `CAVE_RESTAURANTS_UPDATE_MANIFEST_URL`
- `CAVE_POS_UPDATE_KEY_ID` / `CAVE_RESTAURANTS_UPDATE_KEY_ID`
- `CAVE_POS_UPDATE_PUBLIC_KEY` / `CAVE_RESTAURANTS_UPDATE_PUBLIC_KEY`

The public key is the 32-byte Ed25519 public key encoded as unpadded base64url.
These fields contain public verification material only. Private release-signing
material never belongs in the app, this repository, its backups or the vault.
Selecting real trust and publishing remains a separate reviewed release action.
The contract supports an injected public-key map for qualified future rotation;
production build wiring currently pins one key, without remote key discovery.

An envelope has exactly `algorithm`, `keyId`, `payload`, `signature`.
`algorithm` is `Ed25519`; payload and signature are canonical unpadded base64url.
The signed bytes are UTF-8:

```
CaveDesktopUpdate/v1<NUL><keyId><NUL><encoded payload>
```

The decoded payload is compact UTF-8 JSON (`jsonEncode` round-trip exact, without
whitespace or duplicate keys) with exactly these fields:

| Field | Meaning |
| --- | --- |
| `schema` | Integer `1` |
| `product` | `cave-pos` or `cave-restaurants`, matching the app |
| `channel` | Exactly the configured `beta` or `stable` |
| `version`, `build` | Strict release version and integer build |
| `minVersion`, `minBuild` | Minimum supported release, no newer than this release |
| `publishedAt`, `expiresAt` | UTC epoch milliseconds, lifetime at most 30 days |
| `notes` | Release notes, at most 4,000 characters |
| `artifacts` | Nonempty map of `macos`, `windows`, `linux` artifact records |

Every artifact has exactly `url`, `size`, `sha256`. Size is a positive byte count
up to 2,147,483,647; hash is 64 lowercase hexadecimal SHA-256 characters. Artifact
URLs are HTTPS on the manifest's exact origin, without credentials, query strings
or fragments. No cross-origin CDN, redirect or alternate port is silently trusted.
No artifact for the current platform means `unavailable`, rather than “up to date.”
HTTP redirects, non-200 responses, malformed/oversized (>200,000-byte) responses,
unknown keys/fields, foreign products/channels, stale releases and invalid
signatures fail closed. Requests and response reads have bounded timeouts.
Publication may be up to five minutes ahead of the local clock. This is a freshness
screen, not a trusted-time or whole-machine rollback guarantee.

## Download and verification workflow

The update screen opens the exact authenticated artifact URL in the browser.
It keeps the release dialog available so the user can choose **Verify downloaded
installer** afterwards. The selected regular file is streamed through SHA-256 and
compared with the signed hash and exact size. Links, unreadable files and altered
bytes are refused. Nothing opens, executes, installs, deletes or replaces the
selected file. A checksum match authenticates those bytes against the release
metadata; OS code signing/notarization remains an independent distribution gate.

The update service does not persist manifest authority or an accepted-version
watermark, download/install automatically, alter databases, roll back an app,
or change paid/offline authorization. A required update is a persistent notice,
not a lock on useful offline work. An online backend must independently enforce
its supported protocol policy; release notices are not an authorization boundary.

## Local evidence and remaining release work

`test/update_check_readiness_test.dart` generates fictional Ed25519 keys in the
test process, signs fictional releases, intercepts HTTP and verifies actual
fictional installer bytes. It covers version/build progression, channel/product/
platform isolation, expiration, signature/tampering refusal, redirects, unsafe
URLs, bounded responses, offline failure, checksum mismatch and unavailable
configuration. Version-order and EN/AR availability-widget checks are separate.
No production feed, private key, customer installer or live distribution is used.

Before public activation: choose the real signing custody/rotation and channels,
qualify the exact signed/notarized platform artifacts, issue their matching signed
release metadata, test old/new clients and the upgrade/recovery plan, then obtain
explicit publication approval. Existing unsigned historical builds cannot gain
this verifier retroactively; their migration requires a separately qualified
installer handoff. Source tests do not establish any of those release outcomes.

## Local schema upgrades

Before an ordinary upgrade opens an older database, the app writes a
standalone SQLite copy in its local support directory. It excludes legacy
session values, checks the copied database, flushes the file and then seals
the copy under its original database filename. The migration checks SQLite
structure before committing. A failed snapshot prevents migration and leaves
the previous schema available. This build refuses to open databases with newer
schemas and leaves their stored version intact. The restore workflow uses its existing undo
and recovery journal for a database already being restored.

This release adds a receipt-item index. Existing receipts, amounts and original
IDs are preserved. The snapshot is a local recovery point. Plan any downgrade
with the owner so newer sales are accounted for before restoring it.
