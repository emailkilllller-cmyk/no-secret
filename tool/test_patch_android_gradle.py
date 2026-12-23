#!/usr/bin/env python3
"""Regression tests for the generated Kotlin Gradle template patcher."""
from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PATCHER = ROOT / 'tool/patch_android_gradle.py'

SETTINGS = '''pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
plugins {
    id("com.android.application") version "8.6.1" apply false
    id("org.jetbrains.kotlin.android") version "2.1.0" apply false
}
'''


def run_case(label: str, app_text: str, expected_dependencies_blocks: int, expected_compile_sdk: str = 'maxOf(flutter.compileSdkVersion, 35)') -> None:
    with tempfile.TemporaryDirectory(prefix='no-secret-gradle-test-') as temp:
        temp_path = Path(temp)
        app = temp_path / 'build.gradle.kts'
        settings = temp_path / 'settings.gradle.kts'
        app.write_text(app_text)
        settings.write_text(SETTINGS)
        result = subprocess.run(
            [sys.executable, str(PATCHER), '--app-gradle', str(app), '--settings-gradle', str(settings)],
            text=True,
            capture_output=True,
        )
        if result.returncode != 0:
            raise AssertionError(f'{label}: patcher failed:\n{result.stdout}\n{result.stderr}')
        patched = app.read_text()
        if patched.count('dependencies {') != expected_dependencies_blocks:
            raise AssertionError(f'{label}: dependencies blocks were modified or lost')
        if patched.count('val verifyNoSecretAndroidToolchain by tasks.registering') != 1:
            raise AssertionError(f'{label}: toolchain guard was not appended exactly once')
        if patched.count('signingConfigs {') != 1:
            raise AssertionError(f'{label}: release signing block missing or duplicated')
        if 'signingConfig = signingConfigs.getByName("release")' not in patched:
            raise AssertionError(f'{label}: release build type was not switched to release signing')
        if f'compileSdk = {expected_compile_sdk}' not in patched:
            raise AssertionError(f'{label}: compileSdk value was not correctly enforced/preserved')
        if not patched.rstrip().endswith('dependsOn(verifyNoSecretAndroidToolchain)\n}'):
            raise AssertionError(f'{label}: toolchain guard is not at script scope at end of file')


def main() -> None:
    # Normal Flutter Kotlin DSL template: one top-level dependencies block.
    run_case(
        'standard Flutter template',
        '''plugins { id("com.android.application") }
android {
    compileSdk = flutter.compileSdkVersion
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
dependencies {
    implementation("org.jetbrains.kotlin:kotlin-stdlib")
}
''',
        1,
    )

    # Template variant with more than one dependency block and varied spacing.
    # The old exact-count anchor rejected this valid layout.
    run_case(
        'multiple dependencies / indented template',
        '''plugins { id("com.android.application") }
android {
  compileSdk = flutter.compileSdkVersion
  buildTypes {
    release {
      signingConfig = signingConfigs.getByName("debug")
    }
  }
}
    dependencies {
      implementation("example:first:1")
    }

// Flutter plugin dependencies may be emitted in a separate block.
dependencies {
    implementation("example:second:1")
}
''',
        2,
    )

    # A valid template without an application dependency declaration is also safe:
    # the guard is appended at script scope and does not require a dependencies block.
    run_case(
        'template without dependencies block',
        '''plugins { id("com.android.application") }
android {
    compileSdk = flutter.compileSdkVersion
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
''',
        0,
    )

    # API level already expressed numerically is preserved when >= 35.
    run_case(
        'numeric compileSdk template',
        '''plugins { id("com.android.application") }
android {
    compileSdk = 36
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
dependencies {}
''',
        1,
        expected_compile_sdk='36',
    )
    print('Gradle template patch regression tests passed (4 cases).')


if __name__ == '__main__':
    main()
