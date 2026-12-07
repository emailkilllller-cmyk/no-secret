# No Secret — Stage 4: Android hardening and fail-closed key handling

## What changed
1. Bumped `flutter_secure_storage` to `^11.2.0` before any real secrets are entered.
2. Explicitly configured Android secure storage with `resetOnError: false` so a
   storage/Keystore error is not silently treated as permission to reset secret
   storage.
3. Added key-presence checks. If encrypted phrase rows exist but the encryption
   key is missing, phrase generation is blocked. If fingerprint tombstones exist
   but their HMAC key is missing, new generation is blocked rather than silently
   losing the global uniqueness guarantee.
4. Decryption now fails closed if the encryption key is missing; it does not
   generate a replacement key.
5. Added Android host overlay files:
   - `allowBackup=false`
   - full backup disabled
   - cloud backup and device-transfer exclusions for app data
   - `usesCleartextTraffic=false`
   - `FLAG_SECURE` to block screenshots and recent-app previews
6. Hiding a phrase now clears the widget's cached plaintext reference; the row
   also clears its cached phrase when disposed.
7. Copy is placed at the visual left and delete at the visual right in the
   phrase row.

## Important integration note
The earlier ZIP did not contain a generated Android Gradle host project. These
files are an Android host overlay, not a complete `android/` project. Generate
the platform folder using the installed Flutter SDK (`flutter create --platforms
android .`) in a working copy, then merge these files into the generated Android
host. Confirm the generated Kotlin package/applicationId matches
`com.example.no_secret`; if not, update the Kotlin package and file path to match.

Do not replace the generated Android project blindly. Preserve its Gradle wrapper,
settings, app build file, launcher icons, and Flutter plugin loader.

## Manual device verification required
Use a clean test install and only test mnemonics with no funds. Verify:
- app installs and launches on the target Android version;
- screenshot attempt is blocked;
- recent-apps preview does not show the app's sensitive content;
- Android backup is disabled and device transfer excludes app data;
- secure storage can create, read, and retain both keys after process death;
- tampering with an AES-GCM envelope fails authentication;
- deleting a visible phrase leaves its fingerprint tombstone;
- removing secure-storage key material in a controlled test causes a clear error,
  not silent key regeneration or silent data loss;
- app process termination during generation resumes the same in-progress batch;
- SQLite contains encrypted envelopes rather than plaintext test phrases.

## Test status
No Flutter SDK or Android device is available in this build environment. The
source archive was inspected and updated, but no `flutter pub get`, `flutter
analyze`, `flutter test`, Gradle build, APK install, or physical-device test has
been run. This stage is not production-approved until those checks pass.

## Important limitations
- `FLAG_SECURE` blocks screenshots/recents previews on Android, but cannot stop
  a second camera from photographing the screen.
- Android backup flags are defense-in-depth; verify the merged manifest and
  device-transfer behavior on the target Android versions.
- The app uses field-level AES-GCM encryption for phrase values; the SQLite
  database file itself is not SQLCipher-encrypted.
- Clipboard content remains available to the OS after an explicit copy action.
  Do not copy phrases on shared devices.


## Stage 4.3 build preparation
The Codemagic workflow now generates the missing Flutter Android host in the CI
build workspace, restores this security overlay, and configures the release
signing identity. See `README_STAGE4_3_ANDROID_BUILD.md`. The first CI build is
still required to validate the generated Flutter/Gradle integration.
