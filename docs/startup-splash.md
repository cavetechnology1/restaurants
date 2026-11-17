# Startup splash

Cave Restaurants paints the approved English or Arabic splash while real initialization
runs. It uses the bundled Cave logo, Forms' navy/teal background and the official
full-color Cave SVG. The attribution keeps the 12px Poppins/Almarai caption,
semibold brand name, 16px symbol, 6px gaps, .25 tracking and 1.6 line height;
the mark and name are noninteractive attribution, not a link to an unconfigured website.

The saved SQLite language is read **read-only** before the first Flutter frame.
This lookup does not migrate or adopt a database. It reads only the existing
Restaurants database, not a retired or POS neighbor, and refuses file links at
the database or SQLite sidecar paths. Missing, unsupported or unreadable
language settings use the English default. The regular app then reloads its preferences
normally. Database failures show a localized explanation, diagnostic and Retry.
A partial database handle closes before retry; attempts cannot overlap.

There is no timer or minimum splash duration. Initialization starts after the
first frame and leaves the splash as soon as work and optional window
presentation finish. Reduced motion uses a static indicator. Small screens and
large text can scroll. No network login is required by the splash; the existing
offline startup, background services and Cave Accounts flow remain in place.
Customer-display engines still take their separate early startup path.

The main desktop window temporarily centers a compact splash. On macOS, its
content is 642 × 396 and AppKit calculates the decorated frame, clamps it to the
selected screen's usable work area, and handles negative display origins.
Fullscreen changes reconcile through native completion notifications with bounded
failure handling. On Windows/Linux, existing window/screen plugins center and
clamp a 642 × 424 decorated frame (title-bar dimensions vary by window manager).
After startup or failure, the regular till minimum and existing
`start_fullscreen` preference apply. No display setting is added or rewritten.
Non-desktop runners receive the responsive Flutter surface without desktop
resizing. Supported POS platforms remain macOS, Windows and Linux.

Verification:

- `flutter test test/startup_test.dart test/startup_locale_test.dart test/startup_window_test.dart`
  checks locale, pending/completed work, repeated retries, native failure/hang,
  disposal, noninteractive Cave attribution, reduced motion, small/enlarged Arabic layouts,
  read-only cold/repeated reads, foreign-locale isolation and offset/small display bounds.
- `flutter test integration_test/startup_window_test.dart -d macos` checks actual
  native centering/content size, fixture database startup/reopen, both languages,
  recovery/retry and fullscreen on/off without using a real shop database.
- `flutter test tool/capture_startup_test.dart` writes actual-widget images with
  bundled fonts under `build/startup-captures`.

Windows/Linux native runners, mobile devices and physical multi-monitor hardware
need release-time verification on those platforms; widget coverage alone does
not establish their native behavior.
