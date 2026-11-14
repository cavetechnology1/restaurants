# Cave Restaurants landing preview

Static bilingual landing, no JS build, external requests, analytics, purchase form or live activation. Uses local IBM Plex fonts under included SIL OFL licenses and the existing shared Cave symbol (not an approved dedicated Restaurants logo).

## Preview
From the repository root: `python3 -m http.server 8126 --bind 127.0.0.1 --directory website`.
Open `/index.html` and `/ar.html`. The pages work without JavaScript.

## Scope and evidence
App capability descriptions were checked against docs/restaurant-floor-plan.md, local-kitchen-tickets.md, native-kitchen-window-qa.md, local-print-queue.md and normal-ingredient-mode-qualification.md. The screenshot is an actual widget test render from the isolated fake-data preview at /tmp/cave-restaurants-previews/restaurants-floor-plan.png, not a deployed application or a promise that this older preview contains every newer feature. Its test/development label remains visible and its aspect ratio is preserved.

Beta is not released. Current platform qualification is macOS single-PC; physical hardware, other platforms, multi-register and live SaaS are explicitly not claimed. Automatic ingredient deduction is disclosed as not enabled for release. Payments are external records, not payment processing. No made-up pricing, downloads, testimonials or numbers.

## Publication gates
- Root confirmed Firebase project/site `cave-restaurants`. `firebase.landing.json` targets only that Hosting site and the static `website` folder, excluding validation/source notes. It does not change app, database, auth, billing or functions. Deployment remains pending review. Domain is unconfirmed; all internal links are relative.
- Replace the shared Cave symbol only after owner approves the dedicated Restaurants logo.
- Review current beta qualification/capabilities, pricing and intended availability. Add real download links only once artifacts have been qualified.
- Pages and robots currently disallow indexing. Remove both noindex metas and robots disallow only when public publication is approved.
- Hosting config includes CSP default-src 'self'; img-src 'self'; style-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none', X-Content-Type-Options nosniff, and Referrer-Policy strict-origin-when-cross-origin in the selected host configuration.

## Checks
`python3 website/check.py` validates local asset/link targets, language/direction, privacy and release guardrails. It is not a visual browser test.

## Landing family refinement
The 2026-11-14 visual review of the public POS/Shops pages informed the screenshot-led hero, compact navigation, dual CTA hierarchy, feature cards and product-family footer. Restaurants uses its own actual labeled fixture render; no synthetic UI photography, old Shops sync/subscription claims, launch date or installer availability was copied.
