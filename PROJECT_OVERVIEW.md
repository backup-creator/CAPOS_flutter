# CA-POS Project Overview

## 1. What this project is

CA-POS is a Philippine MSME point-of-sale and subscription SaaS system. It
combines:

- A local-first Flutter POS for Windows and Android.
- A Laravel 12 Cloud HQ for tenant administration, reports, subscriptions,
  platform operations, and mobile API synchronization.
- A shared-schema, tenant-scoped backend database.
- Offline Ed25519 licensing for standalone Flutter installations.

The project supports retail, cafe, restaurant, specialty/expiry, service, and
weight/bulk workflows.

## 2. Repository layout

| Path | Purpose |
|---|---|
| `ca_pos_mobile/` | Flutter Windows/Android POS application |
| `pos-backend/` | Laravel/Inertia/Vue SaaS backend and mobile API |
| `ca_pos_mobile/lib/core/` | Database, accounting, API, licensing, printing, security, and shared models |
| `ca_pos_mobile/lib/features/` | Authentication, POS, operations, receipts, printing, and admin portal |
| `ca_pos_mobile/lib/backoffice/` | Products, inventory, staff, settings, reports, CSV, backup, and licensing |
| `ca_pos_mobile/lib/shared/presentation/` | Shared page headers, PIN input, and record-list presentation |
| `pos-backend/app/` | Laravel controllers, models, services, jobs, middleware, and console commands |
| `pos-backend/routes/` | Web, API, admin, and mobile route definitions |
| `pos-backend/resources/js/` | Inertia/Vue tenant and platform interfaces |
| `pos-backend/database/` | Migrations, factories, and seeders |
| `pos-backend/docs/` | Backend architecture, API contract, operations, and deployment notes |

## 3. System architecture

```mermaid
flowchart LR
    subgraph Clients
        Flutter["Flutter POS<br/>Windows / Android"]
        Browser["Tenant browser<br/>Inertia / Vue"]
        Admin["Platform admin<br/>Filament"]
    end

    subgraph FlutterLocal["On-device Flutter state"]
        SQLite[("SQLite v17")]
        Secure["Secure storage"]
        Printer["Windows spooler / Android Bluetooth"]
    end

    subgraph Backend["Laravel backend"]
        Web["Web workspace"]
        API["/api/v1/mobile"]
        Services["POS, tax, loyalty,<br/>billing, lifecycle services"]
    end

    subgraph BackendData["Backend data"]
        DB[("Shared tenant-scoped database")]
        Media[("Public media storage")]
        Queue["Queue / scheduler"]
    end

    Flutter --> SQLite
    Flutter --> Secure
    Flutter --> Printer
    Flutter --> API
    Browser --> Web
    Admin --> Web
    API --> Services
    Web --> Services
    Services --> DB
    Services --> Media
    Services --> Queue
```

## 4. Flutter POS client

### Operating modes

1. **Standalone mode**
   - Uses local SQLite only.
   - Local store profile, staff, PIN verifiers, catalog, shifts, sales, receipts,
     and settings are stored on the device.
   - No internet connection is required for POS operations.

2. **Cloud-connected mode**
   - Authenticates through Laravel Sanctum.
   - Hydrates the local database from the selected remote store.
   - Queues completed sales using stable client UUIDs.
   - Retains unsynced sales until the server confirms them.

### Main POS workflows

- Register with Touch-Tile and Scan-First modes.
- Product/category lookup, barcode search, variants, modifiers, and open-price
  items.
- Cart discounts, senior/PWD handling, tax, loyalty, and split tenders.
- Cash, GCash, Maya, and bank-transfer payment methods.
- Parked orders and resume/discard operations.
- Business-day open/close and Z-Reading.
- Shift open/close, opening float, X-Reading, petty cash, and drawer ledger.
- Sale void and partial refund with Manager/Owner authorization.
- Stock movements, batch/expiry handling, and inventory adjustments.
- Receipt PDF/thermal reprint, void, and refund actions.
- Automatic thermal printing after a configured sale completes.

### Current UI structure

- Adaptive sidebar, drawer, and phone bottom navigation.
- Workflow groups for Counter/POS, Shifts & Cash, Store-Floor Backoffice, and
  Settings.
- Embedded backoffice and Settings panes in the main POS shell.
- Responsive PIN entry:
  - Touch keypad on mobile.
  - Numeric keyboard field on Windows/macOS/Linux.
- Responsive dialogs for checkout, variants, and receipt details.
- Shared page headers, compact record cards, and consistent action placement.

## 5. Laravel backend

### Core responsibilities

- Tenant authentication and authorization.
- Store/branch selection and tenant isolation.
- Subscription plans and simulated billing.
- Catalog, inventory, products, variants, modifiers, and media.
- Business days, shifts, sales, payments, voids, refunds, and reports.
- Loyalty points and customer management.
- Mobile API synchronization.
- Platform administration and tenant lifecycle.
- Portable export/import and account deletion workflows.

### Tenant model

The backend uses a shared database and tenant-scoped rows, not one database per
tenant. Tenant identity is applied through request context and Eloquent scopes.
Users, stores, catalog, sales, shifts, reports, and settings remain isolated by
`tenant_id`.

### Roles

| Role | Primary scope |
|---|---|
| `platform_admin` | Cross-tenant platform administration |
| `tenant_admin` / `owner` | Tenant management, settings, billing, staff, reports |
| `manager` | POS authorization, business-day and shift controls |
| `tenant_user` / `cashier` | Counter operations and own shift/sales |

## 6. Local database

The Flutter client currently uses SQLite schema version 17.

Important tables include:

- Store identity, settings, local profile, and license state.
- Categories, products, variants, batches, and product images.
- Staff and offline PIN verifiers.
- Business days, shifts, drawer movements, and stock movements.
- Offline sales queue, receipts, payments, sale items, and refunds.
- Parked orders, customers, loyalty transactions, and audit data.

The database stores JSON snapshots alongside projected columns. This preserves
compatibility with newer server fields while keeping transaction data
available offline.

Backups are full SQLite database files. They include:

- Store UUID and license token.
- Catalog and images.
- Staff/PIN verifiers.
- Settings and printer configuration.
- Receipts, shifts, sales, refunds, loyalty, and pending data.

Backups contain sensitive business and staff data and should be encrypted or
stored in an access-controlled location.

## 7. Offline licensing

The standalone app uses an Ed25519-signed `CAPOS1...` token.

- The token is bound to the immutable local Store UUID.
- A lifetime token has no expiry.
- A timed token has an `expires_at` value.
- Verification is offline and signature-based.
- There is no server-side revocation list.

Issue a license:

```powershell
dart run tool\capos_keygen.dart sign --store-uuid "<STORE-UUID>" --licensee "Store Name"
```

Issue a timed license:

```powershell
dart run tool\capos_keygen.dart sign --store-uuid "<STORE-UUID>" --licensee "Store Name" --days 365
```

The private key is stored in `ca_pos_mobile/.secrets/` and must never be
committed or shared. Removing a license in the app returns the store to Free
mode. Restoring the same database backup preserves the license activation.

## 8. Printing

The Flutter app supports:

- Windows RAW printing through the installed printer spooler.
- Android paired Bluetooth printing.
- 58 mm and 80 mm ESC/POS output.
- Optional cash-drawer kick.
- Automatic receipt printing after a configured sale completes.
- Manual reprint from Receipts.

Printer selection and transport are configured once in
**Settings → Printer & Device**. A printer failure does not roll back a saved
sale; the user receives an error and can retry or reprint later.

## 9. Data synchronization

The mobile client uses stable `client_sale_id` values for retry-safe sale sync.
The server converts these into deterministic tenant-scoped IDs so retries do
not create duplicate sales.

The following rules are important:

- Sales are queued and retried offline.
- Refunds, petty cash, and points loyalty actions are online-first in Cloud
  mode.
- Stock, tax, discounts, and final totals are validated by the server.
- A successful server response supplies receipt data.
- Local database backups preserve pending and completed local data.

## 10. Development and validation

Flutter:

```powershell
cd ca_pos_mobile
flutter pub get
flutter analyze
flutter test
```

Laravel:

```powershell
cd pos-backend
composer install
npm ci
php artisan migrate --seed
npm run build
php artisan test
```

The Flutter suite currently contains 166 tests and is analyzer-clean.

## 11. Deployment

### Flutter

- Windows: distribute the complete Release directory, not only the `.exe`.
- Android: build an APK and use a dedicated production signing key before
  Play Store distribution.
- The current Android release configuration uses a debug signing key and is
  suitable only for development/sideloading.

### Laravel

- Use HTTPS and a trusted reverse proxy.
- Use a managed MySQL/MariaDB/PostgreSQL database.
- Use persistent media storage.
- Run migrations and plan synchronization intentionally.
- Run the scheduler every minute.
- Run a queue worker for background jobs.
- Use encrypted off-site backups and test restore procedures.

## 12. Important cautions

- Never commit or share the Ed25519 private signing key.
- Never use an offline license Store UUID as a Cloud `store_uuid`.
- Do not delete a live database without an verified backup.
- Do not rotate the signing key casually; existing licenses may become invalid.
- Do not expose the backend database or media storage publicly.
- Keep the Android release signing key outside source control.
- Test backup restore on a clean device before relying on it in production.
- Verify printer configuration before field deployment.
- A timed license expires independently of database backup/restore.

## 13. Recommended next priorities

1. Add a true revocation mechanism if remote license cancellation is required.
2. Add an explicit automatic-print success/failure state in checkout.
3. Add a first-run printer setup check.
4. Add production Android release signing.
5. Add end-to-end Windows and Android field QA automation.
6. Add backup encryption and scheduled off-device backup reminders.
7. Reconcile documentation schema references to the current SQLite v17.
8. Add structured production monitoring and error reporting.
