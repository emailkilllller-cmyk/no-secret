# No Secret — Stage 2: local security and data foundation

This stage adds source code for:
- AES-256-GCM encryption/decryption of secret text using versioned envelopes.
- Independent encryption and keyed-fingerprint keys stored through `flutter_secure_storage`.
- A local SQLite schema for wallet metadata, encrypted wallet secrets, generated phrase batches,
  persistent duplicate fingerprints/tombstones, and balance history foundations.
- A repository that writes wallet recovery phrases only after encrypting them.
- Unit tests for encryption round-trip, tamper rejection, and normalized keyed fingerprints.

## Important security scope and limitations

1. **Field-level encryption only:** SQLite metadata and public addresses are not encrypted by this
   stage. Secret phrase payload columns are AES-GCM ciphertext. This is not whole-database
   SQLCipher encryption.
2. The production key provider uses `flutter_secure_storage`; on Android this relies on
   Android Keystore-backed protection provided by that plugin. Actual device/OEM behavior must
   be verified on supported Android versions.
3. No phrase generation, address derivation, RPC calls, or balance checking is implemented here.
4. The generated phrase schema is only a foundation. Atomic batch creation, uniqueness checks,
   resumable generation, and deletion/tombstone workflows must be implemented and tested in the
   phrase-generation stage before being exposed in the UI.
5. A lost/unavailable Android Keystore key can make encrypted phrases unrecoverable. No cloud
   recovery or phrase export is included.
6. The code has not been compiled or executed with Flutter in this environment because the Flutter
   SDK is not installed here. Run the checks below before merging.

## Merge into Stage 1
Copy `lib/security/` and `lib/data/` into the Stage 1 `lib/` directory, and add the test file.
Merge the dependencies from the combined `pubspec.yaml` into the existing Stage 1 file.

## Android platform setup and backup hardening
The Stage 1 source archive does not include generated Android platform folders. From the project
root, run:

```bash
flutter create --platforms=android .
```

Then inspect `android/app/src/main/AndroidManifest.xml` and ensure the `<application>` element
includes `android:allowBackup="false"`. Review Android 12+ data extraction rules as well, and
exclude app-private secret material from backup/transfer. Do not assume the manifest setting
alone covers every OEM transfer mechanism.

## Verification on a machine with Flutter installed

```bash
flutter pub get
flutter analyze
flutter test
```

Then test on a physical Android device: save a test phrase, force-stop/relaunch, read it back,
verify the database contains only ciphertext, and verify that deleting the secret record removes
its encrypted payload. Use test-only phrases, never a real wallet phrase.


## Stage 3 addition
See `README_STAGE3.md` for the local-only BIP-39 archive implementation and outstanding verification work.


## Stage 4
See `README_STAGE4_ANDROID_HARDENING.md` for Android host hardening, fail-closed key checks, and device verification requirements.


## Stage 5 address derivation and manual native-balance checks
See `README_STAGE5_ADDRESS_DERIVATION.md` for initial derivation paths and native-asset checks.

## Stage 6 official USDT and balance-check review
See `README_STAGE6_USDT_AND_BALANCE_REVIEW.md` for official Ethereum/ERC-20 and TRON/TRC-20 USDT
contracts, read-only token balance queries, chain verification, TronGrid API-key requirements, and
remaining limitations. This stage is experimental and is not approved for real funds.


## Stage 8 — Manual folder balance scan

See `README_STAGE8_MANUAL_FOLDER_BALANCE_SCAN.md` for the folder-selection workflow, persisted progress, and four-phrases-per-minute pacing.

- Stage 9 source update: `README_STAGE9_20_ASSETS_PROGRESS.md` (20-asset registry, EVM-token checks, database identity v5, and conservative adaptive provider pacing; remaining networks are explicitly pending).
- Stage 9.2 corrective update: `README_STAGE9_2_CORRECTIONS.md` (FlutterActivity-managed Dart startup with a cached FlutterEngine, database schema v6 scan-plan cursor reconciliation, idempotent saved-result resume behavior, lifecycle/notification contract checks, and compileSdk 35+ host validation).

- Stage 9.2.1 corrective update: `README_STAGE9_2_1_CORRECTIONS.md` (persistent provider pacing/403 state, Bitcoin confirmed vs. mempool split, schema v7, and canonical derivation-profile migration).
