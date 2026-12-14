# Mobile API Contract

This contract describes the mobile API currently implemented by the Laravel
backend. It is intended for clients that need to authenticate, bootstrap
offline POS data, manage shifts and business days, and synchronize sales.

## Current cross-repository contract

The following live response fields supersede older examples later in this
document. `POST /api/v1/mobile/auth/login`, `GET /api/v1/mobile/auth/me`, and
`GET /api/v1/mobile/bootstrap` share the identity fields below; login adds the
top-level `token`. Login and bootstrap both return the user's current
`stores` array (`store_uuid`, `name`).

Both login and bootstrap also return server-derived backoffice capabilities:

```json
{
  "permissions": {
    "can_manage_catalog": true,
    "can_adjust_stock": true,
    "can_manage_staff": false
  }
}
```

Clients must use these flags for Cloud Mode controls; the server remains
authoritative and enforces the same permissions on every write request.
`tenant_admin` owners can manage all three areas, `manager` accounts can manage
catalog and stock, and `tenant_user` staff cannot manage backoffice data.

- `entitlements.plan`: `id`, `name`, `slug`, and SaaS `code` (`starter_free`,
  `cloud_standard`, or `cloud_premium`).
- `entitlements.features` and `entitlements.limits`: the feature flags and
  limits for that SaaS plan. `available_modules`, `enabled_modules`, and
  `archetype_modules` remain separate lists.
- `subscription`: `status`, `cancel_at_period_end`, `trial_ends_at`,
  `current_period_end`, and `grace_period_ends_at`. Dates are ISO-8601 strings
  or `null`; `status` is a string or `null`.
- Identity `store_settings`: `allow_negative_stock`,
  `require_pin_for_line_void`, `vat_registered`, `vat_rate`, `payment_config`,
  and `updated_at`. Bootstrap additionally returns the selected
  `store_uuid` and `tax_regime`. `StoreSetting.vat_registered` and `vat_rate`
  are authoritative for mobile bootstrap; `tax_regime` is `VAT_REGISTERED`
  when registered and `NON_VAT` otherwise.
- `receipt_settings.receipt_tin` and
  `receipt_settings.receipt_header_note` are the canonical receipt keys.

The Cloud client uses this persisted SaaS entitlement payload in Cloud mode.
`CAPOS1` signature verification is for Standalone mode only and must not write
to or override Cloud entitlements.

`PATCH /api/v1/mobile/store-settings` requires the selected authorized
`store_uuid` and the current `store_settings.updated_at`. It accepts partial
updates: owners (`tenant_admin`) may update store identity, receipt settings,
payment flags, store mode, VAT settings, and shared POS controls; managers may
update only `allow_negative_stock` and `require_pin_for_line_void`; staff are
forbidden. The settings are workspace-wide. A successful response contains
canonical `store_settings`; stale updates return `409` and must be refreshed
from bootstrap. Cloud receipt saves must retain the current `receipt_tin` and
`receipt_header_note` values when editing other fields.

Authenticated POS/workspace mutation and settings routes enforce subscription
usability. Login/logout remain available; `POST /api/v1/mobile/sales/sync` is
also exempt so queued offline sales can replay. Sales sync remains subject to
its API quota. Each Cloud-queued sale must carry its originating `store_uuid`;
a per-sale UUID takes precedence over the optional top-level default UUID.
Store UUIDs are server branch IDs, not the local Standalone license ID.

The current mobile route set is: `POST /auth/login`, `POST /auth/logout`,
`GET /auth/me`, `GET /bootstrap`, `PATCH /store-settings`,
`POST|PATCH|DELETE /categories`, `POST|PATCH|DELETE /products`,
`POST /inventory/adjust`, `GET|POST /staff`, `PATCH /staff/{user}`,
`PATCH /staff/{user}/pin`,
`POST /admin-bridge-token`, `POST /pin/verify`,
`GET /business-day/current`, `POST /business-day/start`,
`POST /business-day/reopen`, `GET /business-day/z-reading-preview`,
`POST /business-day/end`, `POST /shifts/start`,
`GET /shifts/current/x-reading`, `POST /shifts/end`,
`GET|POST /loyalty/customers`, `POST /sales/sync`,
`GET /sales/{sale}/receipt`, `POST /refunds/sync`,
`POST /drawer/petty-cash/sync`, and `POST /loyalty/points/sync`.

## Mobile backoffice writes

Category and product creation, update, and archive routes are available at
`/categories` and `/products`. Owners and managers may use them. Category
requests accept `name`, optional `slug`, `sort_order`, `is_active`, and
`color` (`#RRGGBB`). Product requests accept `name`, `selling_price`, and the
supported catalog fields `sku`, `barcode`, `cost_price`, `category_id`,
`track_inventory`, `reorder_level`, `tax_category`, and `is_active`. Product
creation may include `stock_qty` and must identify the authorized
`store_uuid`; inventory adjustments always require `store_uuid`,
`product_id`, `type`, positive `quantity` (except `set`), and a `reason`.
Adjustment types are `stock_in`, `stock_out`, `set`, `damage`, `spoilage`, and
`adjustment`; the last also requires `direction` (`in` or `out`). Optional
`batch_number` and `expiry_date` require the workspace's expiry-tracking
entitlement.

`GET /staff` is Owner-only and returns tenant staff plus the current tenant's
store choices. `POST /staff` and `PATCH /staff/{user}` accept staff identity,
role, assigned `store_uuids`, active status, and optional POS/Manager PIN
changes. New staff require an email and password. `PATCH /staff/{user}/pin`
changes or clears PINs separately. Raw PIN values are accepted only in write
requests; verifier hashes are never returned. Staff management is restricted
to `tenant_admin`.

Cloud clients must send writes to the server first and refresh bootstrap after
success. They must not persist a Cloud Mode mutation locally before the server
confirms it. Standalone Mode remains local and does not use these routes.

## 1. Base URL, headers, and authentication

### Base URL

The mobile API prefix is:

```text
{APP_URL}/api/v1/mobile
```

`APP_URL` is deployment-specific (for example, `http://127.0.0.1:8000` in a
local development setup). Production clients must use the deployment's HTTPS
origin. The API does not publish one fixed hostname.

### Headers

For JSON requests:

```http
Accept: application/json
Content-Type: application/json
```

All authenticated requests must also send the Sanctum personal access token:

```http
Authorization: Bearer {token}
```

The `token` value is the exact opaque string returned by login; do not strip
its `|` or prefix. It is not a JWT. Send it as a bearer token, not in a query
parameter or request body.

### `POST /auth/login`

Full path: `POST /api/v1/mobile/auth/login`

Rate limit: 10 requests per minute.

Request:

```json
{
  "email": "cashier@example.test",
  "password": "secret",
  "device_name": "android-register-01"
}
```

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `email` | string | Yes | Valid email |
| `password` | string | Yes | String |
| `device_name` | string | Yes | Maximum 255 characters |

Successful response: `200 OK`

```json
{
  "token": "1|opaque-sanctum-token",
  "user": {
    "id": 25,
    "name": "Cashier",
    "email": "cashier@example.test",
    "role": "tenant_user"
  },
  "stores": [
    {"store_uuid": "8c60b561-c6a1-4fdb-b7bc-37fe25133fe9", "name": "Demo Store"}
  ],
  "tenant": {
    "id": 7,
    "uuid": "8c60b561-c6a1-4fdb-b7bc-37fe25133fe9",
    "name": "Demo Store",
    "slug": "demo-store",
    "status": "active",
    "store_archetype": "retail"
  },
  "entitlements": {
    "plan": {
      "id": 2,
      "name": "Premium",
      "slug": "premium",
      "code": "cloud_premium"
    },
    "features": {"multi_branch": true, "premium_themes": true},
    "limits": {"max_stores": 3},
    "available_modules": ["retail", "cafe", "restaurant", "weight_bulk", "loyalty"],
    "enabled_modules": ["retail"],
    "archetype_modules": ["retail"]
  },
  "subscription": {
    "status": "active",
    "cancel_at_period_end": false,
    "trial_ends_at": null,
    "current_period_end": "2027-01-13T00:00:00+00:00",
    "grace_period_ends_at": null
  },
  "store_settings": {
    "allow_negative_stock": true,
    "require_pin_for_line_void": false,
    "vat_registered": false,
    "vat_rate": "12.00",
    "payment_config": {"cash": {"enabled": true}},
    "updated_at": "2026-12-13T00:00:00+00:00"
  },
  "receipt_settings": {
    "store_name": "Demo Store",
    "store_mode": "retail",
    "store_address": null,
    "contact_number": null,
    "receipt_header_note": null,
    "receipt_address": null,
    "receipt_contact": null,
    "receipt_tin": null,
    "receipt_footer": null,
    "receipt_footer_note": "Thank you for supporting local!",
    "receipt_paper_width": "58mm"
  }
}
```

All identity fields above are returned. `uuid`, addresses, contact details,
notes, and other nullable settings can be `null`. The example values are
illustrative, not fixed identifiers or values.

Logging in again with the same `device_name` deletes that user's existing
token(s) with the same name before creating the new token. A token name is
therefore a per-user device/session slot.

### `POST /auth/logout`

Full path: `POST /api/v1/mobile/auth/logout`

Requires a valid bearer token. Rate limit: 30 requests per minute.

Request body: none required.

Successful response: `200 OK`

```json
{
  "message": "Logged out."
}
```

The current access token is deleted. Other tokens with different names are not
revoked.

### `GET /auth/me`

Full path: `GET /api/v1/mobile/auth/me`

Requires a valid bearer token. Rate limit: 60 requests per minute.

Successful response: `200 OK`. It is the same identity object as the login
response, without the top-level `token`:

```json
{
  "user": {
    "id": 25,
    "name": "Cashier",
    "email": "cashier@example.test",
    "role": "tenant_user"
  },
  "stores": [
    {"store_uuid": "8c60b561-c6a1-4fdb-b7bc-37fe25133fe9", "name": "Demo Store"}
  ],
  "tenant": {
    "id": 7,
    "uuid": "8c60b561-c6a1-4fdb-b7bc-37fe25133fe9",
    "name": "Demo Store",
    "slug": "demo-store",
    "status": "active",
    "store_archetype": "retail"
  },
  "entitlements": {
    "plan": {
      "id": 2,
      "name": "Premium",
      "slug": "premium",
      "code": "cloud_premium"
    },
    "features": {"multi_branch": true, "premium_themes": true},
    "limits": {"max_stores": 3},
    "available_modules": ["retail", "cafe", "restaurant", "weight_bulk", "loyalty"],
    "enabled_modules": ["retail"],
    "archetype_modules": ["retail"]
  },
  "subscription": {
    "status": "active",
    "cancel_at_period_end": false,
    "trial_ends_at": null,
    "current_period_end": "2027-01-13T00:00:00+00:00",
    "grace_period_ends_at": null
  },
  "store_settings": {
    "allow_negative_stock": true,
    "require_pin_for_line_void": false,
    "vat_registered": false,
    "vat_rate": "12.00",
    "payment_config": {"cash": {"enabled": true}},
    "updated_at": "2026-12-13T00:00:00+00:00"
  },
  "receipt_settings": {
    "store_name": "Demo Store",
    "store_mode": "retail",
    "store_address": null,
    "contact_number": null,
    "receipt_header_note": null,
    "receipt_address": null,
    "receipt_contact": null,
    "receipt_tin": null,
    "receipt_footer": null,
    "receipt_footer_note": "Thank you for supporting local!",
    "receipt_paper_width": "58mm"
  }
}
```

Values are illustrative; field names and types match the login identity
schema.

### Error responses

The relevant HTTP statuses are:

| Status | Meaning | Typical response |
| --- | --- | --- |
| `401 Unauthorized` | Missing, invalid, expired, or revoked bearer token on a protected endpoint | `{"message":"Unauthenticated."}` |
| `403 Forbidden` | Authenticated user is not allowed to perform the operation, or an entitlement/loyalty gate denies it | `{"message":"Forbidden"}` or a controller-provided `message` |
| `422 Unprocessable Content` | Invalid request fields, invalid login credentials, inactive/non-tenant login, or a failed business rule | `{"message":"The given data was invalid.","errors":{"field":["reason"]}}` |
| `429 Too Many Requests` | The endpoint's `throttle` limit was exceeded | Laravel throttle response with a `message` |

For login, invalid credentials, inactive accounts, platform administrators,
missing tenant membership, or a non-active tenant all return `422` with the
validation error under `errors.email`. Missing required login fields also
return `422`. `401` is the unauthenticated response for protected endpoints;
it is not the invalid-login response.

`403` and `422` may occur on POS operations, bootstrap-related entitlement
gates, or loyalty routes in addition to the auth endpoints. Rate limits are
per route as listed here; the POS endpoint limits are listed in their sections
below.

## 2. Offline POS PIN verification

The verifier is generated by `PosPinService`. Given PIN text `P` and salt
string `S`, calculate:

```text
verifier = lowercase_hex(SHA-256(UTF-8(S + ":" + P)))
```

Exact encoding and concatenation rules:

1. The salt is generated from 16 random bytes and represented as 32 lowercase
   hexadecimal ASCII characters (`bin2hex(random_bytes(16))`).
2. Do **not** hex-decode the salt. Use its 32 ASCII hex characters as part of
   the message.
3. Concatenate salt, one literal ASCII colon (`:`), then the PIN digits, with
   no whitespace, newline, or other delimiter.
4. SHA-256 hashes those UTF-8 bytes.
5. Encode the digest as 64 lowercase hexadecimal characters. It is **not**
   Base64 and is not the salted Laravel password hash.

Example pseudocode:

```text
messageBytes = UTF8(offline_verifier.salt + ":" + enteredPin)
computedHash = lowercaseHex(SHA256(messageBytes))
matches = constantTimeCompare(computedHash, offline_verifier.hash)
```

Relevant fields:

```json
{
  "offline_verifier": {
    "salt": "32-lowercase-hex-characters",
    "hash": "64-lowercase-hex-characters"
  }
}
```

`GET /api/v1/mobile/bootstrap` includes `staff[].offline_verifier`; a staff
member without all three server PIN fields has `offline_verifier: null`.
`POST /api/v1/mobile/pin/verify` returns the same verifier shape in each
matching user's `offline_verifier`. The backend's server-side PIN lookup
checks the Laravel password hash; the offline verifier is for client-side
offline comparison, not a replacement server credential.

## 3. Bootstrap

### `GET /api/v1/mobile/bootstrap`

Requires a valid bearer token and tenant context. Rate limit: 30 requests per
minute.

Successful response: `200 OK`.

Top-level schema:

```json
{
  "tenant": {},
  "stores": [],
  "entitlements": {
    "plan": {"id": 2, "name": "Premium", "slug": "premium", "code": "cloud_premium"},
    "features": {},
    "limits": {},
    "available_modules": [],
    "enabled_modules": [],
    "archetype_modules": []
  },
  "subscription": {
    "status": "active",
    "cancel_at_period_end": false,
    "trial_ends_at": null,
    "current_period_end": null,
    "grace_period_ends_at": null
  },
  "store_settings": {
    "allow_negative_stock": true,
    "require_pin_for_line_void": false,
    "vat_registered": false,
    "vat_rate": "12.00",
    "tax_regime": "NON_VAT",
    "payment_config": {},
    "updated_at": null,
    "store_uuid": "550e8400-e29b-41d4-a716-446655440000"
  },
  "receipt_settings": {},
  "categories": [],
  "products": [],
  "staff": [],
  "loyalty_program": null,
  "loyalty_customers": [],
  "business_day": null,
  "current_shift": null,
  "latest_z_reading": null,
  "synced_at": "2026-12-08T12:00:00+00:00"
}
```

#### Tenant, entitlements, and receipt settings

These are the identity payload fields described under login:

- `tenant`: `id`, `uuid`, `name`, `slug`, `status`, `store_archetype`.
- `stores`: authorized branches with `store_uuid` and `name`.
- `entitlements.plan`: `id`, `name`, `slug`, and SaaS `code`.
- `entitlements.features` and `entitlements.limits`: plan feature flags and
  limits; available, enabled, and archetype module lists are separate.
- `subscription`: billing `status`, cancellation flag, and trial, period, and
  grace-period dates.
- `entitlements.available_modules`: modules permitted by the active plan.
- `entitlements.enabled_modules`: configured modules intersected with the
  modules available on the plan.
- `entitlements.archetype_modules`: module key(s) belonging to the selected
  store archetype.
- `store_settings`: `allow_negative_stock`, `require_pin_for_line_void`,
  VAT registration/rate, `payment_config`, and `updated_at`; bootstrap adds
  the selected `store_uuid` and derived `tax_regime`.
- `receipt_settings`: `store_name`, `store_mode`, `store_address`,
  `contact_number`, `receipt_header_note`, `receipt_address`,
  `receipt_contact`, `receipt_tin`, `receipt_footer`,
  `receipt_footer_note`, and `receipt_paper_width`.
  `store_settings` also includes the workspace settings `updated_at` precondition
  and safe payment-method enabled flags (`payment_config`); PIN hashes and payment
  QR storage paths are not returned.

`receipt_paper_width` is `58mm` or `80mm`; if no setting is present, the API
defaults to `58mm`. The fallback `receipt_footer_note` is
`"Thank you for supporting local!"`.

### `PATCH /api/v1/mobile/store-settings`

The request includes the selected authorized `store_uuid` and the current
`store_settings.updated_at` value. Settings are workspace-wide, even when a
specific branch is selected. Owners (`tenant_admin`) can update store identity,
receipt rules, payment methods, business store mode, VAT settings, and the
shared POS controls. Managers can update only `allow_negative_stock` and
`require_pin_for_line_void`; staff receive `403`.

A stale `updated_at` returns `409 Conflict`. Refresh bootstrap and review the
canonical settings before retrying. Cloud workspace changes are online-only and
are never queued or saved as local overrides. Device preferences such as POS
view, theme, printer, and cash-drawer configuration remain local and survive
bootstrap hydration. Standalone mode continues to save settings locally.

#### Archetypes and module keys

The six store archetypes and their entitlement module keys are:

| Archetype key | Display name | `archetype_modules` |
| --- | --- | --- |
| `retail` | Retail | `["retail"]` |
| `cafe` | Cafe | `["cafe"]` |
| `restaurant` | Restaurant | `["restaurant"]` |
| `specialty_expiry` | Pharmacy & Specialty | `["specialty_expiry"]` |
| `service` | Services | `["service"]` |
| `weight_bulk` | Weight & Bulk | `["weight_bulk"]` |

`loyalty` is an additional module key (`Cafe Loyalty` in the module options),
not a store archetype. Available module keys depend on the tenant's plan; the
current plan's configured `limits_json.modules` takes precedence. If no module
list is configured, the fallback sets are: Free/default
`retail,cafe`; Standard `retail,cafe,restaurant,weight_bulk,loyalty`; Premium
all six archetype keys plus `loyalty`.

#### Categories

Each active category is serialized with exactly:

```json
{
  "id": 12,
  "name": "Drinks",
  "slug": "drinks",
  "sort_order": 0
}
```

Categories are ordered by `sort_order`, then `name`.

#### Products

Each active product includes these base fields:

```json
{
  "id": 81,
  "category_id": 12,
  "name": "Sample item",
  "sku": "SKU-81",
  "barcode": null,
  "image_path": null,
  "cost_price": "10.00",
  "selling_price": "15.00",
  "wholesale_price": "13.00",
  "stock_qty": "5.00",
  "low_stock_threshold": "5.00",
  "unit_name": "pcs",
  "purchase_unit_name": null,
  "units_per_purchase": "1.00",
  "has_variants": false,
  "track_inventory": true,
  "notes": null,
  "batch_number": null,
  "expiry_date": null,
  "allows_decimal_quantity": false,
  "active_batches": [],
  "variants": [],
  "modifiers": []
}
```

Money and decimal model attributes may be serialized as decimal strings.
`allows_decimal_quantity` is true when the tenant archetype is `weight_bulk`,
or when the lowercased `unit_name` is one of `kg`, `g`, `gram`, `grams`, `l`,
`ml`, `liter`, `litre`, `m`, `meter`, or `metre`.

`active_batches` contains non-expired `stock_in` inventory batches with a
batch number, ordered by expiry date:

```json
{
  "batch_number": "BATCH-1",
  "expiry_date": "2027-01-31",
  "qty_change": "10.00",
  "qty_after": "20.00"
}
```

If there are no qualifying batch logs but the product has a batch number and
its expiry date is absent, today, or in the future, a product-level fallback
entry is returned. Its `qty_change` is `null`, and `qty_after` is the product's
`stock_qty`. `active_batches` is always an array.

`variants` contains active related variant model records (`id`, `product_id`,
`name`, `sku`, `barcode`, `cost_price`, `selling_price`, `is_active`, and
timestamps). `modifiers` contains active related modifier records
(`id`, `name`, `additional_price`, `is_active`, timestamps, and the Eloquent
`pivot` relation data).

#### Staff and offline PIN verifier

Each active staff record is:

```json
{
  "id": 25,
  "name": "Cashier",
  "role": "tenant_user",
  "commission_rate": "0.00",
  "offline_verifier": {
    "salt": "32-lowercase-hex-characters",
    "hash": "64-lowercase-hex-characters"
  }
}
```

`offline_verifier` can be `null`. Raw server PIN/password hashes and PIN
values are not returned.

#### Loyalty data

If loyalty is both plan-available and configured/enabled for the store,
`loyalty_program` contains:

```json
{
  "is_enabled": true,
  "program_name": "Cafe Rewards",
  "stamps_required": 10,
  "reward_type": "fixed_discount",
  "reward_value": "100.00",
  "qualifying_category_ids": null
}
```

`reward_type` is `fixed_discount` or `free_item`;
`qualifying_category_ids` is an array of category IDs or `null`. Otherwise
`loyalty_program` is `null`. When the loyalty module is plan-available,
`loyalty_customers` is an array of `{id, name, phone, stamps_balance,
lifetime_stamps}`; otherwise it is `[]`.

#### Active business day and shift

`business_day` is `null` when no day is open; otherwise it has the same
`readingPayload` shape used by the business-day read endpoints (see section
5). `current_shift` is `null` or:

```json
{
  "uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
  "business_day_id": 3,
  "opened_at": "2026-12-08T08:00:00.000000Z",
  "opening_cash": "500.00",
  "status": "open"
}
```

This shift is the latest open shift for the authenticated user. `latest_z_reading`
is `null` or contains only `business_date`, `z_reading_number`, `closed_at`,
`cumulative_grand_total`, and `net_sales`. `synced_at` is an ISO-8601 server
timestamp.

## 4. POS operations

All routes in this section require `Authorization: Bearer {token}` and tenant
context.

### PIN verification

`POST /api/v1/mobile/pin/verify` — 10 requests per minute.

Request:

```json
{
  "pin": "111111",
  "user_id": 25
}
```

`pin` is required and must contain 4–6 digits. `user_id` is optional, integer,
and tenant-scoped. Only active team members with a matching PIN are returned.

Success: `200 OK`

```json
{
  "matches": [
    {
      "user": {"id": 25, "name": "Cashier", "role": "tenant_user"},
      "offline_verifier": {
        "salt": "32-lowercase-hex-characters",
        "hash": "64-lowercase-hex-characters"
      }
    }
  ]
}
```

If the PIN matches no active user, the endpoint returns `422` with an error
under `errors.pin`. Multiple users can be returned if they share the PIN.

### Business day

#### `GET /api/v1/mobile/business-day/current`

Rate limit: 60 requests per minute.

Success: `200 OK`

```json
{
  "business_day": null,
  "latest_z_reading": null,
  "generated_at": "2026-12-08T12:00:00+00:00"
}
```

`business_day` is `null` or the full day reading object. `latest_z_reading` is
`null` or the latest closed business-day Eloquent record (all visible columns,
including its identifiers and timestamps). `generated_at` is ISO-8601.

#### `POST /api/v1/mobile/business-day/start`

Rate limit: 5 requests per minute. The authenticated actor must be a
`tenant_admin` or `manager`, and a tenant-admin/manager PIN must match.

Request:

```json
{
  "pin": "123456",
  "notes": "Opening notes"
}
```

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `pin` | string | Yes | 4–6 digits; must match an active tenant admin or manager |
| `notes` | string or `null` | No | Maximum 2,000 characters |

Success: `201 Created`, with `business_day` as the created BusinessDay record.
Its visible fields are `id`, `tenant_id`, `business_date`, `z_reading_number`,
`status`, `opened_by`, `opened_at`, `closed_by`, `closed_at`,
`opening_float_total`, `gross_sales`, `discounts_total`,
`loyalty_discounts_total`, `net_sales`, `cash_total`, `gcash_total`,
`maya_total`, `expected_cash_total`, `actual_cash_total`,
`cash_variance_total`, `transactions_count`, `voided_count`,
`first_receipt_no`, `last_receipt_no`, `cumulative_grand_total`, `notes`,
`created_at`, and `updated_at`. Nullable values are returned as `null`.

Only one business day may be open for the tenant, and a business date cannot
be reopened after it has already been closed.

#### `GET /api/v1/mobile/business-day/z-reading-preview`

Rate limit: 30 requests per minute.

Success: `200 OK`

```json
{
  "business_day": {
    "id": 3,
    "business_date": "2026-12-08",
    "z_reading_number": null,
    "status": "open",
    "opened_at": "2026-12-08T08:00:00.000000Z",
    "closed_at": null,
    "opening_float_total": "500.00",
    "gross_sales": "0.00",
    "discounts_total": "0.00",
    "loyalty_discounts_total": "0.00",
    "net_sales": "0.00",
    "cash_total": "0.00",
    "gcash_total": "0.00",
    "maya_total": "0.00",
    "expected_cash_total": "500.00",
    "actual_cash_total": "0.00",
    "cash_variance_total": "0.00",
    "transactions_count": 0,
    "voided_count": 0,
    "first_receipt_no": null,
    "last_receipt_no": null,
    "cumulative_grand_total": "0.00",
    "notes": null,
    "live_totals": {}
  },
  "can_close": true,
  "open_shifts_count": 0,
  "message": "All cashier shifts are closed."
}
```

`live_totals` contains the calculated totals below. Monetary values are
rounded to two decimal places:

`opening_float_total`, `gross_sales`, `discounts_total`,
`loyalty_discounts_total`, `net_sales`, `cash_total`, `gcash_total`,
`maya_total`, `expected_cash_total`, `actual_cash_total`,
`cash_variance_total`, `transactions_count`, `voided_count`,
`first_receipt_no`, `last_receipt_no`, `open_shifts_count`, and
`daily_order_count`.

`can_close` is true only when `open_shifts_count` is zero. If no day is open,
the request returns `422` under `errors.business_day`.

#### `POST /api/v1/mobile/business-day/end`

Rate limit: 5 requests per minute. The authenticated actor must be a
`tenant_admin` or `manager`, and a tenant-admin/manager PIN must match.
Every cashier shift for the day must already be closed.

Request: same fields and validation as business-day start:

```json
{
  "pin": "123456",
  "notes": "Closing notes"
}
```

Success: `200 OK`

```json
{
  "business_day": {
    "id": 3,
    "business_date": "2026-12-08",
    "z_reading_number": 1,
    "status": "closed",
    "opened_at": "2026-12-08T08:00:00.000000Z",
    "closed_at": "2026-12-08T17:00:00.000000Z",
    "opening_float_total": "500.00",
    "gross_sales": "1000.00",
    "discounts_total": "0.00",
    "loyalty_discounts_total": "0.00",
    "net_sales": "1000.00",
    "cash_total": "1000.00",
    "gcash_total": "0.00",
    "maya_total": "0.00",
    "expected_cash_total": "1500.00",
    "actual_cash_total": "1500.00",
    "cash_variance_total": "0.00",
    "transactions_count": 1,
    "voided_count": 0,
    "first_receipt_no": "R-001",
    "last_receipt_no": "R-001",
    "cumulative_grand_total": "1000.00",
    "notes": "Closing notes",
    "live_totals": {}
  },
  "closed_by": {"id": 1, "name": "Store Owner"}
}
```

The response's `business_day` uses the reading payload and includes
`live_totals` (the stored final totals), not the full model row. It assigns
the next Z-reading number and updates the cumulative grand total. Open shifts
produce `422` under `errors.shifts`.

### Shift

#### `POST /api/v1/mobile/shifts/start`

Rate limit: 10 requests per minute. An open business day is required.

Request:

```json
{
  "uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
  "pin": "111111",
  "cashier_id": 25,
  "opening_cash": 500,
  "device_name": "android-register-01"
}
```

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `uuid` | string | Yes | UUID |
| `pin` | string | Yes | 4–6 digits; must match the selected active cashier |
| `cashier_id` | integer | No | Active tenant user; defaults to authenticated user; selecting another cashier requires tenant admin |
| `opening_cash` | number | Yes | Minimum 0 |
| `device_name` | string | No | Maximum 255 characters |

Success: `201 Created`

```json
{
  "shift": {
    "uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
    "cashier_id": 25,
    "business_day_id": 3,
    "device_name": "android-register-01",
    "opened_at": "2026-12-08T08:00:00.000000Z",
    "closed_at": null,
    "opening_cash": "500.00",
    "total_cash_sales": "0.00",
    "total_ewallet_sales": "0.00",
    "total_cash_in": "0.00",
    "total_cash_out": "0.00",
    "expected_cash": "500.00",
    "actual_cash": null,
    "short_over": null,
    "status": "open",
    "notes": null
  }
}
```

An already-open shift with the same UUID and cashier is returned idempotently
with `201`; reusing the UUID for a different cashier or a closed shift is a
`422`.

#### `GET /api/v1/mobile/shifts/current/x-reading`

Rate limit: 30 requests per minute. A cashier sees their latest open shift.
A tenant admin may pass `?shift_uuid={uuid}` to select an open shift; without
it, the latest open shift is selected.

Success: `200 OK`

```json
{
  "reading": "X-Reading",
  "shift": {
    "uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
    "cashier_id": 25,
    "opened_at": "2026-12-08T08:00:00.000000Z",
    "opening_cash": "500.00",
    "status": "open"
  },
  "totals": {
    "opening_float": 500,
    "cash_sales": 0,
    "gcash_sales": 0,
    "maya_sales": 0,
    "other_digital_sales": 0,
    "discounts": 0,
    "loyalty_discounts": 0,
    "net_sales": 0,
    "transactions_count": 0,
    "expected_cash": 500,
    "actual_cash": null,
    "variance": null
  },
  "generated_at": "2026-12-08T12:00:00+00:00"
}
```

#### `POST /api/v1/mobile/shifts/end`

Rate limit: 10 requests per minute.

Request:

```json
{
  "shift_uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
  "pin": "111111",
  "user_id": 25,
  "actual_cash": 1500
}
```

| Field | Type | Required | Constraints |
| --- | --- | --- | --- |
| `shift_uuid` | string | Yes | Maximum 255 characters; identifies the shift |
| `pin` | string | Yes | 4–6 digits; cashier PIN or tenant-admin PIN |
| `user_id` | integer | No | Active user in this tenant, used to narrow PIN matching |
| `actual_cash` | number | Yes | Minimum 0 |

Success: `200 OK`

```json
{
  "shift": {
    "uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
    "cashier_id": 25,
    "business_day_id": 3,
    "device_name": "android-register-01",
    "opened_at": "2026-12-08T08:00:00.000000Z",
    "closed_at": "2026-12-08T17:00:00.000000Z",
    "opening_cash": "500.00",
    "total_cash_sales": "1000.00",
    "total_ewallet_sales": "0.00",
    "total_cash_in": "0.00",
    "total_cash_out": "0.00",
    "expected_cash": "1500.00",
    "actual_cash": "1500.00",
    "short_over": "0.00",
    "status": "closed",
    "notes": null
  },
  "cash_variance": "0.00",
  "digital_payment_total": "0.00"
}
```

The authenticated user must be the cashier or a tenant admin. The PIN must
match the cashier or an admin. Ending an already-closed or inaccessible shift
fails with `422` or `403`, respectively.

### Loyalty customer search and quick-add

Both routes require the tenant's loyalty entitlement and an enabled loyalty
program.

#### `GET /api/v1/mobile/loyalty/customers`

Rate limit: 60 requests per minute. Optional query parameter `search` is
matched against customer name or phone; results are alphabetically ordered
and capped at 50.

Success: `200 OK`

```json
{
  "customers": [
    {
      "id": 10,
      "name": "Mika Santos",
      "phone": "09170000001",
      "stamps_balance": 3,
      "lifetime_stamps": 13,
      "total_visits": 6
    }
  ]
}
```

#### `POST /api/v1/mobile/loyalty/customers`

Rate limit: 10 requests per minute.

Request:

```json
{
  "name": "New Member",
  "phone": "09189999999",
  "privacy_consent": true
}
```

`name` is required, string, maximum 255 characters. `phone` is required and
must match `09` followed by nine digits. `privacy_consent` is required and
must be accepted (`true`, `1`, `"1"`, `"yes"`, or `"on"` under Laravel
validation).

Success: `201 Created` for a new phone, `200 OK` when that phone already
exists:

```json
{
  "customer": {
    "id": 10,
    "name": "New Member",
    "phone": "09189999999",
    "stamps_balance": 0,
    "lifetime_stamps": 0,
    "total_visits": 0,
    "privacy_consent_at": "2026-12-08T12:00:00.000000Z"
  }
}
```

Existing customers are returned as stored; quick-add does not overwrite their
name or loyalty balances.

These stamp-customer routes do not require a `store_uuid` parameter.

## 5. Sales synchronization and receipt

### `POST /api/v1/mobile/sales/sync`

Rate limit: 30 requests per minute. Also subject to the tenant's API quota.

The endpoint accepts any one of these request forms:

```json
{"sales": [{"client_sale_id": "local-1", "...": "..."}]}
```

```json
{"sale": {"client_sale_id": "local-1", "...": "..."}}
```

```json
{"client_sale_id": "local-1", "...": "..."}
```

`sales` must be a non-empty array when provided. `sale` is wrapped into a
single-element batch; if neither wrapper is provided, the request body itself
is treated as one sale.

#### Sale identity and idempotency

Supply either:

- `client_sale_id`: nullable string, maximum 255 characters; or
- `uuid`: nullable valid UUID.

When `client_sale_id` is present, the server derives a stable sale UUID by
hashing the tenant's numeric ID, a colon, and the exact client ID with
SHA-256; it uses the first 32 lowercase hex characters, sets the UUID version
nibble to `5` and the RFC variant bits, then formats `8-4-4-4-12`. The
`client_sale_id` field is removed before normal sale validation. Reuse the
same client ID for retries. If there is no client ID, the supplied `uuid` is
used. A sale without either a usable client ID or UUID fails validation.

#### Sale request fields

```json
{
  "client_sale_id": "local-sale-0001",
  "shift_uuid": "b629dd13-ae82-4c0d-a654-7107cba60678",
  "order_number": "MOBILE-0001",
  "subtotal": 100.00,
  "discount_amount": 0.00,
  "discount_reason": null,
  "order_type": null,
  "table_label": null,
  "grand_total": 100.00,
  "total_cost": 60.00,
  "sold_at": "2026-12-08T10:00:00+08:00",
  "status": "completed",
  "offline_queued": true,
  "customer_id": null,
  "customer_snapshot": null,
  "loyalty_redeem": false,
  "loyalty_discount_php": 0.00,
  "loyalty_reward_item_uuid": null,
  "sale_items": [],
  "payments": []
}
```

| Field | Type | Required | Constraints / behavior |
| --- | --- | --- | --- |
| `uuid` | string | Alternative identity | Valid UUID when provided; generated from `client_sale_id` otherwise |
| `client_sale_id` | string | Alternative identity | Nullable, maximum 255 characters; normalized to deterministic UUID |
| `shift_uuid` | string | Yes | UUID of the associated shift |
| `order_number` | string | Yes | Maximum 255 characters |
| `subtotal` | number | Yes | Minimum 0; must equal sum of item `line_total` values within 0.01 |
| `discount_amount` | number or `null` | No | Minimum 0; overall sale discount |
| `discount_reason` | string or `null` | No | Maximum 255 characters |
| `order_type` | string or `null` | No | `dine_in`, `take_out`, or `delivery` |
| `table_label` | string or `null` | No | Maximum 100 characters |
| `grand_total` | number | Yes | Minimum 0; must equal `subtotal - discount_amount` within 0.01 |
| `total_cost` | number or `null` | No | Minimum 0; defaults to sum of item unit cost × quantity |
| `sold_at` | date/time string | Yes | Laravel date-parseable timestamp |
| `status` | string | No | `completed` or `voided`; defaults to completed |
| `offline_queued` | boolean | No | When false, sale requires an open shift |
| `customer_id` | integer or `null` | No | Existing customer in this tenant |
| `customer_snapshot` | object or `null` | No | Shape below; a new phone requires `privacy_consent: true` |
| `loyalty_redeem` | boolean | No | Must be true to apply a loyalty reward discount |
| `loyalty_discount_php` | number or `null` | No | Minimum 0; must be included in `discount_amount` and match the active reward on redemption |
| `loyalty_reward_item_uuid` | UUID or `null` | No | Required to identify the qualifying cart item for a free-item reward |
| `void_reason` | string | If voiding | Required when `status` is `voided`, maximum 1,000 characters |
| `manager_pin` | string | If voiding | Required when `status` is `voided`, 4–6 digits |

`customer_snapshot` fields:

```json
{
  "name": "New Member",
  "phone": "09189999999",
  "privacy_consent": true,
  "privacy_consent_at": "2026-12-08T10:00:00+08:00"
}
```

`name` and `phone` are required if the object is supplied; name is at most 255
characters and phone must match `09` plus nine digits. Consent and consent
timestamp are optional at the schema level, but consent must be true before
the service creates a new loyalty customer from the snapshot. An existing
customer with the phone may be resolved without creating a new record.

#### Line items

`sale_items` is required and must contain at least one item:

```json
{
  "uuid": "86bc0284-cf23-4d59-8d16-0b69958bd472",
  "product_id": 81,
  "product_variant_id": null,
  "product_name": "Sample item",
  "variant_name": null,
  "modifiers_json": null,
  "quantity": 1,
  "unit_cost": 10.00,
  "unit_price": 15.00,
  "line_total": 15.00,
  "assigned_staff_id": null,
  "service_status": null,
  "item_note": null,
  "unit_name": "pcs",
  "batch_number": null,
  "expiry_date": null
}
```

| Field | Type | Required | Constraints / behavior |
| --- | --- | --- | --- |
| `uuid` | string | Yes | UUID unique to the sale item |
| `product_id` | integer | Yes | Product ID belonging to this tenant |
| `product_variant_id` | integer or `null` | No | Variant ID belonging to this tenant and the specified product |
| `product_name` | string | Yes | Maximum 255 characters; sale snapshot |
| `variant_name` | string or `null` | No | Maximum 255 characters |
| `modifiers_json` | array or `null` | No | Modifier snapshot |
| `quantity` | number | Yes | Greater than 0; decimal values are accepted by the API |
| `unit_cost` | number | Yes | Minimum 0 |
| `unit_price` | number | Yes | Minimum 0 |
| `line_total` | number | Yes | Minimum 0; contributes to `subtotal` |
| `assigned_staff_id` | integer or `null` | No | Active staff ID in this tenant |
| `service_status` | string or `null` | No | `pending`, `ready`, or `claimed` |
| `item_note` | string or `null` | No | Maximum 1,000 characters |
| `unit_name` | string or `null` | No | Maximum 40 characters |
| `batch_number` | string or `null` | No | Maximum 255 characters |
| `expiry_date` | date or `null` | No | Date-parseable value |

Archetype-specific use of these shared fields:

- Retail: product/variant, quantities, prices, and inventory fields.
- Cafe: variants and `modifiers_json` may identify selected options/add-ons.
- Restaurant: sale-level `order_type` and `table_label`; item modifiers may
  also be supplied.
- `specialty_expiry`: line-item `batch_number` and `expiry_date` carry batch
  details.
- Service: `assigned_staff_id`, `service_status`, and `item_note` are
  supported. The server calculates commission from the assigned staff
  commission rate; the request does not set the commission amount.
- `weight_bulk`: send decimal `quantity` and the applicable `unit_name`.
  The API validates positive numeric quantity; it does not reject decimal
  quantities for other archetypes.

These are optional data fields in the shared sync contract; module/entitlement
availability is communicated in bootstrap. The server snapshots the item
fields and may default `unit_name`, `batch_number`, and `expiry_date` from the
product.

#### Senior/PWD discounts and loyalty

There are **no dedicated Senior/PWD request fields** in the mobile sale
validator (for example, no discount type, ID number, or senior/PWD flag).
Represent a Senior/PWD discount with the shared fields:

```json
{
  "discount_amount": 20.00,
  "discount_reason": "Senior/PWD (20%)"
}
```

The current Vue terminal calculates this reason's discount as 20% of subtotal
and rounds to two decimals. The mobile API itself treats it as an ordinary
discount: it checks total arithmetic, but does not independently verify the
20% rate, discount reason, or identity/document details.

Loyalty fields are `customer_id` or `customer_snapshot`, `loyalty_redeem`,
`loyalty_discount_php`, and (for a free-item reward)
`loyalty_reward_item_uuid`. A loyalty discount is part of the aggregate
`discount_amount`; `loyalty_discount_php` cannot exceed that total. The
service validates the member's balance and the amount against the enabled
program. When not redeeming, a positive loyalty discount or reward item UUID
is rejected. Qualifying stamps are earned for qualifying items after a
successful sale.

#### Payments

`payments` is required and must contain at least one payment:

```json
{
  "uuid": "63bd9999-92cf-4bb0-b8e8-b93a643b13a0",
  "method": "cash",
  "amount": 100.00,
  "amount_tendered": 100.00,
  "change_amount": 0.00,
  "reference_number": null,
  "paid_at": "2026-12-08T10:00:00+08:00"
}
```

`uuid` and `paid_at` are required. `method` must be `cash`, `gcash`, `maya`,
or `bank_transfer`. `amount` is required and at least 0.
`amount_tendered`, `change_amount`, and `reference_number` are optional;
numeric amounts must be at least 0 and reference is at most 255 characters.
The sum of payment `amount` values must equal `grand_total` within 0.01.

#### Sync response

Success: `200 OK`

```json
{
  "sales": [
    {
      "client_sale_id": "local-sale-0001",
      "receipt_no": "MOBILE-0001",
      "daily_order_no": 1,
      "sale": {},
      "loyalty": null,
      "payment_breakdown": [],
      "receipt_settings": {}
    }
  ],
  "errors": [],
  "synced_uuids": ["4f83b3db-0c1a-5e1a-8b5a-5e9bbd49a63e"]
}
```

Only successful sales appear in `sales`. Each successful response item
contains the request's `client_sale_id`, or the sale UUID if the request used
`uuid`; it then contains the receipt payload described below. `errors` is an
array of `{client_sale_id, message}` for individual sale failures.
`synced_uuids` lists successful server sale UUIDs. A request-level malformed
`sales` wrapper or invalid sale identity returns `422`; validly structured
batches can return `200` with per-sale entries in `errors`.

The same sale UUID is idempotent: retrying a synced sale returns its existing
sale rather than creating duplicate sale/items/loyalty transactions.

### `GET /api/v1/mobile/sales/{sale}/receipt`

Rate limit: 60 requests per minute.

`{sale}` may be the sale's integer database ID or UUID. The sale must be in
the authenticated tenant; otherwise the endpoint returns `404`.

Success: `200 OK`

```json
{
  "receipt_no": "MOBILE-0001",
  "daily_order_no": 1,
  "sale": {
    "uuid": "4f83b3db-0c1a-5e1a-8b5a-5e9bbd49a63e",
    "order_number": "MOBILE-0001",
    "daily_order_no": 1,
    "order_type": null,
    "table_label": null,
    "sold_at": "2026-12-08T10:00:00.000000Z",
    "subtotal": "100.00",
    "discount_amount": "0.00",
    "discount_reason": null,
    "loyalty_discount_php": "0.00",
    "grand_total": "100.00",
    "status": "completed",
    "offline_queued": true,
    "cashier": {"id": 25, "name": "Cashier"},
    "sale_items": [],
    "payments": [],
    "receipt_loyalty": null
  },
  "loyalty": null,
  "payment_breakdown": [
    {"method": "cash", "amount": 100, "count": 1}
  ],
  "receipt_settings": {}
}
```

`sale.sale_items` entries contain `uuid`, `product_id`, `product_name`,
`variant_name`, `modifiers_json`, `quantity`, `unit_name`, `unit_price`,
`line_total`, `item_note`, `batch_number`, `expiry_date`, `service_status`,
and `assigned_staff` (`{id, name}` or `null`).

`sale.payments` entries contain `method`, `amount`, `amount_tendered`,
`change_amount`, `reference_number`, and `paid_at`.

If the sale has a loyalty customer, both top-level `loyalty` and
`sale.receipt_loyalty` contain:

```json
{
  "customer": {"id": 10, "name": "Mika Santos", "phone": "09170000001"},
  "stamps_balance": 4,
  "stamps_earned": 1,
  "stamps_redeemed": 0,
  "stamps_required": 10
}
```

Otherwise both are `null`. `payment_breakdown` groups the sale's payments by
method and returns `{method, amount, count}`. `receipt_settings` uses the same
fields and paper-width rules as the bootstrap receipt settings.

### Online-only V1 actions

Refunds, petty-cash movements, and loyalty-point transactions are sent directly
to their sync routes while online. The mobile app does not apply the related
local mutation until the server confirms the submitted item. A connection or
socket failure aborts the action with `Requires internet connection`.

#### `POST /api/v1/mobile/refunds/sync`

The request contains a non-empty `refunds` array. Each item includes its own
`store_uuid`, refund and original-sale IDs, refund shift ID, positive
`total_refund_centavos`, reason, authorizer ID/role, non-empty refund `items`,
and non-empty `settlements`. Refund items identify the original sale item,
quantity, refund amount, disposition, and optional product, variant, or
open-price fields. Settlement amounts must sum to the refund total; each
settlement includes its ID, refund method, amount, and initial settlement
state.

Responses include `data.summary` and `data.results[]`; `200 OK` and
`207 Multi-Status` are possible. The existing top-level `sales/sync` response
shape is unchanged. Rejected items are surfaced and are not committed locally.
Settlement state is supplied at
refund creation. V1 has no separate route to confirm or update a pending refund
payout after creation; replaying a refund does not update its settlement.

#### `POST /api/v1/mobile/drawer/petty-cash/sync`

The request contains a non-empty `movements` array. Each movement includes its
own `store_uuid`, ID, open `shift_id`, movement type
(`PETTY_CASH_IN` or `PETTY_CASH_OUT`), non-zero integer
`amount_centavos`, authorizer ID/role, and reason. Cash-in values are positive;
cash-out values are negative.

Responses include `data.summary` and `data.results[]` with `200 OK` or
`207 Multi-Status`. Rejected items are reported and not written to the local
drawer ledger.

#### `POST /api/v1/mobile/loyalty/points/sync`

The request includes the active `store_uuid` at the top level and a non-empty
`transactions` array. Each transaction has an idempotent `event_key`,
customer ID, transaction type (`EARN`, `REDEEM`, `VOID_REVERSAL`,
`REFUND_CLAWBACK`, or `MANUAL_ADJUST`), non-zero points delta, and
`balance_after`. Customer name/phone, sale/refund IDs, authorizer ID/role, and
reason are optional when applicable. Point events for a queued sale remain
pending until that sale is accepted; accepted point events are then submitted
to this endpoint. Points sync can create the server-side customer from the
provided customer fields; there is no separate mobile points-customer
lookup/create or checkout-redemption route.

Responses include `data.summary` and `data.results[]`; rejected point events
remain pending for retry.

Sales are always persisted in the local queue before an online sync attempt.
An HTTP `429` does not remove a pending sale; the app displays a non-destructive
quota notice and retries later.

## 6. Seeded demo accounts and PINs

The current `DatabaseSeeder` creates these workspaces and accounts in
non-production environments. All listed passwords are `DemoPass123!`.
Production seeding intentionally returns before creating demo workspaces.

| Workspace | Role | Email | Password | POS PIN | Manager PIN |
| --- | --- | --- | --- | --- | --- |
| Demo Tyangge (`free-demo`) | Tenant admin | `free.admin@posdemo.test` | `DemoPass123!` | `123456` | `246824` |
| Demo Tyangge (`free-demo`) | Cashier | `free.cashier@posdemo.test` | `DemoPass123!` | `111111` | — |
| Demo Kape & Eatery (`standard-demo`) | Tenant admin | `standard.admin@posdemo.test` | `DemoPass123!` | `123456` | `246824` |
| Demo Kape & Eatery (`standard-demo`) | Cashier | `standard.cashier@posdemo.test` | `DemoPass123!` | `111111` | — |
| Demo Pharmacy & Mini-Mart (`premium-demo`) | Tenant admin | `premium.admin@posdemo.test` | `DemoPass123!` | `123456` | `246824` |
| Demo Pharmacy & Mini-Mart (`premium-demo`) | Cashier | `premium.cashier@posdemo.test` | `DemoPass123!` | `111111` | — |

When the optional `CA-POS_Multi_Industry_MSME_Dataset.xlsx` workbook is present,
the non-production dataset seeder also creates archetype admin accounts:

| Archetype | Admin email | Password | POS PIN | Manager PIN |
| --- | --- | --- | --- | --- |
| Retail | `admin.retail@capos.test` | `password` | `123456` | `246824` |
| Cafe | `admin.cafe@capos.test` | `password` | `123456` | `246824` |
| Restaurant | `admin.eatery@capos.test` | `password` | `123456` | `246824` |
| Pharmacy & Specialty | `admin.botika@capos.test` | `password` | `123456` | `246824` |
| Services | `admin.salon@capos.test` | `password` | `123456` | `246824` |
| Weight & Bulk | `admin.fresh@capos.test` | `password` | `123456` | `246824` |

That importer also creates staff emails in the form
`staff.{tenant-slug}.{staff-name-slug}@capos.test`, with password `password`;
selected cashier staff receive POS PIN `111111`, while other staff receive
`222222`.

## 7. Hybrid Admin Portal

### `POST /api/v1/mobile/admin-bridge-token`

Requires a valid Sanctum bearer token. The request exchanges an active
tenant-owner or manager PIN for a short-lived, single-use web session. The
mobile client must not pass its Sanctum token to the WebView.

Request body:

```json
{
  "pin": "246824",
  "target": "/dashboard"
}
```

`pin` must contain 4–6 digits. `target` must be one of `/dashboard`,
`/products`, `/inventory`, `/sales`, `/reports`, or `/settings`.

Successful response:

```json
{
  "bridge_url": "https://store.example.test/mobile-bridge/login?token={one-time-token}",
  "expires_in": 60
}
```

The bridge token is valid for 60 seconds and is used only by loading the
returned URL in the in-app WebView. A rejected PIN returns `403`; invalid
input returns `422`; rate limiting returns `429`. Clients should display the
backend `message` and field validation details when provided.

The WebView identifies itself by appending `CA-POS-Mobile/1.0` to its
User-Agent. It must remain on the configured server origin and return to the
native POS when the web application navigates to `/pos` or a nested `/pos/`
path. On Android, the in-app file selector supports admin portal uploads.
For local LAN development, a loopback host in the returned bridge URL may be
replaced with the configured server origin, preserving its path and query.

After the WebView closes, clients flush queued offline sales before fetching
`GET /api/v1/mobile/bootstrap` again and refreshing local POS data/settings.
WebView cookies are cleared when the user signs out or a different account
signs in.

**PIN value discrepancy:** the prompt's shorthand values `1234`, `1111`, and
`2222` are not the current seeded demo PINs. The current seeders use
`123456`, `111111`, and `222222` as shown above. The verification endpoints
accept PINs of 4–6 digits, so four-digit PINs can exist when explicitly set
for other accounts or test fixtures, but should not be assumed for these
seeded demo accounts.

