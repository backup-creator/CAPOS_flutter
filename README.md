# CA-POS Standalone Pro

CA-POS is an offline-first Flutter point-of-sale app for Philippine MSMEs. It
runs on Windows Desktop and Android, can operate as a standalone store, and
uses a version-15 SQLite database for its local catalog, receipts, shifts,
staff verifiers, settings, and offline work.

## Features

| Capability | Free | Pro |
|---|---|---|
| Local POS, catalog, categories, receipts, shifts, and offline operation | Yes | Yes |
| Active products | Up to 15 | No tier cap |
| Touch-Tile / Scan-First modes, keyboard shortcuts, product thumbnails | Yes | Yes |
| CSV export and local database backup/restore | Yes | Yes |
| Bulk product CSV import | No | Yes |
| Offline customer points and historical profit | No | Yes |
| Low-stock alerts and custom store logo / GCash / Maya QR artwork | No | Yes |
| 80 mm printing and automatic cash-drawer kick | No | Yes |
| 58 mm printing and manual drawer-kick test | Yes | Yes |

Pro features require a valid offline license bound to the local Store ID. See
[OPERATIONS_AND_DEPLOYMENT.md](docs/OPERATIONS_AND_DEPLOYMENT.md) for issuance
and signing cautions.

## Documentation

- [SYSTEM_ARCHITECTURE.md](docs/SYSTEM_ARCHITECTURE.md) — source map, SQLite v15
  schema and migrations, accounting, and platform bridges.
- [BACKEND_REFACTOR_CONTRACT.md](docs/BACKEND_REFACTOR_CONTRACT.md) — normative
  mobile API, money, tax, ledger, audit, licensing, and CSV compatibility rules.
- [USER_MANUAL.md](docs/USER_MANUAL.md) — setup and day-to-day store operations.
- [OPERATIONS_AND_DEPLOYMENT.md](docs/OPERATIONS_AND_DEPLOYMENT.md) — builds,
  release signing, key management, backup, and field QA.

The previously referenced `MOBILE_API_CONTRACT.md` is not present in this
workspace. The documentation therefore describes the implemented client
contract and explicitly marks gaps rather than claiming conformance to a
missing document.

## Developer quickstart

From the project root:

```powershell
flutter pub get
flutter analyze
flutter test
```

The same commands work in Bash/zsh:

```sh
flutter pub get
flutter analyze
flutter test
```

Run on Windows:

```powershell
flutter run -d windows
```

Run on an Android emulator or device:

```powershell
flutter emulators
flutter devices
flutter run -d <android-device-id>
```

Cross-platform Android commands:

```sh
flutter devices
flutter run -d <android-device-id>
```

The login form defaults to `http://10.0.2.2:8000` for the Android emulator.
For a physical device, use the development computer's reachable LAN address
under **Server URL**. Android permits cleartext HTTP for local development;
production servers should use HTTPS.

## Release builds

```powershell
flutter build windows --release
flutter build apk --release
```

The Android build command is the same in Bash/zsh:

```sh
flutter build apk --release
```

The Windows app is a bundle, not just `ca_pos_mobile.exe`; distribute the
complete Release output directory. Android output is normally
`build/app/outputs/flutter-apk/app-release.apk`. The current Android release
Gradle configuration uses the debug signing config, so that APK is suitable
for development/sideloading but **not** a production or Play Store release.
See [OPERATIONS_AND_DEPLOYMENT.md](docs/OPERATIONS_AND_DEPLOYMENT.md).

## Issue a Pro license

Use the store's UUID shown in **Store Backoffice → License & Plan → Copy Store
ID**:

```powershell
dart run tool\capos_keygen.dart sign --store-uuid <STORE-UUID> --licensee "Store Name"
dart run tool\capos_keygen.dart sign --store-uuid <STORE-UUID> --licensee "Store Name" --days 365
```

On Bash/zsh, use `tool/capos_keygen.dart` as the script path.

The first command issues a lifetime license; `--days` issues a timed license.
Never commit `.secrets/` or disclose its private key. Do not run
`init --force` casually: it replaces the signing key and invalidates licenses
that were signed by the previous key unless the app's public key and key
rotation plan are updated too.
