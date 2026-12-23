# No Secret – Stage 9.2.3: Flutter Analyze cleanup

This patch addresses the five analyzer findings reported by Codemagic after the
Stage 9.2.2 Gradle-template fix:

1. `AdaptiveRateLimiter` now uses a public factory constructor with the same
   named arguments and defaults, delegating to a private generative constructor
   that initializes the private `_stateStore` field directly. Existing call
   sites continue to use `stateStore:`; the storage adapter is not exposed as a
   public field.
2. Removes the redundant `package:sqflite/sqflite.dart` import from the four
   tests where `sqflite_common_ffi/sqflite_ffi.dart` already provides the used
   symbols.

Files changed:
- `lib/security/adaptive_rate_limiter.dart` (replace)
- `test/database_migration_test.dart` (replace)
- `test/database_profile_migration_test.dart` (replace)
- `test/phrase_balance_scan_repository_test.dart` (replace)
- `test/provider_rate_limit_repository_test.dart` (replace)
- this README (new)

Validation in the patch-preparation environment:
- Confirmed the five diagnostics in the supplied Codemagic screenshot.
- Confirmed all existing call sites still use the unchanged `stateStore:` API.
- Confirmed the four removed imports are duplicated by the `sqflite_common_ffi`
  import according to the analyzer's diagnostic.
- ZIP integrity and SHA-256 are checked after packaging.

Flutter/Dart SDKs are not installed in this preparation environment. Therefore
`flutter analyze`, `flutter test`, Gradle build, and device tests have not been
run here. Run them in Codemagic after applying this patch.
