# POS local accounts, capacity and recovery

> Feature-branch update (13 November 2026): local catalog counts no longer
> require account activation. The October deployment notes below are historical,
> not current release evidence. See [free offline preview](free-offline-core-preview.md)
> and [roadmap integration](pos-roadmap-integration.md).

Implementation updated 2026-10-13. Source version **1.2.0+3** is for the next desktop release.
The Cedar Pharmacy images are already uploaded to the live demo. Desktop app,
website, backend and Firestore rule changes still need their normal deployment
or release, except the registration activation endpoint deployed on 2026-10-13;
the existing installer URLs/update feed are unchanged.

## Accounts and sign-in

The first-run screen says **Create your local account** and uses the Cave logo.
Local users belong to this installation and are labeled local in English and
Arabic. A Cave account is a separate online identity.

Choose **Open shop**, **Local PIN**, or **Local password** using radio buttons; the redundant Disable authentication switch is removed. Open mode needs no
password and hides local Logout. Switching a local user in Open mode records
attribution without authenticating identity. PIN/password protect identity.
Optional passwords are represented by private random credentials, never a shared
factory password or empty password. First-run owner/profile/mode changes are
transactional. Existing installations retain their protected sign-in mode.

Owners manage authentication and recovery under **Settings → Security & Access**.
Local sign-in no longer asks for a username. A single active person enters their credential directly; multiple employees choose their name first. Existing internal usernames and stable user IDs remain intact for attribution. New local accounts receive internal identifiers automatically. Recover
with the offline recovery key, or share the Installation ID with Cave support.
After verifying ownership, a super admin can issue a short-lived installation
bound unlock code from **Admin → POS recovery**. Tokens are single-use; issuance
requires an ownership verification reason and is audited without saving tokens.
Clients cannot write audit entries. Verified owner recovery atomically installs the new password and switches local access from PIN/Open to Password, selects the active owner in the sign-in screen, and clears its attempt lock. Cave cloud password reset stays separate.

**Local Owner**, **Local Employees**, and **Cave Account** are separate settings.
The local owner has an independent editable name and optional local password.
Cave sign-in and registration open a browser with a short-lived, one-use pairing
code; the desktop never asks for a Cave password. Email and Google sign-in are
both supported. Cancelling/disposal prevents a pending token redemption from
writing the local session, including rollback if cancellation occurs during its
storage transaction. Browser pairing has a ten-minute client expiry and server
expiry; request codes are not long-lived account credentials.

Manage Cave profile/password/recovery on the web Account page, and the linked
online shop on its web settings page. Refresh is available after browser edits;
account/shop profiles also refresh when the desktop resumes. Overlapping browser-return/account refreshes are coalesced so a pre-sign-in result cannot leave the identity stale; Cave sign-out drains this refresh before removing the session. Local shop details
for unlinked tills, branch selection, receipts, printers and other till settings
remain in the desktop. Signing out of Cave requires confirmation and stops cloud
sync; local accounts/selling remain available.

The registration endpoint `getPosRegistrationToken` is now deployed. It was
missing from production (HTTP 404), so browser sign-in could succeed while
the installation remained on Guest limits. Account settings attempt activation
while connectivity is still being checked, retry when internet returns, and
refresh cached local allowances immediately after a verified activation.
Optional profile loading cannot block this update. A signed-in installation
awaiting activation shows a Refresh action rather than asking the owner to
sign in again; verified unlimited records remain available offline. Sign-out
and its confirmation use the English/Arabic `accountSignOut` translation.
Validation: 28 account, pairing and local-capacity tests; 145 backend tests;
static analysis retains its 16 existing findings. The deployed endpoint now
returns HTTP 401 to unauthenticated requests, rather than HTTP 404. The owner
can finish authenticated activation by opening Cave Account and selecting Refresh.

## Navigation and explanations

One persistent shell contains the drawer and lazy retained pages. Switching main
destinations preserves drawer position/collapse and each visited page's inputs,
scroll and filters. Detail forms still use push/pop and return their result.
Explicit settings/table deep links update their destination. General checkout
and a table checkout use separate retained contexts. Changing the local session
or role clears retained pages, and every destination checks role access.
Hidden restaurant/online-order pages pause their UI polls and refresh on return.

Localized, keyboard-accessible info buttons explain SKU versus barcode, cost,
profit/margin/markup, selling units, stock thresholds, exchange rates, shifts,
stock validation, cloud sync, backup types, security, archiving and optimization.

## Local capacity and premium features

Standalone Free: unlimited local products and customers, one cashier plus the
owner, without a Cave Account or linked online shop. Existing signed registration
retains three active local employees plus the owner. Categories, brands and local
orders also have no plan count ceiling. Account connection is optional and does
not itself upload local data or publish a storefront. Employee and paid module
packaging is unchanged pending the partner policy decision.

Signed older activations containing 500/500/3 remain valid: verified registration
unlocks the current built-in local policy (unlimited catalog and three employees).
A signed paid entitlement also proves registration, including after subscription
expiry. Subscription capacity never reduces the unlimited local catalog.

Cloud quotas remain separate: cloud catalog, monthly new orders, media and staff
seats follow the linked shop plan. New products/customers that cannot upload
stay saved locally with a visible pending message. Local selling continues when
cloud sync pauses; remote stock and reports can be stale until it resumes.

Restaurant and Cloud Sync have locked previews with a plan action. Paid storefront
colors are also locked according to the current entitlement. Owners can turn off
**Show premium features** in Appearance. Visibility does not grant access.
Existing table bills remain accessible for settlement after expiry, including
when previews are hidden. Basic selling, receipts, backup and recovery stay usable.

## Archive and optimize

Owners can use **Settings → Archive and optimize** at any time; there is no annual
timer or automatic order deletion. Select a cutoff, preview up to 5,000 eligible
receipts, prepare a verified complete ZIP backup and printable PDF/CSV, review,
then confirm. Each preview freezes exact receipt IDs and accounting details.
A changed receipt aborts the operation; newly created receipts are kept.

Only fully paid, completed receipts qualify. Debt, pending payments, linked cloud
orders awaiting sync, unfinished/unknown deliveries, refunds and current open
shift receipts are excluded. Offline-only archived receipts are deliberately
excluded from future historical cloud retries. Background sweeps pause/drain
before archive writes, optimization and database replacement.

Archiving changes **visibility**, not financial rows. Stock, customer totals,
loyalty, tender/payment details and lifetime reports remain intact. History can
include archived receipts for ordinary search and inspection. Archive history
shows PDF/CSV exports and can return receipts to active history without replacing
newer data. Referenced full backups are pinned against normal ZIP retention.
Later changes to payment totals, debt, status or delivery progress automatically
return archived receipts to active work. Unchanged cloud refreshes keep archival.
PDF summaries are point-in-time exports; mixed-currency tender details remain in
the full backup and detailed reports.

**Optimize database** first creates a verified full backup, then runs SQLite
VACUUM and refreshes query statistics. It reclaims existing unused pages; soft
archival does not free the storage used by retained financial rows. Optimization
needs temporary disk space. This release does not physically purge order history
or automatically delete images.

Storage warnings are advisory: below 1 GiB free, database above 1 GiB, managed
images above 2 GiB, or three consecutive sampled active-history queries above
one second. Samples run every ten minutes while health is watched. Warnings link
to maintenance and never block checkout. Actual free space may be unavailable
on an unsupported or inaccessible drive.

## Backup safety and scope

Full manual ZIP backups include a consistent SQLite snapshot, product images,
shop logos/payment QR assets and archive exports. ZIP packing, streaming hashes
and extraction run outside the UI isolate. Manifest version 3 records every
file's SHA-256 and length; files are re-extracted and verified before publication.
SQLite integrity, foreign keys and schema compatibility are checked too.
Temporary files are renamed only after verification. Cancellation or destination
failure keeps previous backups.

Automatic scheduled/close-time `.db` snapshots contain the database and embedded backup metadata only.
Their snapshot is validated before replacing a previous file. Keep a full ZIP on
another drive when image recovery or protection against disk loss is needed.
Choose a destination explicitly; an inaccessible selected folder reports failure. Local ZIP retention keeps the newest ten unpinned files per destination; archive-referenced full backups are pinned. Keep long-term copies outside rotating backup folders.

New snapshots embed a reserved `backup_metadata` table with app name/ID,
version/build, data schema version, metadata format version, creation time,
installation ID and shop identity. It is written to the snapshot, never the live
database during backup creation; it can be present after a full restore. Version
information is cached at startup so closing does not request another native
package-info lookup. ZIP manifests also include this metadata. Manifest version
2 and older archives without a manifest remain readable.

Full ZIPs include `portable_exports`: UTF-8 CSVs of supported business tables,
a printable PDF summary (amounts grouped by original currency), metadata JSON
and format notes. Credential/user tables and app settings are not exported to
CSV. Potential spreadsheet formulas in string cells are escaped. CSV creation
uses bounded batches and indexed primary-key pagination where available rather than loading the entire history into memory or repeatedly scanning prior rows.

**Browse backup history** opens a verified disposable copy, enables SQLite
query-only mode, and never runs migrations or replaces live data. Search and
page products, orders and sold items; inspect receipt lines and portable photos;
export CSV/PDF or print a summary. Older databases without version metadata can
still be browsed, with unknown version clearly indicated. The copied database
and images are removed when the viewer closes. Database-only snapshots do not
include photos. Keep full ZIPs on separate storage and periodically verify and
migrate copies; saving a version does not itself guarantee century-long access.

Preparing, saving, verifying and restoring stages have progress indicators.
ZIP saving/verifying reports byte progress. Close-time snapshots report four
completed work steps, from preparation through saving, verification and finishing;
these are stage counts, not estimates of bytes copied or time remaining.
The initialized database path is reused during closing instead of calling a
native path-provider channel again. A snapshot is validated once before
publication. Last verified backup time and location are cached before closing;
timeout recovery never waits on another read from a potentially blocked database.
Close and Quit share one task.
A timeout/failure offers Retry, another folder, Return to POS, or an explicit
exit without a new backup. A failed native close releases the overlay for retry. After backup approval, Windows releases close interception and requests a native window close rather than relying on the plugin's thread quit message. The backup overlay clears before the native close request.
Failures show the last stage reached, and source-run console logs include stage
timings. A cancelled attempt cannot update a later attempt's progress. Cancelling
does not interrupt an in-flight SQLite/native filesystem operation; publication
is cancelled at the next safe checkpoint, and another backup cannot overlap it.

Restore first verifies in staging and creates a full undo backup. A durable
journal keeps the previous database/assets until replacement, migration and
portable image rebasing succeed. Startup rolls back an interrupted replacement.
If rollback itself fails, its journal and original data remain for recovery.
After successful restore, product/barcode caches, cached data/permissions and the local session reset;
the restored owner must sign in again.

## Verification and release

Regression coverage includes real SQLite backup/restore with orders, debt,
payments, stock, sync IDs, logos and Whish QR assets; checksum corruption;
cancelled backups; inaccessible destinations; startup rollback of an interrupted
restore; a 32 MiB image backup with UI responsiveness; close/quit retry choices;
archive accounting preservation/races; archive retention; owner permissions;
and English/Arabic screen layouts at minimum and full-HD window sizes.

Web recovery has UI tests and emulator tests for owner verification, admin-only
issuance, device/expiry binding and token-free auditing. The website browser
checker covers 15 scenarios across all pages, languages, directions, themes,
responsive widths and unavailable localStorage.

Deploy the shared registration policy, recovery callable and Firestore rules
before publishing the updated web client. Publish/test desktop installers before
changing `website/updates/latest.json`. No live plans or subscriptions were
migrated, no production financial records were cleaned, and USB activation and
Cloudflare deployment remain deferred. Real Windows/macOS restore and power-loss
release drills are still needed; isolated automated tests cannot replace them.

Final validation: the full 444-test POS regression suite passed; the additional
archive lifecycle and restore-cache checks passed afterwards. Web: 209 tests and
production build passed. Backend: 145 unit tests and 52 emulator tests passed.
Website: all 15 browser scenarios passed. The macOS debug build succeeded.
Static analysis retains the same 16 pre-existing findings; no new findings were
introduced in the implementation.

### Windows close-time follow-up

The reported Windows source-run hang is still awaiting a native Windows retest.
Confirmed code defects were missing numeric progress and database reads inside
the timeout recovery handler. Regression tests cover empty snapshots when native
path lookup is unavailable, blocked metadata recovery, and a cancelled snapshot
queued behind a real SQLite transaction. Empty snapshot creation and verification
took 4 ms in the isolated macOS test; that timing is not a Windows measurement.
The full updated POS suite passed all 453 tests, the macOS debug build succeeded,
and static analysis retained the same 16 existing findings with no new findings.

## Release checks for 1.2.0

The web registration/login changes preserve only a same-origin `/link-device`
return destination. Seven redirect tests and the full 216-test web suite pass;
the web production build succeeds. Deploy that web client before relying on the
one-step desktop registration return flow. Existing pairing backend functions
are reused; this step adds no function or Firestore rule deployment.

The final full desktop suite passed all **468 tests**, including session/role
isolation, owner recovery from PIN mode, coalesced browser-return refresh,
English/Arabic light/dark history-viewer layouts, version-2 compatibility and
portable CSV exports spanning 1,201 records. Close regression coverage verifies
that the backup overlay disappears after successful completion. The POS
website passes all 15 English/Arabic, theme and responsive browser scenarios.
Native Windows close/restore still needs a Windows retest; the macOS debug build
succeeds. Desktop source, web/website source, and docs are committed separately.
Installer URLs and the public update feed are unchanged until release.

## Employee allowance and shop settings (2026-10-13)

Shop settings label the cloud connection **Cave Shops** and the computer's
profile **Local Shop Details**. Shop discovery carries each shop's image URL;
shop rows display the logo, with initials when the image is absent or fails.

Registered Free includes three active local employees in addition to the main
local owner. Guest retains one introductory employee. Other Owner-role accounts
count as employees. Transactions enforce additions and reactivation, including
concurrent additions. A usable signed paid license may increase the employee
allowance (Starter three, Growth ten, or an explicit custom allowance).
Missing paid allowances keep the Free baseline. Expired/clock-locked licenses
fall back to three employees; existing over-limit employees remain usable and
editable. No accounts are silently disabled or removed. Local Employees shows
usage and the current allowance. Products and customers remain unlimited after
verified registration, including offline. The website and version 3 capacity
contract describe this distinction; existing plan prices/allowances are unchanged.
The version 3 backend capacity contract and website changes are committed source;
this step does not deploy functions, rules or hosting, or publish installers.
