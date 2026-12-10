# CA-POS User Manual

This guide is for store owners, managers, and cashiers using CA-POS on Windows
or Android. The app is designed to keep local POS work available when the
internet is unavailable.

## 1. First setup

### Choose connected or standalone

- **Connected store:** enter the web server URL if needed, then sign in with
  the store account. The Android emulator default is `http://10.0.2.2:8000`;
  a physical device needs the computer's reachable LAN IP. Production use
  should be HTTPS.
- **Standalone store:** choose **Set up a standalone store**, enter the store
  and owner details, and create a 4–6 digit Owner PIN. Add the first product
  and opening stock. Keep the PIN private; the local database stores a salted
  verifier, not the PIN itself.

When restoring a standalone backup, the restore flow is available only on a
device with no existing store data. In Store Backoffice, restoring over an
existing database replaces local data after confirmation.

### Store details, staff, and tax

Open **Store Backoffice → Staff & PINs** to manage local staff records and
offline verifiers. Give each cashier their own PIN; Owner/Manager PINs are
needed for protected actions.

In **Store & Receipt Settings**, configure stock rules, line-void PIN
requirements, tax regime, VAT rate, receipt details, and POS appearance:

- **VAT Registered:** the app splits VAT-inclusive standard goods into VATable
  sales/VAT and eligible SC/PWD amounts into VAT-exempt sales.
- **Non-VAT:** no customer-facing VAT is added.
- **Percentage Tax:** no receipt tax is added; the report marks accountant
  review as required. Confirm tax treatment with your accountant.

The current VAT default is 12%. The receipt printer currently labels the line
“12% VAT”; if another rate is configured, verify the receipt output carefully.
Static GCash/Maya QR images are for display only. Confirm payment in the
wallet/bank app before completing checkout.

## 2. Daily shift workflow

1. Sign in/unlock the local store and select the cashier.
2. Open a cashier shift and enter the opening float (initial **barya**).
   Opening float is recorded once.
3. Record cash received/paid out as petty cash movements, with a reason. Cash
   in increases expected drawer cash; expenses/cash out decrease it.
4. Check the X-Reading / current shift summary during the day. X-Reading does
   not close the shift.
5. At shift end, count physical cash and close the Z-Reading. CA-POS records
   the count, expected drawer, and over/short variance in a frozen snapshot.
   Review the variance before closing; a closed shift is immutable.

The cash drawer amount is not the same as sales: GCash, Maya, and loyalty are
not physical cash. Do not include them in the physical drawer count.

## 3. Cashiering and checkout

### Find and add products

- Use the barcode scanner or search field; **F2** focuses product search.
- **F3** browses the catalog.
- **F4** parks the current order.
- **F8** opens checkout.
- Switch between **Touch-Tile** and **Scan-First** from POS appearance
  settings. Product thumbnails can be enabled/disabled there.

Quick Amount / Open Price supports ad hoc **tingi-tingi** prices. These lines
are marked as open-price, have no catalog product ID, and do not adjust tracked
stock. They can still be refunded by their sale-line record.

### Discounts, SC/PWD, and split tender

Line discounts may be applied to an item. A cart promo, loyalty redemption, or
SC/PWD discount is one cart-wide choice at a time; the UI replaces the other
cart-wide choices when selected. Discount allocation is centavo-accurate.
Depending on the configured discount threshold, an Owner/Manager PIN is
required. Enter the SC/PWD name and ID for the receipt/audit record.

Split tender may combine cash and an e-wallet method. Cash change is calculated
from the cash tender; non-cash tender cannot exceed the remaining amount due.
For GCash/Maya, check that the transaction succeeded externally before
confirming the sale. Displayed QR images do not verify a payment.

### Park and resume an order

Use **F4** or the park-order control to save a cart, label it, and add an
optional note. Resume it from parked orders. Parking/resuming does not sell
items, move stock, or change the drawer; those happen only when checkout
completes.

## 4. Voids and refunds

- **Same-shift void:** use for a sale in the currently open original shift.
  Provide the required Owner/Manager authorization and reason. A void is
  audited, tracked stock is restored, cash actually applied is reversed, and
  loyalty activity is reversed. The original receipt remains in history.
- **Partial refund:** use for a completed sale after its original shift is
  closed. Record it in a currently open refund shift, choose line quantities
  and amounts within the remaining caps, and choose `RESTOCK` or `DAMAGED`.
  Payout may be cash, GCash, or Maya. A pending e-wallet payout can be
  confirmed later; only confirmed cash payout reduces the physical drawer.

Never use a void to conceal a legitimate later refund. Keep the reason clear
and confirm the returned item's condition before restocking.

## 5. Products, stock, loyalty, and reports

- Add/edit products and categories in Store Backoffice. Include selling price,
  cost price, barcode/SKU, inventory tracking, SC/PWD eligibility, variants,
  and reorder level where applicable.
- Use **Stock-In & Adjustments** for received goods and corrections. Check
  low-stock alerts before reordering (Pro).
- Product pictures can be captured or selected when editing a product; the
  app compresses them before storing them locally.
- **Reports & CSV Export** can export inventory and sales. Inventory CSV is
  also importable with a preview and duplicate mode; import is Pro. Sales CSV
  is export-only.
- Historical estimated profit uses the sale-time unit-cost snapshot; changing
  a product's cost later does not rewrite prior sales. Historical profit and
  low-stock alerts require Pro.
- Local points loyalty supports customer enrollment, earn/redeem, and manual
  adjustments when enabled; it requires Pro. Server stamp loyalty and local
  points are different features. Keep a reason for manual adjustments.

## 6. Thermal printer and cash drawer

Open **Store & Receipt Settings** to choose a printer:

- **Windows:** install the receipt printer in Windows, then select its spooler
  name. CA-POS sends RAW ESC/POS.
- **Android:** pair the Bluetooth printer in Android settings, grant Bluetooth
  permission when prompted, then select the paired printer.
- Select 58 mm or 80 mm paper, set the drawer-kick pin (2 or 5), and run
  **Test Print** / **Test Drawer Kick** before the first sale. 80 mm and
  automatic drawer kick are Pro; 58 mm and manual test kick are available in
  Free.

Print errors are shown in the app with **Retry Print**. A printer failure does
not erase the sale; retry from its receipt/report screen.

## 7. Backup and license activation

### Backup and restore

Use **Store Backoffice → Backup & Restore** to export the local `.db` file.
It contains store data, settings, staff verifiers, receipts, pending local
data, and product/branding images. Keep it in a secure location and make
regular backups. Restore only a verified backup; restore can replace all
current local data. A backup preserves its Store ID.

### Pro license

Open **Store Backoffice → License & Plan**, copy the Store ID, and provide it
to the license issuer. Paste the resulting `CAPOS1...` token into the
activation field. A key is bound to that Store ID; restoring the same backup
preserves the identity. If the app is deleted without a backup, the local
identity may be lost and the license may need to be reissued for a new ID.

> **Private Key Security Warning — Importante gid**
>
> Siguraduha nga **wala naka-stage ukon naka-commit** ang
> `.secrets/capos_ed25519_private.key`. Ang `.gitignore` may rule para sa
> `/.secrets/`, pero i-check gihapon ang `git status` antes mag-commit. Kon
> i-publish ini sa GitHub, himua nga **Private** ang repository kon posible;
> pero indi gihapon pag-ipakita ukon pag-push ang private key. Kon na-push na
> ini sa GitHub bisan private ang repo, isipon nga compromised: kuhaa ang key
> sa repository/history kag i-rotate ang keypair. Ang rotation nagakinahanglan
> sang updated app public key kag mahimo magkinahanglan sang pag-reissue sang
> mga license.

Free supports up to 15 active SKUs. Pro enables bulk import, points loyalty,
historical profit, low-stock alerts, custom branding, 80 mm printing, and
automatic drawer kick. Expiry/downgrade removes Pro-only actions but does not
lock access to store data or checkout.

## 8. Admin Portal

The connected Admin Portal requires internet. If the POS is offline, local POS
work can continue, but the cloud portal cannot be opened. Enter an Owner or
Manager PIN to request a short-lived bridge link; the Sanctum token is not
given to the WebView.

On Android/iOS, the portal opens inside the app. On Windows desktop, copy the
short-lived link and open it promptly in a browser. Only same-origin admin
pages are allowed; navigating to `/pos` returns to the native POS.
