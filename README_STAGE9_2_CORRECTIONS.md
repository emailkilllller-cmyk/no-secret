# Stage 9.2 corrective update

This update corrects two blockers found while reviewing the Stage 9 + 9.1 patch.

## FlutterEngine / Dart startup

`MainActivity` provides a process-cached `FlutterEngine` and keeps it alive when
its Activity detaches. It configures the native scan `MethodChannel` in
`configureFlutterEngine()`, but deliberately does not execute Dart there.

Dart startup is delegated to FlutterActivity's lifecycle delegate. For a
host-provided engine, the delegate starts Dart from its normal `onStart()` path
only when the engine is not already executing. The embedding also applies the
nullable default app-bundle-path fallback and sets the initial route before
starting Dart. This avoids the previous unsafe call to
`getAppBundlePath().takeIf { ... }`, which could dereference the null value that
Flutter returns when no custom bundle path is configured, and removes duplicate
custom lifecycle/entrypoint bookkeeping from `MainActivity`.

The `FlutterEngine` remains in `FlutterEngineCache` and
`shouldDestroyEngineWithHost()` remains false, so Activity recreation can attach
to the process-cached engine without starting a second Dart entrypoint. The
standard `FlutterEngine(Context)` constructor automatically registers plugins.

## Scan-plan cursor migration

Database schema version 6 adds `scan_plan_version` to each folder scan run. The
repository creates a deterministic fingerprint from scan-ready registry entries
and a manually bumped derivation revision. On a plan mismatch, it rewinds only the
phrase cursor and updates the fingerprint. It does not delete saved balance results.

When phrases are revisited, only matching current-plan results with a final provider
response (`complete` or `accountNotFound`) are skipped. Failed/unknown current
identities are queried again. The cursor advances only when every address expected
by the current plan has a final result.

Historical failed rows from retired assets/derivation plans are preserved for audit,
but no longer cause repeated cursor rewinds or block completion of the current plan.
This matters when an asset is removed, replaced, or its derivation profile changes.

## Tests and CI checks

The test sources now cover:

- v4 to v6 migration with an old completed cursor and retained results;
- cursor rewind after a plan change without deleting previous successful rows;
- newly introduced asset discovery after reopening a folder;
- idempotent result saves and no duplicate rows;
- ignoring a retired asset's old failed row when resuming and completing the current plan;
- refusing to advance the cursor when a current-plan result is failed;
- retrying failed/unknown current identities while skipping matching final results;
- Dart MethodChannel start/status/progress/pause/stop contracts;
- static checks for the native notification receiver, foreground-service teardown,
  Android 15 timeout handling, and app lifecycle behavior.

`tool/verify_android_host.py` statically checks the Manifest, FlutterActivity-managed
Dart startup (and guards against reintroducing manual entrypoint execution),
MethodChannel agreement, foreground-service and pause receiver wiring, lifecycle
policy, scan-plan migration wiring, and Gradle SDK guard.

The host preparation script enforces a compileSdk 35 floor. It also adds a Gradle
preBuild guard that checks the resolved compileSdk (including a minor API level when
the selected AGP exposes it) against the Android-published AGP minimums: API 35 ->
8.6.0, API 36 -> 8.9.1, API 36.1 -> 8.13.0, API 37 -> 9.1.1, API 37.1 -> 9.3.1,
and API 37.2 -> 9.4.0. The same guard checks the matching minimum Gradle wrapper
versions (8.7, 8.11.1, 8.13, 9.3.1, 9.5, and 9.6, respectively). Unknown newer
levels fail closed pending an updated mapping.
The Android toolchain table is maintained by Android Developers:
https://developer.android.com/build/releases/about-agp

Android 15 limits `dataSync` foreground services to six hours total per 24-hour
period for apps targeting API 35+. The service stops at the OS callback and leaves
the SQLite checkpoint available for manual resume. See the official Android docs:
https://developer.android.com/develop/background-work/services/fgs/timeout

## Verification status

Static checks are not a substitute for a Flutter or Android build. Flutter Analyze,
Flutter Test, Gradle/APK/AAB build, and on-device lifecycle tests remain mandatory
before relying on background scanning. Force Stop and OS process death cannot be
prevented; a later manual resume uses the saved checkpoint.
