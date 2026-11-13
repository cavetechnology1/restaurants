# POS Desktop Offline Project Plan

## Vision
Build a full-featured offline-first desktop POS for shops on Windows, macOS, and Linux using Flutter.

## Scope
- Products management with images
- Multi-currency with manual exchange rates
- Customer management
- Shop branding and configuration
- Owner-managed authentication and staff roles
- Barcode scanning (HID keyboard scanner + webcam + phone companion endpoint)
- Thermal printing (LAN ESC/POS + USB/Bluetooth adapters) with OS print fallback
- Sales workflow
- Dues and deferred payment workflow
- Analytics dashboards
- SQLite local database
- Automatic local backup and restore

## Architecture

### App Layers
1. **Presentation Layer**
   - Flutter UI pages and widgets
   - Riverpod providers for screen state
2. **Application Layer**
   - Use-cases/services (sale checkout, due settlement, reporting)
3. **Domain Layer**
   - Entities and business rules
4. **Infrastructure Layer**
   - Drift + SQLite repositories
   - Printer adapters
   - Barcode adapters
   - Backup/file storage adapters

### Module Boundaries
- `features/auth`
- `features/products`
- `features/customers`
- `features/sales`
- `features/dues`
- `features/analytics`
- `features/settings`
- `core/database`
- `core/services`
- `core/widgets`

## Data Model (SQLite / Drift)

### Core Tables
- `users`: id, username, pin_hash/password_hash, role_id, active, created_at
- `roles`: id, name, permissions_json
- `shop_profile`: id, shop_name, logo_path, currency_code, receipt_footer, tax_id
- `currencies`: code, name, symbol, is_base
- `exchange_rates`: id, from_code, to_code, rate, updated_at, updated_by
- `products`: id, name, sku, barcode, category, cost_price, sell_price, stock_qty, currency_code, image_path, active, created_at
- `customers`: id, name, phone, address, notes, credit_limit, created_at
- `sales`: id, receipt_no, cashier_id, customer_id, subtotal, discount_total, tax_total, grand_total, paid_total, due_total, currency_code, exchange_rate_snapshot, status, created_at
- `sale_items`: id, sale_id, product_id, qty, unit_price, discount, line_total
- `payments`: id, sale_id, customer_id, amount, currency_code, method, reference, created_at
- `dues`: id, sale_id, customer_id, amount_due, amount_paid, due_date, status, created_at, updated_at
- `audit_logs`: id, user_id, action, entity, entity_id, payload_json, created_at
- `app_settings`: key, value

### Indices
- Product barcode unique index
- Product sku unique index
- Sales created_at index
- Dues status + due_date index
- Payments sale_id index

## Feature Requirements and Acceptance

### 1) Authentication
- Owner bootstraps first account on first launch.
- Owner can create/edit/deactivate staff.
- Role-based permissions for: products, sales, due settlement, reports, settings.
- Session lock after inactivity.

**Acceptance:**
- Unauthorized user cannot open restricted pages.
- Audit log written for login/logout/user management.

### 2) Products with Images
- CRUD products
- Attach local image, compress and store in app media folder
- Barcode and SKU uniqueness checks
- Stock quantity tracking

**Acceptance:**
- Product list search by name/SKU/barcode.
- Missing image uses placeholder.

### 3) Customers
- CRUD customers
- Optional credit limit

**Acceptance:**
- Customer searchable from sales screen.

### 4) Sales Workflow
- Add items by scan/manual search
- Cart editing, quantity changes, discount, tax
- Payment options: full paid now or postpone partially/fully
- Generate sale record + sale items + payments + due

**Acceptance:**
- Totals are accurate and persisted atomically.

### 5) Due Management
- List all open dues
- Settle due partially or fully
- Track status transitions: open -> partial -> paid

**Acceptance:**
- Customer ledger always reconciles with sales/payments.

### 6) Multi-Currency
- Base currency configured by owner
- Manual exchange rates managed in settings
- Sale stores snapshot rate used at time of checkout

**Acceptance:**
- Historical sales remain stable after rate changes.

### 7) Barcode
- HID scanner: focused input capture
- Webcam scanner page for desktop camera
- Phone companion endpoint (local network POST barcode)

**Acceptance:**
- Scanned code adds matching product to current cart.

### 8) Thermal Printing
- Receipt template with branding
- ESC/POS LAN printing
- Adapter interfaces for USB/Bluetooth implementation
- Fallback to OS print/PDF

**Acceptance:**
- Test-print works and prints readable receipt.

### 9) Analytics
- Daily/weekly/monthly sales
- Top products
- Due totals and overdue counts
- Payment method distribution

**Acceptance:**
- Date filters produce consistent numbers with raw sales table.

### 10) Backup & Restore
- Automatic scheduled local backups
- Manual restore with integrity validation

**Acceptance:**
- Restored DB starts successfully and passes basic data checks.

## Implementation Order

### Phase A: Foundation
1. Add dependencies
2. Feature folder structure
3. App navigation shell
4. Drift database + migrations
5. Seed/setup and first-run owner creation

### Phase B: Core POS
1. Auth + roles
2. Products + customers
3. Sales cart + checkout
4. Due list + settlement

### Phase C: Integrations
1. Barcode HID and webcam
2. Receipt rendering
3. LAN ESC/POS printing + fallback print
4. USB/Bluetooth adapter stubs and settings

### Phase D: Insights & Reliability
1. Analytics dashboards
2. Backup/restore
3. Audit logs viewer
4. Error handling and validation hardening

### Phase E: QA/Release
1. Unit tests for totals/currency/due rules
2. Widget tests for major workflows
3. Desktop smoke tests on all target OS
4. Packaging and release checklist

## Security and Data Safety
- Hash PIN/password (Argon2 or bcrypt package)
- Store sensitive settings in secure storage where available
- Use DB transactions for checkout and settlement
- Sanitize user inputs and file paths
- Optional encrypted backup archives

## Performance Targets
- Product search response under 200ms on 10k products
- Checkout commit under 500ms on average hardware
- Dashboard generation under 1s for 1 year of sales

## Non-Functional Constraints
- Must function offline end-to-end
- No mandatory cloud dependency
- Deterministic totals and currency conversions
- Backward-compatible DB migrations

## Risk Register
1. USB/Bluetooth thermal support differs by OS and device driver.
2. Webcam scanner plugin behavior may vary by platform.
3. Large image files can increase backup size and I/O latency.
4. Multi-currency rounding edge cases can cause report mismatch.

## Enhancements Roadmap (Post-v1)
- Inventory purchase orders and supplier module
- Multi-terminal sync via local network service
- E-invoice integration (region-specific)
- Loyalty points and promotions engine
- Optional cloud sync and remote analytics

## Definition of Done
- All scope modules implemented with passing tests
- Manual QA checklist complete on Windows/macOS/Linux
- Backup and restore verified
- Printer and scanner hardware test matrix documented
- User guide and operator manual included
