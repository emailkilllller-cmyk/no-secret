# No Secret — Stage 4.3 Android build preparation

This revision adds a reproducible Codemagic preparation step for the incomplete
Android overlay in the source archive.

## What the workflow does

1. Preserves the existing Android security overlay files.
2. Generates a fresh Flutter Android host project with the Flutter SDK available
   on the Codemagic build machine (`com.example.no_secret`). This supplies the
   Gradle Kotlin DSL files, Gradle wrapper, Flutter plugin loader, and generated
   launcher resources.
3. Restores the No Secret manifest, `FLAG_SECURE` MainActivity, theme resources,
   and backup/data-extraction exclusion rules.
4. Configures the generated release build to use the CodeMagic-provided
   `CM_KEYSTORE_PATH`, `CM_KEYSTORE_PASSWORD`, `CM_KEY_ALIAS`, and
   `CM_KEY_PASSWORD` values.
5. Runs dependency resolution, static analysis, unit tests, and a release APK
   build. The workflow references the CodeMagic keystore identity
   `no_secret_release`.

## Important limitations

- This source package has not been built with Flutter/Gradle in this environment.
  The first CodeMagic run is the required integration test of Flutter's current
  generated Android template and the preparation script.
- Do not treat a successful build as proof of all security properties. Install
  the APK on a test device and verify launch, secure-storage persistence,
  backup exclusion, screenshot/recents masking, and encrypted database contents.
- The Android application ID is `com.example.no_secret` for this initial build.
  If a different permanent application ID is chosen before release, it must be
  changed consistently before publishing; changing it later creates a different
  Android app identity.
- Keep the `.jks` file and its passwords outside the repository. CodeMagic's
  keystore reference must remain exactly `no_secret_release`.
