#!/usr/bin/env python3
"""Apply No Secret's Android toolchain and release-signing Gradle configuration.

The toolchain guard is appended at script scope. It deliberately does not depend
on the presence, indentation, or count of Gradle `dependencies` blocks.
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path


def version_tuple(value: str) -> tuple[int, int, int]:
    parts = [int(part) for part in value.split('.')]
    return tuple((parts + [0, 0, 0])[:3])  # type: ignore[return-value]


def patch_gradle(app_gradle: Path, settings_gradle: Path) -> None:
    if not app_gradle.is_file():
        raise SystemExit(f'Generated app Gradle file was not found: {app_gradle}')
    if not settings_gradle.is_file():
        raise SystemExit(f'Generated settings Gradle file was not found: {settings_gradle}')

    text = app_gradle.read_text()
    settings = settings_gradle.read_text()

    # API 35 foreground-service APIs require compileSdk 35 or newer.
    compile_matches = list(re.finditer(
        r'(?m)^([ \t]*compileSdk[ \t]*=[ \t]*)([^\r\n]+)(\r?)$', text
    ))
    if len(compile_matches) != 1:
        raise SystemExit(
            'Unsupported Gradle template: expected exactly one compileSdk assignment; '
            f'found {len(compile_matches)}.'
        )
    compile_match = compile_matches[0]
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
        compile_replacement = (
            f'maxOf(flutter.compileSdkVersion, {max(35, int(max_match.group(1)))})'
        )
    text = (
        text[:compile_match.start(2)]
        + compile_replacement
        + text[compile_match.end(2):]
    )

    # Verify AGP baseline for API 35.
    agp_matches = list(re.finditer(
        r'id\(["\']com\.android\.application["\']\)\s+version\s+["\']([0-9]+\.[0-9]+(?:\.[0-9]+)?)["\']',
        settings,
    ))
    if len(agp_matches) != 1:
        raise SystemExit(
            'Could not uniquely verify Android Gradle Plugin version in settings.gradle.kts; '
            f'found {len(agp_matches)} declarations.'
        )
    agp_version_text = agp_matches[0].group(1)
    if version_tuple(agp_version_text) < (8, 6, 0):
        raise SystemExit(
            f'Android Gradle Plugin {agp_version_text} is too old for compileSdk 35; need >= 8.6.0.'
        )

    # Insert release signing configuration immediately before android.buildTypes.
    build_types_matches = list(re.finditer(
        r'(?m)^([ \t]*)buildTypes[ \t]*\{[ \t]*\r?$', text
    ))
    if len(build_types_matches) != 1:
        raise SystemExit(
            'Unsupported Gradle template: expected exactly one buildTypes block; '
            f'found {len(build_types_matches)}.'
        )
    if re.search(r'(?m)^[ \t]*signingConfigs[ \t]*\{', text):
        raise SystemExit('Generated Gradle file already contains signingConfigs; refusing duplicate patch.')

    build_types_match = build_types_matches[0]
    indent = build_types_match.group(1)
    child_indent = indent + '    '
    grandchild_indent = child_indent + '    '
    signing_lines = [
        f'{indent}signingConfigs {{',
        f'{child_indent}create("release") {{',
        f'{grandchild_indent}val keystorePath = System.getenv("CM_KEYSTORE_PATH")',
        f'{grandchild_indent}val keystorePassword = System.getenv("CM_KEYSTORE_PASSWORD")',
        f'{grandchild_indent}val keyAliasValue = System.getenv("CM_KEY_ALIAS")',
        f'{grandchild_indent}val keyPasswordValue = System.getenv("CM_KEY_PASSWORD")',
        f'{grandchild_indent}if (System.getenv("CI") == "true") {{',
        f'{grandchild_indent}    check(listOf(keystorePath, keystorePassword, keyAliasValue, keyPasswordValue).all {{ !it.isNullOrBlank() }}) {{',
        f'{grandchild_indent}        "CodeMagic Android signing variables are missing. Check android_signing and the keystore reference."',
        f'{grandchild_indent}    }}',
        f'{grandchild_indent}}}',
        f'{grandchild_indent}if (!keystorePath.isNullOrBlank()) {{',
        f'{grandchild_indent}    storeFile = file(keystorePath)',
        f'{grandchild_indent}    storePassword = keystorePassword',
        f'{grandchild_indent}    keyAlias = keyAliasValue',
        f'{grandchild_indent}    keyPassword = keyPasswordValue',
        f'{grandchild_indent}}}',
        f'{child_indent}}}',
        f'{indent}}}',
        '',
    ]
    signing_block = '\n'.join(signing_lines)
    text = text[:build_types_match.start()] + signing_block + text[build_types_match.start():]

    # Replace exactly one generated debug signing assignment with release signing.
    debug_assignments = list(re.finditer(
        r'(?m)^([ \t]*)signingConfig[ \t]*=[ \t]*signingConfigs\.getByName\("debug"\)[ \t]*$',
        text,
    ))
    if len(debug_assignments) != 1:
        raise SystemExit(
            'Unsupported Gradle template: expected exactly one default debug signing assignment; '
            f'found {len(debug_assignments)}.'
        )
    text = re.sub(
        r'(?m)^([ \t]*)signingConfig([ \t]*=[ \t]*)signingConfigs\.getByName\("debug"\)([ \t]*)$',
        r'\1signingConfig\2signingConfigs.getByName("release")\3',
        text,
        count=1,
    )

    toolchain_check = r'''// Fail early if Flutter's resolved compileSdk is newer than this AGP supports.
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
}'''
    if 'verifyNoSecretAndroidToolchain' in text:
        raise SystemExit('Generated Gradle file already contains the No Secret toolchain guard.')

    # Do not inject into dependencies: Flutter/AGP templates may change its
    # indentation, formatting, or split dependencies across multiple blocks.
    text = text.rstrip() + '\n\n' + toolchain_check + '\n'
    app_gradle.write_text(text)
    print(
        f'Android Gradle configured; compileSdk floor 35, AGP {agp_version_text}, '
        'release signing, and resolved API/AGP/Gradle compatibility guard applied.'
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument('--app-gradle', type=Path, required=True)
    parser.add_argument('--settings-gradle', type=Path, required=True)
    args = parser.parse_args()
    patch_gradle(args.app_gradle, args.settings_gradle)


if __name__ == '__main__':
    main()
