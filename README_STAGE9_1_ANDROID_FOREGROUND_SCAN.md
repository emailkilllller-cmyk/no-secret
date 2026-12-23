# Stage 9.1 — Android background balance scan

## What changed

This update adds a native Android foreground service for the manual folder scan. It is deliberately started only after the user presses Start/Resume while the app is visible.

- `BalanceScanForegroundService` displays an ongoing low-priority notification and uses the Android `dataSync` foreground-service type.
- A partial wake lock keeps the CPU available while the screen is off. It is released when the service stops or is destroyed.
- `MainActivity` exposes a small MethodChannel for start, progress, status, notification-pause, and stop operations.
- A shared `FlutterEngine` is retained while `MainActivity` detaches. This lets the Dart scan controller continue while Android removes/recreates the Activity, as long as the app process remains alive.
- The notification action requests a pause after the current phrase. The Dart scan loop polls that request and applies its existing safe checkpoint behavior.
- Opening the notification shade (`inactive` lifecycle state) and normal backgrounding (`paused` / `detached`) no longer request a scan pause.
- `prepare_android_host.sh` now preserves the new Kotlin service files when it regenerates the Android host in Codemagic.

No additional Flutter runtime dependency was added.

## Android behavior and limits

- The service starts from a direct user action, not from boot or an automatic background launch.
- Android 13+ notification permission is requested at scan start. If denied, the foreground service can still run, but its notification/action may not appear in the notification drawer; the page keeps its manual pause control and displays a warning.
- Android 15+ applies a six-hour-per-24-hour time budget to `dataSync` foreground services. At the OS timeout, the service stops cleanly and the app's saved scan progress remains available for manual resume.
- A user-initiated Android Force Stop, the Android 13+ Active Apps / Task Manager Stop action, a device shutdown, or process termination by the OS cannot be bypassed. The service is not restarted automatically after process death because its Dart isolate may no longer exist. The database checkpoint is retained; reopening No Secret and pressing Resume continues from the last safely stored point.
- Battery use will be higher while a scan is active because a partial wake lock is held. The lock is not held outside an active scan.

## Privacy

The notification contains only the folder number and phrase progress. It does not contain a recovery phrase, seed, private key, derived address, or balance details. No secret material is sent to Android service storage or notification extras. The scan continues to derive locally and sends public addresses only to the configured balance providers, as before.

## Required device tests before release

1. Start a test-folder scan and pull down the notification shade. Confirm the scan does not pause.
2. Press Home and switch to another app for several minutes. Confirm the notification's phrase counter advances.
3. Lock the screen and confirm the scan continues while the foreground service is active.
4. Press **توقف پس از عبارت جاری** in the notification. Confirm the current phrase finishes, its results/checkpoint are saved, and the scan pauses before the next phrase.
5. Remove No Secret from Recents, reopen it, and verify the cached Flutter engine reconnects and the scan state is still correct.
6. Deny notification permission on Android 13+. Confirm the scan can start, the page warns that notification controls are unavailable, and the in-app pause control still works.
7. Force Stop No Secret from Android Settings. Confirm the scan stops; reopen and verify Resume starts from the persisted checkpoint without losing confirmed results.
8. Verify on Android 14 and Android 15+ physical devices. Inspect battery use and ensure the wake lock is released after complete/pause/error.

## Verification status

The source and integration wiring were checked statically (manifest XML, shell syntax, method-channel name/operation matching, and file-preservation list). Flutter Analyze, Flutter Test, Gradle build, signed APK build, and physical-device lifecycle tests have **not** been run in this environment. This is a source candidate, not a verified Android build.
