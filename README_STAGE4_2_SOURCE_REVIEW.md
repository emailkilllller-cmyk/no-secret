# No Secret — Stage 4.2 source review fixes

Based on the `no-secret-main.zip` source archive supplied on 2026-12-06.

## Changes in this revision

- The phrase-generation page now restores progress from the active batch, or from the most recent batch when no batch is active. A completed batch displays 100% even if one or more visible phrase records were later deleted.
- Copying a phrase no longer leaves an additional cached plaintext value in the row widget when the phrase is not intentionally revealed. The cache is cleared in a `finally` block, including when clipboard writing fails.
- The asynchronous reveal path avoids caching a decrypted phrase after its widget has been disposed, and the copy action stops if the widget was disposed while decryption was in progress.
- Removed unused phrase-row constructor state.

## Findings that remain open

- Clipboard contents are controlled by Android and may remain available after copying. This revision does not claim clipboard erasure.
- Dart strings cannot be reliably zeroized; clearing the widget reference reduces retention but does not guarantee that plaintext bytes are erased from process memory.
- SQLite remains field-encrypted for secret payloads only; the database file and non-secret metadata are not SQLCipher-encrypted.
- Wallet management, derivation, network balance checks, history UI, and settings persistence are still placeholders or foundations in this source snapshot.
- The ZIP contains Android overlay files but not a complete generated Android Gradle host project or wrapper.

## Verification status

- Source changes were reviewed in the edited Dart file.
- ZIP structure and Android XML parsing are checked during packaging.
- Flutter/Dart are not installed in this environment; `flutter pub get`, `flutter analyze`, `flutter test`, Gradle build, APK installation, and physical-device security tests have not been run.
- This source revision is not production-approved.
