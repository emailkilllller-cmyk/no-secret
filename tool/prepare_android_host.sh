#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

OVERLAY_DIR="$(mktemp -d)"
GENERATED_DIR="$(mktemp -d)"
cleanup() { rm -rf "$OVERLAY_DIR" "$GENERATED_DIR"; }
trap cleanup EXIT

# Validate Gradle patch behavior before creating or replacing the Android host.
python3 tool/test_patch_android_gradle.py

# Preserve the security-sensitive Android overlay and native foreground scan
# service before generating the Android host project in CI.
for relative_path in \
  app/src/main/AndroidManifest.xml \
  app/src/main/kotlin/com/example/no_secret/MainActivity.kt \
  app/src/main/kotlin/com/example/no_secret/ScanServiceContract.kt \
  app/src/main/kotlin/com/example/no_secret/BalanceScanForegroundService.kt \
  app/src/main/kotlin/com/example/no_secret/PauseScanReceiver.kt \
  app/src/main/res/values/styles.xml \
  app/src/main/res/values-night/styles.xml \
  app/src/main/res/xml/backup_rules.xml \
  app/src/main/res/xml/data_extraction_rules.xml; do
  if [[ ! -f "android/$relative_path" ]]; then
    echo "Missing required Android overlay file: android/$relative_path" >&2
    exit 1
  fi
  mkdir -p "$OVERLAY_DIR/$(dirname "$relative_path")"
  cp "android/$relative_path" "$OVERLAY_DIR/$relative_path"
done

if ! flutter create --platforms=android --org com.example --project-name no_secret "$GENERATED_DIR/no_secret"; then
  echo "Flutter could not generate the Android host project." >&2
  exit 1
fi
if [[ ! -f "$GENERATED_DIR/no_secret/android/settings.gradle.kts" || ! -f "$GENERATED_DIR/no_secret/android/gradlew" ]]; then
  echo "Flutter generated an incomplete Android host (Gradle settings/wrapper missing)." >&2
  exit 1
fi

# Replace the incomplete overlay only after the generated host is complete.
rm -rf android
cp -a "$GENERATED_DIR/no_secret/android" android
cp -a "$OVERLAY_DIR/." android/

python3 tool/patch_android_gradle.py \
  --app-gradle android/app/build.gradle.kts \
  --settings-gradle android/settings.gradle.kts

# Ensure package identity and native/Gradle contracts match before building.
grep -q 'applicationId = "com.example.no_secret"' android/app/build.gradle.kts
grep -q '^package com.example.no_secret$' android/app/src/main/kotlin/com/example/no_secret/MainActivity.kt
python3 tool/verify_android_host.py --android-dir android
