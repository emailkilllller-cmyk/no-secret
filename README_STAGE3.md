# No Secret — Stage 3: local BIP-39 phrase archive

## Added
- Local BIP-39 English generation for 12-word (128-bit entropy) and 24-word
  (256-bit entropy) phrases using `bip39`.
- Exactly 100 phrases per numbered batch.
- Each phrase is encrypted with the Stage 2 AES-256-GCM service before insertion.
- Global keyed HMAC fingerprints are stored separately as permanent duplicate
  tombstones; deleting a visible phrase does not delete its fingerprint.
- An unfinished batch remains `in_progress` and is resumed rather than creating
  a new folder number.
- Pause is cooperative: the generator stops at a phrase boundary and keeps the
  partial batch for continuation.
- UI displays actual completed count and percentage, and phrases are hidden by
  default with explicit reveal/copy/delete actions.

## Strict separation
This feature only generates and archives phrases locally. It does not derive
addresses, contact RPC providers, or inspect balances. The phrase-generation
module has no dependency on the wallet-monitoring flow.

## Known limitations before production
- This stage has not been compiled or run with Flutter in this environment.
- The phrase generator currently uses the package's English BIP-39 wordlist only.
- Android recent-app preview masking (`FLAG_SECURE`) and Android backup/data
  extraction hardening still need to be implemented and verified in the Android
  host project.
- The clipboard is populated only after explicit user action; automatic
  clipboard clearing is not implemented.
- Database migration/versioning needs a formal migration path before release.
- Device-level tests are required for process termination/resume, storage key
  loss, encrypted-at-rest inspection, and actual Android Keystore behavior.
- The placeholder test file is not a substitute for repository integration
  tests. Do not consider this stage production-ready until those tests pass.

## Verify on a Flutter machine
```bash
flutter pub get
flutter analyze
flutter test
```
Then test with a clean test database and nonvaluable test phrases. Never enter a
real recovery phrase into a debug build or share it in logs/screenshots.
