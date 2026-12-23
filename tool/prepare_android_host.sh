#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

OVERLAY_DIR="$(mktemp -d)"
GENERATED_DIR="$(mktemp -d)"
cleanup() { rm -rf "$OVERLAY_DIR" "$GENERATED_DIR"; }
trap cleanup EXIT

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

python3 - <<'PY'
from pathlib import Path
import re

app_gradle = Path('android/app/build.gradle.kts')
settings_gradle = Path('android/settings.gradle.kts')
if not app_gradle.is_file():
    raise SystemExit('Generated android/app/build.gradle.kts was not found.')
if not settings_gradle.is_file():
    raise SystemExit('Generated android/settings.gradle.kts was not found.')

text = app_gradle.read_text()
settings = settings_gradle.read_text()

# Android 15 foreground-service APIs (including Service.onTimeout) require
# compileSdk 35 or newer. Fail closed if the generated template is unfamiliar.
compile_match = re.search(r'(?m)^(\s*compileSdk\s*=\s*)([^\n]+)$', text)
if not compile_match:
    raise SystemExit('Could not locate compileSdk in generated app/build.gradle.kts.')
compile_expression = compile_match.group(2).strip()
if compile_expression == 'flutter.compileSdkVersion':
    compile_replacement = 'maxOf(flutter.compileSdkVersion, 35)'
elif compile_expression.isdigit():
    compile_replacement = str(max(35, int(compile_expression)))
else:
    max_match = re.fullmatch(
        r'maxOf\(\s*flutter\.compileSdkVersion\s*,\s*(\d+)\s*\)',
        compile_expression,
    )
    if not max_match:
        raise SystemExit(f'Unsupported compileSdk expression: {compile_expression!r}')
    compile_replacement = f'maxOf(flutter.compileSdkVersion, {max(35, int(max_match.group(1)))})'
text = text[:compile_match.start(2)] + compile_replacement + text[compile_match.end(2):]

# API 35 requires Android Gradle Plugin 8.6.0 or newer.
agp_match = re.search(
    r'id\(["\']com\.android\.application["\']\)\s+version\s+["\']([0-9]+\.[0-9]+(?:\.[0-9]+)?)',
    settings,
)
if not agp_match:
    raise SystemExit('Could not verify Android Gradle Plugin version in settings.gradle.kts.')
agp_version = tuple(int(part) for part in (agp_match.group(1).split('.') + ['0'])[:3])
if agp_version < (8, 6, 0):
    raise SystemExit(
        f'Android Gradle Plugin {agp_match.group(1)} is too old for compileSdk 35; need >= 8.6.0.'
    )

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

# Validate the resolved compileSdk against the AGP minimum for that Android API
# level at Gradle execution time. The Flutter template may resolve above API 35.
toolchain_check = r'''
// Fail early if Flutter's resolved compileSdk is newer than this AGP supports.
val verifyNoSecretAndroidToolchain by tasks.registering {
    doLast {
        val apiLevel = android.compileSdk
            ?: throw GradleException("No Android compileSdk was resolved.")
        val apiMinor = runCatching {
            android.javaClass.methods
                .firstOrNull { it.name == "getCompileSdkMinor" && it.parameterCount == 0 }
                ?.invoke(android) as? Int ?: 0
        }.getOrDefault(0)

        if (apiLevel < 35) {
            throw GradleException("No Secret foreground scan requires compileSdk 35 or newer; resolved $apiLevel.")
        }
        if (apiLevel > 37 || (apiLevel == 37 && apiMinor > 2)) {
            throw GradleException("No compatibility rule is registered for compileSdk $apiLevel.$apiMinor; update the toolchain verifier.")
        }

        val (minimumAgp, minimumGradle) = when {
            apiLevel >= 37 && apiMinor >= 2 -> "9.4.0" to "9.6.0"
            apiLevel >= 37 && apiMinor >= 1 -> "9.3.1" to "9.5.0"
            apiLevel >= 37 -> "9.1.1" to "9.3.1"
            apiLevel >= 36 && apiMinor >= 1 -> "8.13.0" to "8.13.0"
            apiLevel >= 36 -> "8.9.1" to "8.11.1"
            else -> "8.6.0" to "8.7"
        }
        fun versionParts(value: String): List<Int> = value.split(".")
            .map { it.takeWhile(Char::isDigit).toIntOrNull() ?: 0 }
            .let { it + List((3 - it.size).coerceAtLeast(0)) { 0 } }
        fun isAtLeast(actual: String, required: String): Boolean {
            val actualParts = versionParts(actual)
            val requiredParts = versionParts(required)
            val comparison = (0..2).firstNotNullOfOrNull { index ->
                actualParts[index].compareTo(requiredParts[index]).takeIf { it != 0 }
            } ?: 0
            return comparison >= 0
        }

        val actualAgp = com.android.Version.ANDROID_GRADLE_PLUGIN_VERSION
        if (!isAtLeast(actualAgp, minimumAgp)) {
            throw GradleException("compileSdk $apiLevel.$apiMinor requires Android Gradle Plugin >= $minimumAgp; found $actualAgp.")
        }
        val actualGradle = org.gradle.util.GradleVersion.current().version
        if (!isAtLeast(actualGradle, minimumGradle)) {
            throw GradleException("compileSdk $apiLevel.$apiMinor requires Gradle >= $minimumGradle; found $actualGradle.")
        }
        logger.lifecycle("No Secret Android toolchain OK: compileSdk $apiLevel.$apiMinor, AGP $actualAgp (minimum $minimumAgp), Gradle $actualGradle (minimum $minimumGradle).")
    }
}
tasks.matching { it.name == "preBuild" }.configureEach {
    dependsOn(verifyNoSecretAndroidToolchain)
}
'''
if 'verifyNoSecretAndroidToolchain' in text:
    raise SystemExit('Generated Gradle file already contains the No Secret toolchain guard.')
anchor = 'dependencies {\n'
if text.count(anchor) != 1:
    raise SystemExit('Unexpected Gradle template: expected exactly one dependencies block.')
text = text.replace(anchor, toolchain_check + anchor, 1)
app_gradle.write_text(text)
print(
    f'Android host generated; compileSdk floor 35 and AGP {agp_match.group(1)} baseline verified; '
    'resolved API/AGP compatibility guard, security overlay, foreground service, and release signing configured.'
)
PY

# Ensure package identity and native/Gradle contracts match before building.
grep -q 'applicationId = "com.example.no_secret"' android/app/build.gradle.kts
grep -q '^package com.example.no_secret$' android/app/src/main/kotlin/com/example/no_secret/MainActivity.kt
python3 tool/verify_android_host.py --android-dir android
