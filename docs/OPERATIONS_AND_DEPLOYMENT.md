# Operations and Deployment

## 1. Prerequisites and validation

Install the Flutter SDK version required by the project, platform build tools,
and Android SDK components for Android builds. From the project root:

```powershell
flutter pub get
flutter analyze
flutter test
```

Use `flutter devices` to select a target. Check the exact release artifact
after a build; do not publish from an unverified Debug build.

## 2. Build and package

### Windows

```powershell
flutter build windows --release
```

The Windows executable is `ca_pos_mobile.exe` in the generated Release
directory, normally `build/windows/x64/runner/Release/`. Distribute the
**entire directory**, including Flutter runtime, data, plugin DLLs, and native
assets; copying only the `.exe` is not a working package. Test the packaged
copy on a clean Windows machine/account.

### Android

```powershell
flutter build apk --release
```

The APK is normally `build/app/outputs/flutter-apk/app-release.apk`. The
checked-in `android/app/build.gradle.kts` currently signs Release with the
debug signing config. This is not a production Play Store signing setup.
Before production distribution, configure a dedicated release/upload key and
protect it outside source control. Android manifest cleartext HTTP is enabled
for LAN/emulator development; production environments should use HTTPS.

## 3. Reset local test data safely

First export and verify a backup if any data matters. Close CA-POS before
touching database files.

- **Windows:** the database is
  `getApplicationSupportDirectory()/databases/ca_pos_mobile.db`. To reset only
  test data, remove that exact database and its SQLite `-wal`/`-shm` sidecars
  after confirming the resolved path and that the app is closed. Do not delete
  the whole support directory.
- **Android:** use Android Settings → Apps → CA-POS → Storage → Clear storage,
  or uninstall the test app. This removes app-sandbox data, including its
  database and secure-storage token. A restored `.db` backup can restore the
  local store identity.
- `flutter clean` clears build output; it does not clear an installed app's
  database.

The app creates the database at schema version 15. Use a disposable test
database for migration tests; do not test migration/reset procedures against a
store's only copy.

## 4. Ed25519 license-key operations

The private signing key is expected at:

```text
.secrets/capos_ed25519_private.key
```

Never include `.secrets/` in source control, documentation, screenshots,
support bundles, or public issue attachments. Verify that `.gitignore` ignores
the directory before initializing a key. The keygen refuses initialization
without that ignore rule and applies restrictive file permissions, but this
does not replace secure backup/access controls.

Initialize once on a controlled signing machine:

```powershell
dart run tool\capos_keygen.dart init
```

Keep an encrypted, access-controlled backup of the private key in a separate
secure location. The key cannot be recovered if lost. Do not run
`init --force` as routine setup: it replaces the private key, and existing
licenses will no longer verify unless the app's embedded public key and a
planned key rotation are deployed compatibly.

Issue a lifetime or timed license using the customer's Store UUID:

```powershell
dart run tool\capos_keygen.dart sign --store-uuid <STORE-UUID> --licensee "Store Name"
dart run tool\capos_keygen.dart sign --store-uuid <STORE-UUID> --licensee "Store Name" --days 365
```

The license token is signed offline and bound to the provided UUID. Share the
token through an appropriate private channel; never share the private key.
For rotation, retain the previous public verification key for as long as
previously issued licenses must remain valid, or explicitly reissue and
reactivate affected stores.

## 5. Backup and restore operations

The database backup is a single `.db` file. Export checkpoints SQLite WAL
state before copying. The backup includes catalog, store settings, local
identity/license state, BLOB images, staff verifiers, receipts, sequences,
shift/refund/loyalty audit rows, and pending offline data.

Operational policy:

1. Back up on a regular schedule and before application upgrades or device
   replacement.
2. Store backups encrypted or in an access-controlled location. They contain
   sensitive business and staff-verifier data.
3. Periodically test restore using a disposable device/database.
4. Confirm restored Store ID and a sample receipt/catalog item before returning
   a device to service.
5. Never replace a live store database without explicit confirmation and a
   verified current backup.

## 6. Field QA checklist

### Startup and offline behavior

- [ ] Online login reaches the configured server and bootstrap hydrates the
  local catalog/settings.
- [ ] Standalone store setup, local unlock, backup restore, and reconnect paths
  work as intended.
- [ ] Disconnect the network and verify local catalog browsing, checkout,
  shift operations, receipts, and queued sales remain usable.
- [ ] Reconnect and verify queued sales sync idempotently; no duplicate receipt
  or cash/loyalty ledger event is created.

### POS and accounting

- [ ] Test Touch-Tile and Scan-First modes, barcode entry, F2/F3/F4/F8, exact
  amount/open-price lines, and parked-order resume.
- [ ] Verify Free's 15 active-SKU limit and each Pro gate with valid/expired
  licenses; confirm downgrade never locks existing data or checkout.
- [ ] Test line discount, cart promo, SC/PWD on eligible and ineligible items,
  mixed tax categories, all three tax regimes, and centavo rounding.
- [ ] Check the receipt's printed VAT rate agrees with the configured tax rate.
- [ ] Test cash-only and split Cash+GCash/Maya tender, cash change, and
  confirmation of e-wallet payment before checkout.
- [ ] Confirm GCash/Maya/loyalty never enter the physical cash drawer ledger.

### Shift, void, refund, and stock

- [ ] Open a shift with float; test petty cash in/out and X-Reading.
- [ ] Close with counted cash; reconcile expected cash and variance; verify
  Z snapshot remains unchanged after close.
- [ ] Same-shift void a cash/e-wallet/loyalty sale; verify inventory, cash, and
  loyalty reversals and authorizer/reason audit.
- [ ] Partially refund a completed sale in a new open shift; test remaining
  quantity/value caps, cash payout, pending then confirmed e-wallet payout,
  `RESTOCK`, and `DAMAGED`.
- [ ] Verify original sale-time unit cost remains unchanged after editing
  product cost.

### Devices, media, and deployment

- [ ] Capture/select product images; verify compact thumbnail and store logo /
  static QR BLOB persistence after restart and backup/restore.
- [ ] Test 58 mm and (Pro) 80 mm receipt printing on Windows RAW spooler and
  Android paired Bluetooth; verify receipt, X/Z report, test print, and printer
  Retry Print.
- [ ] Test drawer-kick pin 2/5 and automatic kick only on eligible cash sales.
- [ ] Test admin bridge online/offline, invalid PIN, allowed targets, same-origin
  restriction, and desktop copy-link fallback. Never capture token-bearing
  links in logs or QA screenshots.
- [ ] Install the packaged Windows Release directory on a clean machine and
  test an Android release APK. Confirm Android production signing is not the
  debug key before publishing.
- [ ] Export a backup, restore to a clean test target, and verify Store ID,
  catalog, images, settings, receipts, and pending data.
