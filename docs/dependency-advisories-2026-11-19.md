# Native dependency advisory checkpoint — 2026-11-19

No affected locked Pub package version was found in the downloaded public OSV
snapshot. All 132 hosted packages in this project's 140-package lockfile were
compared against every active Pub affected entry: 14 advisory records, 12 active
and two withdrawn. Three entries named packages present in the lockfile; exact
version lists and affected intervals both exclude the installed versions.

| Package | Locked version | Advisory | Fixed version |
| --- | --- | --- | --- |
| http | 1.6.0 | GHSA-4rgh-jx4f-qfcq | 0.13.3 |
| archive | 4.0.9 | GHSA-9v85-q87q-g4vg | 3.3.8 |
| archive | 4.0.9 | GHSA-r285-q736-9v95 | 3.3.8 |

Lockfile SHA-256: `a042a1f9b0e3f5d441a53effa1f0f7473b48f8658438db6568f25baaa51f933c`.
Dataset SHA-256: `e19f6fa83938e3b5e203086a99ea97da4a676cf645521c137f20ca352701e815`.
Downloaded 2026-11-19; HTTP Last-Modified was 2026-10-15T20:33:04Z.
The fixed [OSV Pub archive](https://storage.googleapis.com/osv-vulnerabilities/Pub/all.zip)
was downloaded once and compared locally; no repository content or dependency
list was uploaded. [OSV documents the ecosystem dumps](https://google.github.io/osv.dev/data/)
and [Dart documents Pub advisory coverage](https://dart.dev/tools/pub/security-advisories).

Detailed local result: `/private/tmp/cave-native-pub-advisory-results-20261119.json`,
SHA-256 `0b1bf5150128f817ebd440e0b2db12a776f556ab44f65075eda8b00c038fb92a`.
The result checks the simple numeric affected ranges actually encountered; an
unsupported range shape aborts rather than being treated as unaffected.

This is snapshot advisory coverage, not proof that no vulnerabilities exist.
The eight SDK packages, Dart/Flutter SDK, CocoaPods, RubyGems, OS frameworks and
hardware are outside this Pub-only comparison. Dependencies and lockfiles remain
unchanged; no advisory suppression was added.
