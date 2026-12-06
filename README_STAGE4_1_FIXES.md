# No Secret — Stage 4.1 source fixes

This ZIP is based on `No_Secret_Stage4_Android_Hardening.zip` and contains targeted source corrections.

## Changes

- Removed the duplicate local `db` declaration in `GeneratedPhraseRepository.addPhraseIfUnique`.
- Before generating or storing additional encrypted data, both wallet-secret and generated-phrase repositories check whether existing encrypted records would be orphaned by a missing encryption key.
- Both repositories also fail closed when generated-phrase records or fingerprint tombstones exist but the fingerprint key is missing.
- Added secure-storage initialization markers for encryption and fingerprint keys. If a marker exists but its key is missing, the provider refuses to silently generate a replacement. Existing legacy keys are marked without rotation.
- Serialized in-process key creation calls to reduce the risk of concurrent first-use key creation.
- Added a repository method to recover the active batch and restore the displayed word count/progress when the phrase-generation page opens again.
- Phrase deletion remains a physical deletion of the encrypted phrase row, while the fingerprint tombstone is retained. The operation now rolls back if its tombstone cannot be updated, preventing silent loss of duplicate history.
- Added focused crypto tests for missing-key fail-closed behavior and fingerprint-key loss visibility.

## Important limitations

- This is still source code, not a complete generated Flutter Android host project.
- Flutter/Dart analysis, unit tests, Gradle build, APK installation, and physical-device testing have **not** been run in this environment.
- The key initialization marker is an additional safeguard, not a substitute for database-aware checks. If both secure storage and the local database are independently erased, the app cannot infer the former state.
- SQLite is still not encrypted as a whole; sensitive phrase fields are encrypted individually.
- Do not test with valuable recovery phrases or wallets containing funds.
