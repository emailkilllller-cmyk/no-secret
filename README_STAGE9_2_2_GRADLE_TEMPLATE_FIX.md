# Stage 9.2.2 — Codemagic Gradle Template Compatibility Fix

## Reported failure

Codemagic stopped in `Generate Android host and apply security/signing configuration`
with:

```text
Unexpected Gradle template: expected exactly one dependencies block.
```

The previous `prepare_android_host.sh` searched for the literal substring
`dependencies {\n` and required it to occur exactly once. This made an unrelated
Toolchain task injection depend on the formatting and count of dependency blocks
in Flutter's generated Kotlin Gradle script.

## Changes

- `tool/prepare_android_host.sh` now runs a focused regression suite before creating
  or replacing the generated Android host, then invokes a standalone Gradle patcher.
- `tool/patch_android_gradle.py` applies the compileSdk floor, AGP baseline check,
  release signing configuration, and resolved toolchain guard.
- The toolchain guard is appended at Gradle script scope. It is not inserted into
  `dependencies`, so zero, one, or multiple dependency blocks do not affect it.
- The `buildTypes` block is located with a whitespace-tolerant line matcher and
  the signing block inherits its indentation.
- `tool/test_patch_android_gradle.py` tests standard Flutter Kotlin DSL, a template
  with multiple/indented dependency blocks, a template without a dependencies block, and a numeric compileSdk template.
- `tool/verify_android_host.py` checks that the new patcher and regression tests
  are wired into the CI host-generation path.

## Verification performed for this patch

- Gradle patcher regression tests: 4 fixture cases passed.
- `bash -n tool/prepare_android_host.sh`: passed.
- Python bytecode compilation for patcher, test, and verifier: passed.
- `python3 tool/verify_android_host.py --source-only`: passed.
- Full verifier against a synthetic generated Kotlin Gradle host after patching:
  passed (source/configuration contract only).

Flutter Analyze/Test, actual Flutter-generated host, Gradle compilation, signed APK
build, and physical-device tests have not been run here. Those remain Codemagic and
device verification steps. This patch does not claim a successful APK build.
