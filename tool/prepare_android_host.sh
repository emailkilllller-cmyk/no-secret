#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

OVERLAY_DIR="$(mktemp -d)"
GENERATED_DIR="$(mktemp -d)"
cleanup() { rm -rf "$OVERLAY_DIR" "$GENERATED_DIR"; }
trap cleanup EXIT

# Preserve the security-sensitive Android overlay before generating the missing
# Flutter Android host project (Gradle files, wrapper, plugin loader, icons).
for relative_path in \
  app/src/main/AndroidManifest.xml \
  app/src/main/kotlin/com/example/no_secret/MainActivity.kt \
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

# Replace the incomplete overlay only after the full generated host is ready.
rm -rf android
cp -a "$GENERATED_DIR/no_secret/android" android

# Restore the project's Android security overlay onto the generated host.
cp -a "$OVERLAY_DIR/." android/

python3 - <<'PY'
from pathlib import Path

path = Path('android/app/build.gradle.kts')
if not path.is_file():
    raise SystemExit('Generated android/app/build.gradle.kts was not found.')
text = path.read_text()

signing_block = '''    signingConfigs {
        create("release") {
            val keystorePath = System.getenv("CM_KEYSTORE_PATH")
            val keystorePassword = System.getenv("CM_KEYSTORE_PASSWORD")
            val keyAliasValue = System.getenv("CM_KEY_ALIAS")
            val keyPasswordValue = System.getenv("CM_KEY_PASSWORD")
            if (System.getenv("CI") == "true") {
                check(listOf(keystorePath, keystorePassword, keyAliasValue, keyPasswordValue).all { !it.isNullOrBlank() }) {
                    "CodeMagic Android signing variables are missing. Check android_signing and the keystore reference."
                }
            }
            if (!keystorePath.isNullOrBlank()) {
                storeFile = file(keystorePath)
                storePassword = keystorePassword
                keyAlias = keyAliasValue
                keyPassword = keyPasswordValue
            }
        }
    }

'''

# Fail closed: this workflow is a signed release build. The CI guard above
# requires the signing variables when CI is set; the release build must use
# this signing config rather than Flutter's default debug key.
anchor = '    buildTypes {\n'
if text.count(anchor) != 1:
    raise SystemExit('Unexpected Gradle template: expected exactly one buildTypes block.')
if 'signingConfigs {' in text:
    raise SystemExit('Generated Gradle file already contains signingConfigs; refusing duplicate patch.')
text = text.replace(anchor, signing_block + anchor, 1)
old = 'signingConfig = signingConfigs.getByName("debug")'
new = 'signingConfig = signingConfigs.getByName("release")'
if text.count(old) != 1:
    raise SystemExit('Unexpected Gradle template: expected the default debug signing assignment exactly once.')
text = text.replace(old, new, 1)
path.write_text(text)
print('Android host generated; No Secret security overlay and release signing configured.')
PY

# Ensure generated package identity matches the existing MainActivity package.
grep -q 'applicationId = "com.example.no_secret"' android/app/build.gradle.kts
grep -q '^package com.example.no_secret$' android/app/src/main/kotlin/com/example/no_secret/MainActivity.kt
