# System Architecture

This document describes the checked-in Flutter client, not an independently
deployed web backend. The SQLite database is opened at schema version 15 by
[`lib/core/persistence/pos_database.dart`](../lib/core/persistence/pos_database.dart).

## Runtime shape

The app has two operating paths:

1. **Connected mobile client:** signs in through the mobile API, caches bootstrap
   data locally, and queues sales for sync. Sanctum credentials are kept in
   Flutter secure storage.
2. **Standalone local store:** creates a local store identity and local staff
   verifiers; checkout, shifts, product data, and receipts run from SQLite
   without an API connection.

Both paths use the same local POS screens and database. Bootstrap hydration is
transactional: server-owned catalog/staff/day/shift state is replaced from the
response while local product-image BLOBs and selected device preferences are
preserved.

## Directory and module map

There is no `lib/ui/` directory; screens are organized by feature.

| Path | Responsibility |
|---|---|
| `lib/core/accounting/accounting.dart` | Integer-centavo allocation, tax math, refunds, drawer ledger, authorization records. |
| `lib/core/csv/pos_csv_service.dart` | Inventory/sales CSV export, product import preview, CSV parsing and delivery. |
| `lib/core/licensing/` | Offline Ed25519 verification, public key, Free/Pro entitlements. |
| `lib/core/media/pos_image_codec.dart` | Image decoding, orientation, resize, compression, and BLOB-size limits. |
| `lib/core/models/offline_sale.dart` | Offline sale JSON encoding and PIN-key filtering. |
| `lib/core/network/mobile_api.dart` | Dio, Sanctum bearer header, bootstrap, bridge link, mobile endpoints, sale sync. |
| `lib/core/persistence/pos_database.dart` | SQLite schema/migrations, hydration, catalog, queues, shift/accounting and backup APIs. |
| `lib/core/printing/` | ESC/POS receipt/report generation and native printer transports. |
| `lib/core/providers.dart` | Riverpod database, API, theme, and POS dependencies. |
| `lib/core/security/offline_pin.dart` | Local 4–6 digit PIN validation and salted verifier. |
| `lib/core/utils/sale_math.dart` | Shared sale amount helpers. |
| `lib/features/auth/` | Online login/bootstrap and standalone store setup/unlock/restore. |
| `lib/features/pos/presentation/home_screen.dart` | Cart, checkout, scanning, discounts, shifts, drawer, and admin entry points. |
| `lib/features/operations/` | PIN and amount dialogs for protected operations. |
| `lib/features/admin_portal/` | Admin PIN gate and native WebView/browser handoff. |
| `lib/features/receipts/` | Receipt display and reprint. |
| `lib/features/printing/` | Thermal print controls and retry feedback. |
| `lib/backoffice/local_backoffice_screen.dart` | Offline products, stock, staff, settings, reports, CSV, backup, and licensing. |
| `lib/backoffice/csv_import_preview_dialog.dart` | Preview/validation and commit of product CSV imports. |
| `lib/theme/app_theme.dart` | Theme seeds, typography, and locked semantic color tokens. |
| `tool/capos_keygen.dart` | Local Ed25519 key initialization and license signing utility. |
| `test/` | `accounting_test.dart`, `app_theme_test.dart`, `contract_test.dart`, `csv_import_export_test.dart`, `drawer_refund_test.dart`, `parked_open_price_test.dart`, `phase_one_test.dart`, `phase_two_test.dart`, `phase_four_loyalty_profit_test.dart`, `phase_five_branding_test.dart`, `phase_six_printing_test.dart`, `phase_seven_licensing_test.dart`, `receipt_void_test.dart`, `shift_integrity_test.dart`, `tax_split_tender_test.dart`, and `widget_test.dart`. |

## SQLite v15 schema

The following is the final app schema. JSON columns are intentional: bootstrap
records and sale/receipt snapshots retain fields not projected into columns.
`INTEGER`, `REAL`, `TEXT`, and `BLOB` are SQLite affinities.

### Bootstrap and store data

| Table | Columns and constraints |
|---|---|
| `tenant` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT` |
| `entitlements` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT` |
| `receipt_settings` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT` |
| `product_batches` | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `product_id INTEGER NOT NULL`, `batch_number TEXT`, `expiry_date TEXT`, `qty_change REAL`, `qty_after REAL`, `json TEXT NOT NULL` |
| `app_data` | `key TEXT PRIMARY KEY`, `json TEXT NOT NULL` |
| `store_settings` | `id INTEGER PRIMARY KEY CHECK(id = 1)`; `allow_negative_stock INTEGER`, `require_pin_for_line_void INTEGER`, `vat_registered INTEGER`, `vat_rate REAL`, `tax_regime TEXT`; `store_logo_blob BLOB`, `gcash_qr_blob BLOB`, `maya_qr_blob BLOB`; `pos_view_mode TEXT NOT NULL DEFAULT 'TOUCH_TILE'`, `theme_seed_key TEXT NOT NULL DEFAULT 'EMERALD'`, `show_product_images INTEGER NOT NULL DEFAULT 1`; `printer_enabled INTEGER NOT NULL DEFAULT 0`, `printer_transport TEXT NOT NULL DEFAULT 'NONE'`, `printer_target TEXT`, `printer_paper_mm INTEGER NOT NULL DEFAULT 58`, `open_drawer_on_cash INTEGER NOT NULL DEFAULT 0`, `drawer_kick_pin INTEGER NOT NULL DEFAULT 2`, `receipt_footer_text TEXT NOT NULL DEFAULT 'Thank you for your purchase!'`, `json TEXT NOT NULL` |
| `local_profile` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT NOT NULL` |
| `categories` | `id INTEGER PRIMARY KEY`, `name TEXT NOT NULL`, `slug TEXT NOT NULL`, `sort_order INTEGER NOT NULL`, `json TEXT NOT NULL` |
| `products` | `id INTEGER PRIMARY KEY`, `category_id INTEGER`, `name TEXT NOT NULL`, `sku TEXT`, `barcode TEXT`, `stock_qty REAL NOT NULL DEFAULT 0`, `selling_price REAL NOT NULL DEFAULT 0`, `cost_price_centavos INTEGER`, `reorder_level REAL`, `image_blob BLOB`, `json TEXT NOT NULL` |
| `staff` | `id INTEGER PRIMARY KEY`, `name TEXT NOT NULL`, `role TEXT NOT NULL`, `offline_verifier TEXT`, `json TEXT NOT NULL` |
| `loyalty_customers` | `id INTEGER PRIMARY KEY`, `name TEXT NOT NULL`, `phone TEXT NOT NULL`, `stamps_balance INTEGER NOT NULL DEFAULT 0`, `json TEXT NOT NULL` |
| `loyalty_program` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT` |
| `business_day` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `json TEXT` |
| `current_shift` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `uuid TEXT`, `json TEXT` |

### Audit, sales, shift, and inventory data

| Table | Columns and constraints |
|---|---|
| `cart_void_logs` | `uuid TEXT PRIMARY KEY`, `business_day_id TEXT`, `shift_uuid TEXT`, `product_id INTEGER NOT NULL`, `product_name TEXT NOT NULL`, `variant_name TEXT`, `qty_removed REAL NOT NULL`, `unit_price REAL NOT NULL`, `line_value REAL NOT NULL`, `authorized_by_user_id INTEGER`, `authorized_by_name TEXT`, `reason TEXT NOT NULL`, `created_at TEXT NOT NULL` |
| `pos_sequences` | `sequence_key TEXT PRIMARY KEY`, `last_value INTEGER NOT NULL` |
| `stock_movements` | `uuid TEXT PRIMARY KEY`, `product_id INTEGER NOT NULL`, `product_name TEXT NOT NULL`, `movement_type TEXT NOT NULL`, `qty_change REAL NOT NULL`, `qty_before REAL NOT NULL`, `qty_after REAL NOT NULL`, `unit_cost REAL`, `batch_number TEXT`, `expiry_date TEXT`, `reason TEXT`, `performed_by_user_id INTEGER`, `performed_by_name TEXT`, `sync_status TEXT NOT NULL DEFAULT 'pending'`, `created_at TEXT NOT NULL`, `variant_id TEXT`, `source_id TEXT` |
| `shifts` | `shift_id TEXT PRIMARY KEY`, `status TEXT NOT NULL CHECK(status IN ('OPEN','CLOSED'))`, `opening_float_cents INTEGER NOT NULL`, `opening_float_event_key TEXT NOT NULL UNIQUE`, `opened_at TEXT`, `opened_by_user_id TEXT`, `opened_by_role TEXT`, `closed_at TEXT`, `closed_by_user_id TEXT`, `closed_by_role TEXT`, `z_snapshot_json TEXT` |
| `drawer_movements` | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `event_key TEXT NOT NULL UNIQUE`, `shift_id TEXT NOT NULL`, `movement_type TEXT NOT NULL CHECK(movement_type IN ('OPENING_FLOAT','SALE_CASH_IN','VOID_CASH_OUT','REFUND_CASH_OUT','PETTY_CASH_IN','PETTY_CASH_OUT'))`, `amount_centavos INTEGER NOT NULL` (positive for opening/sale/petty cash in; negative for void/refund/petty cash out), `source_type TEXT NOT NULL CHECK(source_type IN ('SHIFT','SALE','VOID','REFUND','PETTY_CASH'))`, `source_id TEXT NOT NULL`, `authorized_by_user_id TEXT`, `authorized_by_role TEXT`, `reason TEXT`, `created_at TEXT NOT NULL` |
| `offline_sales_queue` | `client_sale_id TEXT PRIMARY KEY`, `sale_json TEXT NOT NULL`, `created_at TEXT NOT NULL`, `status TEXT NOT NULL DEFAULT 'pending'`, `error TEXT`, `operation TEXT NOT NULL DEFAULT 'sale'`, `server_synced_before_void INTEGER NOT NULL DEFAULT 0`; accounting/audit columns `tax_regime TEXT`, `gross_centavos INTEGER`, `line_discount_centavos INTEGER`, `allocated_cart_discount_centavos INTEGER`, `sc_pwd_discount_centavos INTEGER`, `vat_exempt_centavos INTEGER`, `vat_amount_centavos INTEGER`, `net_centavos INTEGER`, `sc_pwd_id TEXT`, `sc_pwd_name TEXT`, `discount_authorized_by_user_id TEXT`, `discount_authorized_by_role TEXT`, `discount_reason TEXT`; `shift_id TEXT` |
| `receipts` | `client_sale_id TEXT PRIMARY KEY`, `receipt_json TEXT NOT NULL`, `created_at TEXT NOT NULL`, `synced INTEGER NOT NULL DEFAULT 0`, `reprint_count INTEGER NOT NULL DEFAULT 0`, `last_reprinted_at TEXT`; same accounting/audit columns as `offline_sales_queue`; `shift_id TEXT` |
| `sale_payments` | `id TEXT PRIMARY KEY`, `sale_id TEXT NOT NULL`, `tender_method TEXT NOT NULL`, `tendered_centavos INTEGER NOT NULL CHECK(tendered_centavos >= 0)`, `applied_centavos INTEGER NOT NULL CHECK(applied_centavos >= 0)`, `change_centavos INTEGER NOT NULL CHECK(change_centavos >= 0)`, `created_at TEXT NOT NULL` |
| `sale_items` | `id TEXT PRIMARY KEY`, `sale_id TEXT NOT NULL`, `line_index INTEGER NOT NULL CHECK(line_index >= 0)`, `product_id TEXT`, `variant_id TEXT`, `gross_centavos INTEGER NOT NULL CHECK(gross_centavos >= 0)`, `is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0,1))`, `line_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(line_discount_centavos >= 0)`, `allocated_cart_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(allocated_cart_discount_centavos >= 0)`, `sc_pwd_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(sc_pwd_discount_centavos >= 0)`, `vat_exempt_centavos INTEGER NOT NULL DEFAULT 0 CHECK(vat_exempt_centavos >= 0)`, `vat_amount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(vat_amount_centavos >= 0)`, `net_centavos INTEGER NOT NULL CHECK(net_centavos >= 0)`, `unit_cost_centavos INTEGER CHECK(unit_cost_centavos IS NULL OR unit_cost_centavos >= 0)`, `is_sc_pwd_eligible INTEGER NOT NULL DEFAULT 0 CHECK(is_sc_pwd_eligible IN (0,1))`, `json TEXT NOT NULL`, `UNIQUE(sale_id,line_index)` |
| `sale_refunds` | `id TEXT PRIMARY KEY`, `original_sale_id TEXT NOT NULL`, `refund_shift_id TEXT NOT NULL`, `total_refund_centavos INTEGER NOT NULL CHECK(total_refund_centavos > 0)`, `reason TEXT NOT NULL`, `authorized_by_user_id TEXT NOT NULL`, `authorized_by_role TEXT NOT NULL`, `created_at TEXT NOT NULL` |
| `sale_refund_items` | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `refund_id TEXT NOT NULL REFERENCES sale_refunds(id)`, `sale_item_id TEXT NOT NULL`, `product_id TEXT` (nullable for open-price items), `variant_id TEXT`, `quantity REAL NOT NULL CHECK(quantity > 0)`, `refund_amount_centavos INTEGER NOT NULL CHECK(refund_amount_centavos > 0)`, `stock_disposition TEXT NOT NULL CHECK(stock_disposition IN ('RESTOCK','DAMAGED'))`, `is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0,1))` |
| `refund_settlements` | `id TEXT PRIMARY KEY`, `refund_id TEXT NOT NULL REFERENCES sale_refunds(id)`, `refund_method TEXT NOT NULL`, `amount_centavos INTEGER NOT NULL CHECK(amount_centavos > 0)`, `settlement_state TEXT NOT NULL CHECK(settlement_state IN ('PENDING','CONFIRMED'))`, `confirmed_at TEXT`, `created_at TEXT NOT NULL` |
| `parked_orders` | `id TEXT PRIMARY KEY`, `label TEXT NOT NULL`, `note TEXT`, `cart_payload_json TEXT NOT NULL`, `item_count INTEGER NOT NULL CHECK(item_count > 0)`, `subtotal_centavos INTEGER NOT NULL CHECK(subtotal_centavos >= 0)`, `created_by_user_id TEXT`, `created_by_role TEXT`, `created_at TEXT NOT NULL` |
| `customers` | `id TEXT PRIMARY KEY`, `name TEXT NOT NULL`, `phone TEXT`, `member_code TEXT`, `points_balance INTEGER NOT NULL DEFAULT 0`, `created_at TEXT NOT NULL`, `updated_at TEXT NOT NULL` |
| `loyalty_transactions` | `id INTEGER PRIMARY KEY AUTOINCREMENT`, `event_key TEXT NOT NULL UNIQUE`, `customer_id TEXT NOT NULL REFERENCES customers(id)`, `sale_id TEXT`, `refund_id TEXT`, `transaction_type TEXT NOT NULL CHECK(transaction_type IN ('EARN','REDEEM','VOID_REVERSAL','REFUND_CLAWBACK','MANUAL_ADJUST'))`, `points_delta INTEGER NOT NULL CHECK(points_delta != 0)`, `balance_after INTEGER NOT NULL`, `authorized_by_user_id TEXT`, `authorized_by_role TEXT`, `reason TEXT`, `created_at TEXT NOT NULL` |
| `app_store_identity` | `id INTEGER PRIMARY KEY CHECK(id = 1)`, `store_uuid TEXT NOT NULL UNIQUE`, `license_token TEXT`, `last_seen_utc TEXT` |

### Indexes and database guards

Indexes are created for drawer movements by shift and a partial unique
`drawer_movements_single_opening_float_idx` (one `OPENING_FLOAT` per shift);
refunds by original sale; refund items by refund and sale item; settlements by
refund; payments/items by sale; parked orders by creation time; customers'
non-empty phone and member code (each partial unique); loyalty transactions by
customer/id, sale, and refund; and receipts/queued sales by shift. Foreign keys
declared in this schema are the refund-item and settlement references to
`sale_refunds`, and the loyalty customer reference. Several sale IDs are
application-level relationships rather than SQL foreign keys.

Triggers enforce:

- append-only `drawer_movements`, `loyalty_transactions`, `sale_refunds`, and
  `sale_refund_items`;
- drawer events and new/shift-rebound receipt or queue records only while their
  shift is open;
- one frozen Z snapshot on close, immutable closed shifts/opening float, and no
  shift deletion;
- refund insertion only into an open refund shift; a settlement can only
  transition from `PENDING` to `CONFIRMED`, with its other data unchanged, and
  settlements cannot be deleted;
- immutable/deletion-protected `app_store_identity.store_uuid` (the row itself
  cannot be deleted or inserted a second time).

### Migration history

| Version | Change |
|---|---|
| v1 | Base catalog, staff, app data, business day/current shift, queue, and receipt tables. |
| v2 | Tenant, entitlement, receipt-settings, and product-batch contract tables. |
| v3 | Singleton `store_settings`, including stock/void and tax settings. |
| v4 | Singleton `local_profile` for standalone store setup. |
| v5 | Cart-void audit log and POS sequences; receipt reprint and queue operation metadata. |
| v6 | Stock movement history and related inventory support. |
| v7 | Explicit OPEN/CLOSED shifts, shift association, and shift/snapshot guards. |
| v8 | Physical drawer ledger, refunds, refund lines/settlements, and audit guards. |
| v9 | Drawer-ledger rebuild plus signed amount constraints, indexes, and append-only/open-shift guards. |
| v10 | Centavo sale/payment/item accounting, tax snapshots, and receipt/queue accounting fields. |
| v11 | Parked orders, open-price sale/refund lines, and nullable refund product IDs. |
| v12 | Points customers and append-only loyalty transactions; historical product cost fields. |
| v13 | Logo/QR BLOBs, product thumbnails, POS appearance settings, and theme/view preferences. |
| v14 | Thermal printer preferences. |
| v15 | Immutable local Store UUID and offline license identity. |

On a new database the current schema is assembled directly; the migration
sequence above is the upgrade path for older databases.

## Accounting and tax model

`lib/core/accounting/accounting.dart` and the POS use integer centavos for
sale, payment, refund, and drawer calculations. Product bootstrap/import and
CSV boundaries still expose peso-valued `selling_price`/`cost_price` decimals;
conversion into transaction amounts rounds to the nearest centavo. The
backend contract calls out this compatibility boundary.

The tax regimes are `VAT_REGISTERED`, `NON_VAT`, and `PERCENTAGE_TAX` on the
wire (Dart enum identifiers are `vatRegistered`, `nonVat`, and
`percentageTax`). `vat_rate` defaults to 12.0 and is validated from 0 to 100.
VAT uses integer basis points. Percentage Tax adds no customer-facing tax and
sets `accountantReviewRequired`.

Line discounts are applied before the one selected cart-wide policy. The UI
does not combine a cart promo, loyalty redemption, and SC/PWD discount with
each other; line discounts can coexist. Cart discounts are apportioned over
post-line-discount lines with the largest-remainder method and ascending
`line_index` tie-break. SC/PWD calculation is per eligible line only.

## Media and single-file portability

`PosImageCodec` normalizes product thumbnails to JPEG, at most 128×128 and
32 KiB. Branding (store logo and static GCash/Maya QR) is PNG, at most 256×256
and 64 KiB. The resulting image bytes are stored in SQLite BLOB columns.

`PosDatabase.exportBackup` checkpoints SQLite WAL state before copying the
database file. The `.db` includes the local Store UUID/license identity,
settings, product and branding images, staff verifiers, receipts, sequences,
and pending local data. Restoring the file therefore preserves the original
store identity; protect backups as sensitive store records.

## Hardware and platform bridges

- **Windows:** `WindowsRawPrintSpooler` uses FFI to `winspool.drv` (`OpenPrinterW`,
  `StartDocPrinterW`, `WritePrinter`, and related calls) to send RAW ESC/POS
  bytes to an installed spooler printer.
- **Android:** `MainActivity.kt` exposes
  `MethodChannel('ca_pos_mobile/printer')`, with `listBluetoothPrinters` and
  `printBytes`. It discovers paired Bluetooth devices and sends bytes over
  RFCOMM; Android 12+ requests `BLUETOOTH_CONNECT`.
- **ESC/POS:** 58 mm uses 32 columns and 80 mm uses 48. A cash drawer kick is
  sent as an ESC/POS pulse on pin 2 or 5. Print failures remain visible and can
  be retried from the receipt/report UI.
- **Admin portal:** the native embedded WebView is supported on Android/iOS;
  desktop presents a short-lived link for copying into a browser. WebView
  navigation is restricted to the configured origin.
- **Local development:** Android manifest permits cleartext HTTP and includes
  INTERNET, CAMERA, and Bluetooth permissions. Keep HTTP for LAN/emulator
  development only; production should use HTTPS.

POS modes are `TOUCH_TILE` and `SCAN_FIRST`; shortcuts are F2 (focus product
search), F3 (browse catalog), F4 (park order), and F8 (checkout). Theme keys
are `EMERALD`, `OCEAN`, `AMBER`, and `SLATE`. The semantic positive, warning,
and danger tokens in `PosSemanticColors` remain locked across theme changes.

## Implementation notes for refactors

- Bootstrap must provide the `tenant`, `entitlements`, `receipt_settings`,
  `store_settings`, `categories`, `products`, `staff`, `loyalty_program`,
  `loyalty_customers`, `business_day`, `current_shift`, and
  `latest_z_reading` data consumed by `hydrate`.
- Product images/settings that are local BLOBs or preferences are preserved
  during hydration; do not assume bootstrap owns them.
- Receipt printing currently labels VAT as “12% VAT” even though calculation
  uses configurable `vat_rate`; a backend that permits other rates should make
  the receipt label/rate agree.
- The frozen Z snapshot contains both snake_case and camelCase compatibility
  keys. See the exact list in
  [BACKEND_REFACTOR_CONTRACT.md](BACKEND_REFACTOR_CONTRACT.md).
