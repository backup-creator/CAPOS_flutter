# CA-POS Backend Refactor Contract

This is the normative compatibility contract for a future web-backend refactor.
`MUST` and `MUST NOT` are requirements. It is grounded in the current Flutter
client under `lib/core/accounting/`, `lib/core/persistence/`,
`lib/core/network/`, and `lib/core/csv/`.

## Compatibility status

The project workspace does not contain `MOBILE_API_CONTRACT.md`; therefore this
contract does not assert conformance to its Section 7. It records current
client behavior and marks the places where the client has legacy peso-decimal
boundaries or where a requested import/reporting feature is not implemented.
Do not silently treat an undocumented desired behavior as an already shipped
wire contract.

## 1. Money and rounding

1. Transactional monetary values **MUST** be represented as signed integer
   centavos (`int`) across sales, payments, discounts, taxes, refunds, and
   drawer events. JSON field names in the client use `*_centavos` where
   explicit, including `gross_centavos`, `net_centavos`,
   `tendered_centavos`, `applied_centavos`, `change_centavos`,
   `refund_amount_centavos`, and `amount_centavos`.
2. A backend **MUST NOT** use floating-point arithmetic for transactional
   totals. Convert decimal-peso inputs once at the boundary using nearest
   centavo rounding; the Dart helper is `(amount * 100).round()`.
3. If an API contract sends catalog `selling_price` and `cost_price` as decimal
   pesos, those are legacy/bootstrap boundary fields, not transactional
   centavo values. The client currently reads catalog prices as peso numbers
   and converts sale amounts to centavos. A backend migration to centavo
   catalog fields requires a coordinated client/wire-version change.
4. Quantities may be fractional (`REAL`/number) where a product allows decimal
   quantity; money stays integer centavos. Database stock quantities are
   `REAL`.

## 2. Discounts, tax, and receipt totals

### Discount order and allocation

- Calculate each line's gross amount in centavos, then apply its line discount.
- At most one cart-wide rule may be active: cart promo, loyalty redemption, or
  SC/PWD. The client clears the other cart-wide choices when one is selected.
  Line discounts may remain in effect alongside that selected cart-wide rule.
- Apply cart promo/loyalty discount to the post-line-discount base. Allocate
  the cart amount proportionally:
  1. For each line, `base_i = floor(discount * line_base_i / sum(line_base))`.
  2. Compute each remainder `(discount * line_base_i) mod sum(line_base)`.
  3. Distribute remaining cents by remainder descending; ties go to ascending
     `line_index`.
  4. Allocations MUST sum exactly to the requested discount and MUST NOT
     exceed the total eligible base.
- The persisted line fields are `line_discount_centavos`,
  `allocated_cart_discount_centavos`, `sc_pwd_discount_centavos`,
  `vat_exempt_centavos`, `vat_amount_centavos`, and `net_centavos`.

### Tax regimes

Wire regime strings are `VAT_REGISTERED`, `NON_VAT`, and `PERCENTAGE_TAX`.
`vat_rate` is configured as a percentage (default `12.0`, range 0–100) and
converted to basis points for integer calculations.

For a standard VAT-inclusive line after manual discounts, with gross `G`
centavos and VAT rate `r` basis points:

```text
base = floor((G * 10000 + floor((10000 + r) / 2)) / (10000 + r))
VAT  = G - base
```

For VAT-registered standard lines:

- A non-SC/PWD line contributes `base` to VATable sales and `VAT` to VAT, with
  line net `base + VAT` (the gross amount after manual discount).
- An SC/PWD-eligible line receives a 20% discount on the VAT-exclusive base:
  `round_half_up(base * 20 / 100)`. The remainder is VAT-exempt; VAT for this
  line is zero.
- For an `exempt` or `zero_rated` line, SC/PWD discount (when eligible) is 20%
  of the post-manual-discount amount; the remainder remains in the matching
  exempt/zero-rated bucket.

For `NON_VAT` and `PERCENTAGE_TAX`, there is no receipt VAT. Eligible lines
receive 20% SC/PWD discount on the post-manual-discount amount. `PERCENTAGE_TAX`
sets `accountant_review_required = true`; it **MUST NOT** add a percentage-tax
amount to the customer's receipt.

The SC/PWD discount is rounded to the nearest centavo using the current
integer rule `(amount * 20 + 50) ~/ 100`. Apply it only to lines marked
`is_sc_pwd_eligible`. When a discount is applied, preserve `sc_pwd_id` and
`sc_pwd_name` on the sale snapshot for receipt/audit purposes.

### Worked examples (12% VAT)

Assume two VAT-inclusive standard lines:

- Eligible line: ₱112.00 = 11,200¢. VAT-exclusive base is 10,000¢; SC/PWD
  discount is 2,000¢; remaining ₱80.00 is VAT-exempt; line VAT is zero.
- Ineligible line: ₱56.00 = 5,600¢. Base is 5,000¢ and VAT is 600¢.
- Receipt total: ₱136.00 = 13,600¢. VATable sales ₱50.00, VAT-exempt sales
  ₱80.00, and VAT ₱6.00. SC/PWD metadata identifies the qualifying customer.

For the same gross lines under `NON_VAT` or `PERCENTAGE_TAX`, the eligible
₱112.00 line receives ₱22.40 SC/PWD discount; the total is ₱145.60
(14,560¢), with zero receipt VAT. The Percentage Tax regime additionally
requires accountant review and still adds zero customer-facing tax.

### Current implementation nuance

The receipt builder's printed label is hardcoded as `12% VAT`, while the
calculator reads configurable `vat_rate`. A refactor supporting non-12% rates
MUST ensure the receipt label and computed rate match. The client stores tax
snapshots as both sale data and receipt `tax_snapshot`.

## 3. Sales ledger versus physical drawer ledger

These are separate ledgers and MUST NOT be conflated.

### Net sales

- Count only `completed` sales.
- Exclude `voided` sales from net sales; retain void count/value as audit data.
- Deduct recorded refunds from net sales once per refund, even when the
  settlement/payout is pending.
- GCash, Maya, bank, and loyalty tender affect sale/tender totals but are not
  physical drawer cash.

The client computes a `net_sales` value for local summary screens, but the
frozen v15 Z snapshot has no `netSalesCentavos` key and stores
`completed_sales_total_cents` separately from refund totals. A backend must
not reinterpret that gross completed-sales snapshot as net sales; aggregate
refunds separately when producing net sales.

### Drawer ledger

`drawer_movements` is a physical-cash-only, append-only ledger. Amounts are
positive for cash-in/opening float and negative for cash-out. Allowed movement
types are `OPENING_FLOAT`, `SALE_CASH_IN`, `VOID_CASH_OUT`,
`REFUND_CASH_OUT`, `PETTY_CASH_IN`, and `PETTY_CASH_OUT`. Each `event_key` is
unique and is the idempotency key.

Exact event-key templates:

| Event | `event_key` |
|---|---|
| Opening float | `shift:{shiftId}:opening_float` |
| Cash applied to a sale | `sale:{saleId}:payment:{paymentId}:cash_in` |
| Cash reversed by same-shift void | `void:{saleId}:payment:{paymentId}:cash_out` |
| Confirmed cash refund settlement | `refund:{refundId}:settlement:{settlementId}:cash_out` |
| Petty cash in | `petty_cash:{normalizedPettyCashId}:in` |
| Petty cash out | `petty_cash:{normalizedPettyCashId}:out` |

Only a cash tender creates a drawer event. Non-cash tender, including GCash,
Maya, and loyalty redemption, MUST NOT create drawer cash movements. Refund
settlements only hit the drawer when their method is `CASH` and their state is
`CONFIRMED`.

### Loyalty event keys

`loyalty_transactions.transaction_type` is one of `EARN`, `REDEEM`,
`VOID_REVERSAL`, `REFUND_CLAWBACK`, and `MANUAL_ADJUST`. The exact key patterns
are:

| Event | `event_key` |
|---|---|
| Earn | `sale:{clientSaleId}:loyalty:earn` |
| Redeem | `sale:{clientSaleId}:loyalty:redeem` |
| Void reversal | `void:{clientSaleId}:loyalty:{originalTypeLower}_reversal` (for example `...:earn_reversal`) |
| Refund clawback | `refund:{refundId}:loyalty:clawback` |
| Manual adjustment | `loyalty:adjust:{adjustmentIdTrimmed}` |

These transactions are append-only and idempotent by `event_key`. A backend
MUST keep loyalty balances and their event history consistent without posting
anything to the physical drawer ledger.

## 4. Shift, void, and refund invariants

### Shift state and frozen Z snapshot

- A shift MUST transition `OPEN` → `CLOSED` only. It MUST have one non-negative
  opening float, one unique opening-float event, and a frozen
  `z_snapshot_json` when closed.
- A closed shift, its opening float, and its snapshot are immutable; closed
  shift audit rows cannot be deleted. New drawer movements and new/rebound
  receipt/queue entries require an open shift.
- The current v15 `z_snapshot_json` object has these exact keys:

```text
shift_id
opening_float_cents
completed_sales_count
completed_sales_total_cents
voided_sales_count
voided_sales_total_cents
cash_sales_cents
gcash_sales_cents
maya_sales_cents
tax_regime_sales
taxableSalesCentavos
vatExemptSalesCentavos
zeroRatedSalesCentavos
vatAmountCentavos
seniorPwdDiscountCentavos
accountantReviewRequired
expected_cash_cents
openingFloatCentavos
cashSalesInCentavos
voidCashOutCentavos
refundCashOutCentavos
pettyCashInCentavos
pettyCashOutCentavos
expectedCashCentavos
counted_cash_cents
variance_cents
closed_at
closed_by_user_id
closed_by_role
```

`expected_cash_cents` is the sum of all drawer movements in the shift.
`variance_cents = counted_cash_cents - expected_cash_cents`. The camelCase
drawer/tax keys coexist with snake_case keys for compatibility; clients must
not rename them without a versioned migration.

### Same-shift void

A void is allowed only for a sale assigned to the currently open original
shift. It marks the sale voided, restocks tracked inventory, writes an audit
reason/authorizer, reverses only cash actually applied (not cash change),
reverses loyalty earn/redeem effects, and does not erase the original sale or
receipt. Each reversal is idempotent.

### Closed-shift / legacy partial refund

- A refund is a new record linked to the original completed sale and MUST be
  recorded into an open refund shift; a voided sale is not refund-eligible.
- The same sale line cannot be refunded more than once for the same quantity
  or value. For each request, quantity and amount MUST remain within the
  remaining line caps; the current local proportional cap is
  `round(remainingLineAmount * requestedQuantity / remainingLineQuantity)`.
  Total refunds MUST not exceed the remaining sale value.
- Refund lines retain sale item ID, optional product/variant IDs, quantity,
  refund amount, `RESTOCK` or `DAMAGED`, and open-price flag. `RESTOCK`
  restores tracked stock; `DAMAGED` does not return the item to sellable stock.
- Settlement rows MUST sum exactly to the refund amount. States are
  `PENDING`/`CONFIRMED`; a pending e-wallet payout may be confirmed later.
  Only confirmed cash payout creates a `REFUND_CASH_OUT` drawer event.
- Sale-level unit cost is snapshotted as `sale_items.unit_cost_centavos`; later
  catalog cost edits MUST NOT rewrite this historical snapshot used for
  estimated profit.
- The Pro estimated gross-profit report uses completed, costed sale lines:
  tracked net revenue is line `net_centavos` less the refunded amount, COGS is
  remaining quantity times the sale-time `unit_cost_centavos`, and estimated
  profit is tracked net revenue minus COGS. Uncosted revenue and line count are
  reported separately, not silently counted as zero-cost profit.
- Open-price items are identified with `is_open_price = 1`; their
  `product_id` may be null and they do not consume/restock catalog inventory.
- Parked orders contain cart JSON and a subtotal only. Parking/resuming MUST
  not create a sale, drawer event, loyalty transaction, or inventory change.

## 5. Authorization, PINs, and licensing

### PIN and audit data

- Backend/mobile audit records MUST identify the verified authorizer using
  `authorized_by_user_id`, `authorized_by_role`, and `reason`; they MUST NOT
  store or log raw PINs.
- A PIN may be sent transiently to the verification or admin-token endpoint
  over HTTPS, but MUST NOT be persisted or passed into a WebView. Offline sales
  serialization recursively removes every JSON key containing `pin`.
- Standalone staff use `offline_verifier` (salt plus verifier hash), not a
  plaintext PIN. Current local `cart_void_logs` additionally has
  `authorized_by_name`; treat this as display/audit metadata, never as a
  credential.

### Offline Pro licenses

The license grammar is:

```text
CAPOS1.<base64url_payload_without_padding>.<base64url_signature_without_padding>
```

The signature is Ed25519 over the UTF-8 bytes `CAPOS1.<payload-part>`.
Payload fields emitted by `tool/capos_keygen.dart`:

```json
{
  "v": 1,
  "store_uuid": "UUID v4",
  "tier": "PRO",
  "licensee": "optional display name",
  "issued_at": "UTC ISO-8601",
  "expires_at": "UTC ISO-8601 or null"
}
```

`licensee` is omitted when not supplied; lifetime licenses use `expires_at:
null`. The client checks version, signature, `tier`, Store UUID, issue time,
and expiry. For expiring licenses only, it rejects a clock rollback greater
than five minutes relative to `last_seen_utc`; successful PRO verification
advances that value monotonically. An invalid/expired license downgrades
entitlements but does not lock the store or its data.

Free allows 15 active SKUs. Pro gates bulk product import, local points
loyalty, historical profit, low-stock alerts, custom branding, 80 mm printing,
and automatic cash drawer kick. 58 mm printing/manual drawer test and data
access remain available; expired licenses do not block checkout.

## 6. CSV interchange

### Exact headers

Inventory/product interchange:

```text
sku,barcode,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible,variants_json,cost_price,reorder_level
```

Sales export:

```text
sale_id,shift_id,created_at,status,tax_regime,gross_amount,sc_pwd_discount,promo_discount,vat_exempt_sales,vat_amount,net_amount,cash_applied,ewallet_amount,refunded_amount,sc_pwd_id
```

Amounts in these CSVs are formatted decimal pesos; money is stored/calculated
as centavos internally. Export uses comma-separated rows, CRLF line endings,
RFC-4180-style quoting/doubled quotes, and a UTF-8 BOM at file delivery.
Importer strips a BOM and rejects unclosed quotes or an unexpected quote in an
unquoted field. `variants_json` is JSON.

### Duplicate modes and implementation limit

Product CSV import supports:

- `FAIL_ON_DUPLICATE`: fail preview if a row matches an existing catalog item.
- `SKIP_EXISTING`: skip rows matching an existing item.
- `UPDATE_EXISTING`: update the matched item from imported values.

SKU/barcode comparisons are case-insensitive; a name match is used when SKU is
absent. Repeated SKU/barcode values within the input file are errors in every
mode. A row whose match/category changes after preview is rejected during the
transaction. Import is a Pro feature.

**Sales CSV is export-only.** There is no sales CSV importer or sales duplicate
resolution mode in this client. Do not document one as implemented or build a
backend dependency on it without a separate product/API decision.

## 7. Mobile API and refactor checklist

The Dio client prefixes generic paths with `/api/v1/mobile/`, stores the
Sanctum token in secure storage, and sends it as `Authorization: Bearer
{token}`.

| Route | Current client use |
|---|---|
| `POST /api/v1/mobile/auth/login` | Sends `email`, `password`, `device_name`; response must include a token. |
| `POST /api/v1/mobile/auth/logout` | Logout. |
| `GET /api/v1/mobile/bootstrap` | Supplies data consumed by transactional local hydration. |
| `POST /api/v1/mobile/sales/sync` | Body is `{ "sales": [...] }`; nested keys containing `pin` are stripped before send. |
| `POST /api/v1/mobile/admin-bridge-token` | Sends `pin` and allowlisted `target`; response is `bridge_url` plus positive `expires_in`. |
| `POST /api/v1/mobile/pin/verify` | Online PIN verification. |
| `POST /api/v1/mobile/business-day/start` | Start a business day. |
| `GET /api/v1/mobile/business-day/z-reading-preview` | Preview business-day close. |
| `POST /api/v1/mobile/business-day/end` | End a business day. |
| `POST /api/v1/mobile/shifts/start` | Start a shift. |
| `GET /api/v1/mobile/shifts/current/x-reading` | Read current shift. |
| `POST /api/v1/mobile/shifts/end` | End a shift. |
| `GET/POST /api/v1/mobile/loyalty/customers` | List/create loyalty customers. |

Admin targets accepted by the client are `/dashboard`, `/products`,
`/inventory`, `/sales`, `/reports`, and `/settings`. The bridge link must be
short-lived and same-origin; a loopback host in the returned link is rewritten
to the configured LAN/emulator origin only for recognized LAN IPv4 hosts.
Never log or persist the raw token-bearing URL.

Before shipping a backend refactor, verify:

- [ ] Bootstrap returns the keys listed in the Architecture section and keeps
  stable identifiers for categories, products, staff, shifts, and sales.
- [ ] Sale sync is idempotent by `client_sale_id` and per-payment/item IDs;
  deduplicates all drawer and loyalty events by exact `event_key`.
- [ ] Sale payloads retain tax regime, centavo fields, SC/PWD IDs/names,
  discount audit fields, unit-cost snapshots, and `is_open_price`.
- [ ] Receipt/shift reports preserve the current Z snapshot key spellings and
  keep net sales separate from physical drawer cash.
- [ ] Refund endpoints enforce open-shift recording, quantity/value caps,
  settlement totals, pending-to-confirmed transitions, and stock disposition.
- [ ] Only cash tender/payout events affect the physical drawer; e-wallet and
  loyalty amounts remain outside it.
- [ ] Authorization logs contain authorizer ID, role, and reason, never raw
  PINs. WebView receives only the short-lived bridge URL, never Sanctum token.
- [ ] `store_settings` supports `allow_negative_stock`,
  `require_pin_for_line_void`, `vat_registered`, `vat_rate`, `tax_regime`, and
  the JSON-backed appearance/printer preferences without overwriting local
  BLOBs or user preferences on bootstrap.
- [ ] Licensing remains client-verifiable and store-bound; no server response
  can elevate the local Pro entitlement without a valid signed token.
- [ ] Treat inventory CSV as import/export and sales CSV as export-only unless
  a separately versioned feature is approved.
