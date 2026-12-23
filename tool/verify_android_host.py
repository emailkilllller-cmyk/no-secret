#!/usr/bin/env python3
"""Static integration checks for No Secret's Android foreground scan host.

This verifies source/configuration contracts only. It is not a substitute for
Gradle compilation or physical-device lifecycle tests.
"""
from __future__ import annotations

import argparse
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID_NS = '{http://schemas.android.com/apk/res/android}'
MIN_AGP = (8, 6, 0)
MIN_COMPILE_SDK = 35


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f'FAIL: {message}')
    print(f'PASS: {message}')


def version_tuple(value: str) -> tuple[int, int, int]:
    parts = [int(part) for part in value.split('.')]
    return tuple((parts + [0, 0, 0])[:3])  # type: ignore[return-value]


def verify_source(root: Path, android_dir: Path) -> None:
    manifest_path = android_dir / 'app/src/main/AndroidManifest.xml'
    main_activity_path = android_dir / 'app/src/main/kotlin/com/example/no_secret/MainActivity.kt'
    service_path = android_dir / 'app/src/main/kotlin/com/example/no_secret/BalanceScanForegroundService.kt'
    receiver_path = android_dir / 'app/src/main/kotlin/com/example/no_secret/PauseScanReceiver.kt'
    contract_path = android_dir / 'app/src/main/kotlin/com/example/no_secret/ScanServiceContract.kt'
    bridge_path = root / 'lib/security/android_foreground_scan_service.dart'
    page_path = root / 'lib/features/phrase_generation/phrase_balance_scan_page.dart'
    db_path = root / 'lib/data/no_secret_database.dart'
    repo_path = root / 'lib/data/phrase_balance_scan_repository.dart'
    host_script_path = root / 'tool/prepare_android_host.sh'
    gradle_patcher_path = root / 'tool/patch_android_gradle.py'
    gradle_patcher_test_path = root / 'tool/test_patch_android_gradle.py'
    migration_test_path = root / 'test/database_migration_test.dart'
    repository_test_path = root / 'test/phrase_balance_scan_repository_test.dart'
    service_test_path = root / 'test/android_foreground_scan_service_test.dart'
    limiter_path = root / 'lib/security/adaptive_rate_limiter.dart'
    provider_repo_path = root / 'lib/data/provider_rate_limit_repository.dart'
    balance_service_path = root / 'lib/security/native_balance_check_service.dart'
    derivation_path = root / 'lib/security/wallet_address_derivation_service.dart'
    provider_repo_test_path = root / 'test/provider_rate_limit_repository_test.dart'
    profile_migration_test_path = root / 'test/database_profile_migration_test.dart'

    for path in (
        manifest_path, main_activity_path, service_path, receiver_path,
        contract_path, bridge_path, page_path, db_path, repo_path,
        host_script_path, gradle_patcher_path, gradle_patcher_test_path,
        migration_test_path, repository_test_path, service_test_path,
        limiter_path, provider_repo_path, balance_service_path, derivation_path,
        provider_repo_test_path, profile_migration_test_path,
    ):
        require(path.is_file(), f'required file exists: {path.relative_to(root)}')

    manifest = ET.parse(manifest_path).getroot()
    permissions = {
        element.attrib.get(ANDROID_NS + 'name')
        for element in manifest.findall('uses-permission')
    }
    required_permissions = {
        'android.permission.FOREGROUND_SERVICE',
        'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.WAKE_LOCK',
    }
    require(required_permissions.issubset(permissions), 'manifest declares all foreground-service permissions')

    app = manifest.find('application')
    require(app is not None, 'manifest contains application element')
    service = app.find("service[@android:name='.BalanceScanForegroundService']", {'android': ANDROID_NS[1:-1]}) if app is not None else None
    require(service is not None, 'foreground service is registered in manifest')
    if service is not None:
        require(service.attrib.get(ANDROID_NS + 'foregroundServiceType') == 'dataSync', 'service foreground type is dataSync')
        require(service.attrib.get(ANDROID_NS + 'stopWithTask') == 'false', 'service is not stopped when task is removed')
        require(service.attrib.get(ANDROID_NS + 'exported') == 'false', 'foreground service is not exported')
    receiver = app.find("receiver[@android:name='.PauseScanReceiver']", {'android': ANDROID_NS[1:-1]}) if app is not None else None
    require(receiver is not None, 'notification pause receiver is registered')
    if receiver is not None:
        require(receiver.attrib.get(ANDROID_NS + 'exported') == 'false', 'pause receiver is not exported')

    main = main_activity_path.read_text()
    require(main.count('executeDartEntrypoint(') == 1, 'Dart entrypoint has exactly one call site in MainActivity')
    require('getDartEntrypointFunctionName()' in main and 'DartExecutor.DartEntrypoint(' in main, 'Activity-selected Dart entrypoint is explicitly constructed')
    require('engine.navigationChannel.setInitialRoute(initialRoute)' in main, 'initial route is sent before Dart entrypoint starts')
    require('getDartEntrypointArgs()' in main and 'getDartEntrypointLibraryUri()' in main, 'Activity entrypoint arguments and optional library URI are preserved')
    require('engine.dartExecutor.isExecutingDart' in main, 'already-running engine is not started a second time')
    require('shouldDestroyEngineWithHost(): Boolean = false' in main, 'FlutterEngine survives Activity detachment')
    require('FlutterEngineCache.getInstance()' in main and 'cache.get(ENGINE_CACHE_ID)' in main, 'FlutterEngine is reused from the process cache')
    channel_setup = main.find('MethodChannel(')
    entrypoint_start = main.find('ensureDartEntrypointStarted(flutterEngine)')
    require(channel_setup >= 0 and entrypoint_start > channel_setup, 'native scan channel is installed before Dart starts')
    require('startedEngines.contains(engine)' in main and 'startedEngines.add(engine)' in main, 'entrypoint startup is guarded per engine')

    service_text = service_path.read_text()
    require('startForeground(' in service_text, 'service promotes itself to foreground immediately')
    require('return START_NOT_STICKY' in service_text, 'service does not restart without its Dart scan isolate')
    require('PowerManager.PARTIAL_WAKE_LOCK' in service_text and 'wakeLock?.let' in service_text and 'it.release()' in service_text, 'partial wake lock is acquired and released')
    require('override fun onTimeout(startId: Int, fgsType: Int)' in service_text and 'stopSelf(startId)' in service_text, 'Android 15 dataSync timeout stops service cleanly')
    require('توقف پس از عبارت جاری' in service_text, 'notification exposes the safe pause action')

    receiver_text = receiver_path.read_text()
    require('KEY_PAUSE_REQUESTED, true' in receiver_text, 'notification receiver persists pause request')
    require('PauseScanReceiver::class.java' in service_text and 'ACTION_PAUSE' in service_text, 'notification pause PendingIntent targets the internal receiver')
    contract = contract_path.read_text()
    require('ACTION_PAUSE' in contract and 'ACTION_PAUSE' in receiver_text, 'pause broadcast action is shared by service and receiver')
    require('KEY_SERVICE_ACTIVE, false' in service_text and 'wakeLock?.let' in service_text, 'service shutdown clears active state and releases wake lock')

    bridge = bridge_path.read_text()
    channel_match = re.search(r'METHOD_CHANNEL\s*=\s*"([^"]+)"', contract)
    bridge_match = re.search(r"MethodChannel\('([^']+)'\)", bridge)
    require(channel_match is not None and bridge_match is not None and channel_match.group(1) == bridge_match.group(1), 'Dart and Kotlin MethodChannel names match')
    for method in ('requestNotificationPermission', 'start', 'update', 'requestPause', 'isPauseRequested', 'isRunning', 'stop'):
        require(f'"{method}"' in main and f"'{method}'" in bridge, f'MethodChannel operation matches: {method}')

    page = page_path.read_text()
    lifecycle_start = page.find('void didChangeAppLifecycleState(AppLifecycleState state)')
    lifecycle_end = page.find('\n  void _closeBalanceService()', lifecycle_start)
    require(lifecycle_start >= 0 and lifecycle_end > lifecycle_start, 'app lifecycle observer is present')
    lifecycle = page[lifecycle_start:lifecycle_end]
    require('AppLifecycleState.inactive) return' in lifecycle, 'notification shade / inactive transition does not pause scan')
    require('_requestPause(' not in lifecycle, 'background lifecycle callbacks do not request pause')
    require('AndroidForegroundScanService.isPauseRequested()' in page, 'Dart controller polls notification pause request')
    require('AndroidForegroundScanService.isRunning()' in page, 'Dart controller detects native service stop')

    db = db_path.read_text()
    repo = repo_path.read_text()
    require('schemaVersion = 7' in db, 'database schema is version 7')
    require('provider_rate_limit_state' in db and '_upgradeStage921' in db, 'v7 migration creates persistent provider throttle state')
    require('confirmed_atomic_amount TEXT' in db and 'pending_atomic_amount TEXT' in db, 'fresh schema keeps confirmed and mempool Bitcoin amounts separately')
    require('oldVersion < 7' in db, 'v6-to-v7 migration is registered')
    require('scan_plan_version TEXT NOT NULL DEFAULT' in db, 'scan plan marker is part of fresh schema')
    require('_upgradePhraseBalanceScanPlan' in db and 'oldVersion < 6' in db, 'v5-to-v6 migration adds scan plan marker')
    require('storedPlanVersion != currentPlanVersion' in repo, 'repository detects changed scan plan')
    require('lastCompleted = planChanged' in repo, 'changed plan rewinds cursor before rescan')
    require("'scan_plan_version': currentPlanVersion" in repo, 'current plan marker is persisted')
    require('pendingAddresses' in repo and "'complete'" in repo and "'accountNotFound'" in repo, 'only final current identities are skipped on resume')
    require('Phrase $phraseNumber is not complete' in repo, 'cursor advance is blocked until current expected results are final')
    limiter = limiter_path.read_text()
    provider_repo = provider_repo_path.read_text()
    balance_service = balance_service_path.read_text()
    derivation = derivation_path.read_text()
    require('Future<void> initialize()' in limiter and 'await _persist(provider)' in limiter, 'provider limiter restores and persists state before requests')
    require('blocked: isBlocked(provider)' in limiter and 'pendingAllowedAt: _nextAllowedAt' in limiter, 'provider block and retry deadline are persisted together')
    require('CREATE TABLE IF NOT EXISTS provider_rate_limit_state' in db and 'implements AdaptiveRateLimitStateStore' in provider_repo, 'SQLite provider state adapter exists')
    require('rateLimitStateStore: _providerRateLimitRepository' in page, 'scan page injects persistent provider state')
    require('confirmedAtomicAmount: confirmedSatoshis' in balance_service and 'pendingAtomicAmount: pendingSatoshis' in balance_service, 'Bitcoin result separates confirmed and mempool delta')
    require('confirmed_atomic_amount' in repo and 'pending_atomic_amount' in repo, 'repository persists Bitcoin confirmed and mempool fields')
    require('stableDerivationProfile {' in derivation and 'BIP${spec.purpose}-0' in derivation and 'BIP44-60' in derivation and 'BIP44-195' in derivation, 'known derivation paths resolve to stable profile IDs')
    require('BIP44-60' in db and 'BIP44-195' in db and 'legacy-duplicate:' in db, 'migration canonicalises profiles while retaining duplicate legacy rows')
    require('survive database reopen' in provider_repo_test_path.read_text(), 'provider state persistence test covers database reopen')
    require('without deleting duplicate history' in profile_migration_test_path.read_text(), 'profile migration test preserves duplicate historical rows')
    require('resetProviderAccess' in balance_service and 'listBlockedProviders' in page, 'user can explicitly inspect and reset a blocked provider after access review')
    complete_start = repo.find('Future<void> complete(int batchId)')
    complete_end = repo.find('Future<List<Map<String, Object?>>> listResults', complete_start)
    complete_method = repo[complete_start:complete_end] if complete_start >= 0 and complete_end > complete_start else ''
    require('unsuccessfulRows' not in complete_method and 'result_status NOT IN' not in complete_method, 'folder completion is not blocked by retired historical failures')
    require('scan_plan_version' in migration_test_path.read_text() and 'lastCompletedPhraseNumber, 0' in migration_test_path.read_text(), 'migration test covers old cursor rewind')
    repo_test = repository_test_path.read_text()
    require('retired-token-result' in repo_test and 'reopened.lastCompletedPhraseNumber, 1' in repo_test, 'repository test covers stale failed rows after plan change')
    require('BalanceCheckStatus.failed' in repo_test and 'throwsA(isA<StateError>())' in repo_test, 'failed current-plan result cannot advance the cursor')
    require("'result_status': 'accountNotFound'" in repo_test, 'accountNotFound is a final response, not a confirmed zero')
    require('repository.complete(1)' in repo_test and "status, 'completed'" in repo_test, 'retired failed row does not block current-plan completion')
    require('notification pause request is observable' in service_test_path.read_text(), 'MethodChannel pause contract test exists')
    require('stopForeground(STOP_FOREGROUND_REMOVE)' in service_text and 'stopSelf(startId)' in service_text, 'service lifecycle releases foreground state on teardown and timeout')

    host_script = host_script_path.read_text()
    gradle_patcher = gradle_patcher_path.read_text()
    gradle_patcher_test = gradle_patcher_test_path.read_text()
    require('python3 tool/test_patch_android_gradle.py' in host_script, 'CI runs Gradle-template patcher regression tests before host generation')
    require('python3 tool/patch_android_gradle.py' in host_script, 'CI uses the standalone Gradle-template patcher')
    require('maxOf(flutter.compileSdkVersion, 35)' in gradle_patcher, 'CI host generator enforces compileSdk API 35 floor')
    require('8, 6, 0' in gradle_patcher and 'Android Gradle Plugin' in gradle_patcher, 'CI host generator checks AGP API 35 baseline')
    require("text = text.rstrip() + '\\n\\n' + toolchain_check + '\\n'" in gradle_patcher, 'toolchain guard is appended at script scope, not inserted into dependencies')
    require("anchor = 'dependencies {\\n'" not in gradle_patcher, 'Gradle patcher does not depend on a fragile dependencies anchor')
    for required in ('9.4.0', '9.3.1', '9.1.1', '8.13.0', '8.9.1', '8.6.0', '9.6.0', '9.5.0', '9.3.1', '8.13.0', '8.11.1', '8.7'):
        require(f'\"{required}\"' in gradle_patcher, f'CI Gradle guard includes Android toolchain compatibility ({required})')
    for case in ('standard Flutter template', 'multiple dependencies / indented template', 'template without dependencies block', 'numeric compileSdk template'):
        require(case in gradle_patcher_test, f'Gradle patcher regression fixture exists: {case}')


def verify_gradle(android_dir: Path) -> None:
    app_gradle = android_dir / 'app/build.gradle.kts'
    settings_gradle = android_dir / 'settings.gradle.kts'
    require(app_gradle.is_file(), 'generated app/build.gradle.kts exists')
    require(settings_gradle.is_file(), 'generated settings.gradle.kts exists')
    app_text = app_gradle.read_text()
    settings_text = settings_gradle.read_text()

    compile_match = re.search(r'(?m)^\s*compileSdk\s*=\s*(.+?)\s*$', app_text)
    require(compile_match is not None, 'compileSdk is declared in Gradle')
    if compile_match:
        expression = compile_match.group(1)
        numeric_match = re.fullmatch(r'(\d+)', expression)
        max_match = re.fullmatch(r'maxOf\(\s*flutter\.compileSdkVersion\s*,\s*(\d+)\s*\)', expression)
        sdk_ok = (numeric_match is not None and int(numeric_match.group(1)) >= MIN_COMPILE_SDK) or (
            max_match is not None and int(max_match.group(1)) >= MIN_COMPILE_SDK
        )
        require(sdk_ok, f'compileSdk is guaranteed to be at least API {MIN_COMPILE_SDK}')

    agp_match = re.search(
        r'id\(["\']com\.android\.application["\']\)\s+version\s+["\']([0-9]+\.[0-9]+(?:\.[0-9]+)?)',
        settings_text,
    )
    require(agp_match is not None, 'Android Gradle Plugin version is declared and readable')
    if agp_match:
        require(version_tuple(agp_match.group(1)) >= MIN_AGP, 'Android Gradle Plugin is at least 8.6.0 for API 35')
    require('verifyNoSecretAndroidToolchain' in app_text, 'Gradle build validates the resolved compileSdk/AGP combination before preBuild')
    require('android.compileSdk' in app_text and 'getCompileSdkMinor' in app_text, 'Gradle guard reads the resolved Android API level and minor level')
    for required in ('9.4.0', '9.3.1', '9.1.1', '8.13.0', '8.9.1', '8.6.0', '9.6.0', '9.5.0', '9.3.1', '8.13.0', '8.11.1', '8.7'):
        require(f'"{required}"' in app_text, f'Gradle resolved-SDK check includes Android toolchain version {required}')
    require('GradleVersion.current().version' in app_text, 'Gradle guard also validates the running Gradle wrapper version')


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument('--android-dir', type=Path, default=Path('android'))
    parser.add_argument('--source-only', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    android_dir = args.android_dir.resolve()
    verify_source(root, android_dir)
    if not args.source_only:
        verify_gradle(android_dir)
    print('Android foreground scan static checks passed. Flutter/Gradle compilation and device tests remain separate.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ET.ParseError, ValueError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        raise SystemExit(1)
