# Cave Restaurants Features Guide

This document lists the core features available in Cave Restaurants and how to use them in real shop workflows.

## 1) Fast Sales Screen
**What it does**
- Optimized for fast cashier work with keyboard and scanner.
- Barcode lookup is cached in memory for low latency.

**How to use**
- Open POS from sidebar.
- Scan barcode or search by name/SKU/barcode.
- Press `Enter` in search to add first matching item.

**Shortcuts**
- `F2` focus search
- `F4` quick discount
- `F8` checkout
- `Esc` cancel current sale

## 2) Shift Management (Optional Toggle)
**What it does**
- Optional workflow you can enable/disable from settings.
- When enabled: enforces opening a shift before checkout.
- Tracks opening cash, expected cash, actual cash, and difference.
- Logs shift events in audit log for accountability.

**Benefits**
- Better cashier accountability per session.
- Faster end-of-day reconciliation with expected vs actual cash.
- Early detection of over/short cash differences.
- Can stay disabled for simple shops that prefer direct checkout.

**How to use**
- Go to **Settings → Appearance** and enable **Shift feature**.
- In POS right panel, click **Open Shift** at login/start.
- Enter opening cash amount.
- At end of day, click **Close Shift**, enter actual cash, optional notes.
- Shift Z-Report prints automatically.

## 3) Receipt & Shift Report Printing
**What it does**
- Thermal-first printing flow.
- Automatic fallback to generated PDF/PNG when printer is unavailable.
- RTL/LTR-aware rendering for Arabic + English mixed content.

**How to use**
- Complete a sale to print receipt.
- Close shift to print Z-Report.
- If thermal printer is unavailable, use fallback popup actions:
  - Open Folder
  - Open PDF
  - Preview

## 4) Backup & Restore
**What it does**
- Daily automatic local backup (on app startup).
- Keeps last 7 daily automatic backups.
- Manual backup and restore from Settings.

**How to use**
- Go to **Settings → Backup & Restore**.
- Use **Create Backup Now** for manual backup.
- Use **Restore** or **Import Backup .zip** when needed.
- Check backup status card to confirm today’s auto-backup state.

## 5) Inventory & Products
**What it does**
- Product CRUD with images.
- Category management.
- Stock tracking + low-stock indicator.

**How to use**
- Go to **Products** to create/edit/deactivate products.
- Set barcode/SKU and stock values.
- Use categories for organization.

## 6) Customers & Dues
**What it does**
- Customer records with optional contact info.
- Due sales tracking and payment settlement.

**How to use**
- Select customer during checkout (or walk-in).
- Use payment method `Due` for deferred payment.
- Go to **Dues** to settle partially or fully.

## 7) Analytics & History
**What it does**
- Sales history with reprint support.
- Revenue and payment-method dashboards.

**How to use**
- Open **Sales** to review and reprint receipts.
- Open **Analytics** for trends and summaries.

## 8) Localization (Arabic/English)
**What it does**
- App supports English and Arabic interface modes.
- Receipt and report printing supports mixed Arabic/English text.

**How to use**
- Go to **Settings → Language** and select preferred language.

---

## Recommended Daily Workflow
1. (Optional) Enable Shift feature in Settings if your shop uses shift control
2. Open Shift (enter opening cash)
3. Process sales using scanner/shortcuts
4. Settle dues when customers pay
5. Close Shift (enter actual cash)
6. Verify printed shift report and backup status
