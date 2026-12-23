package com.example.no_secret

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.util.Collections
import java.util.WeakHashMap

class MainActivity : FlutterActivity() {
    private var notificationPermissionResult: MethodChannel.Result? = null

    // `provideFlutterEngine` may be called again when the Activity is recreated.
    // Track started engines by identity so the Dart entrypoint is executed once
    // per engine, never once per Activity attachment.
    private val entrypointLock = ENGINE_ENTRYPOINT_LOCK

    // Keep the FlutterEngine alive while the Activity is detached. The native
    // foreground service keeps the process important, so an active scan can
    // continue even if Android destroys the Activity task and later recreates it.
    override fun provideFlutterEngine(context: android.content.Context): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        return synchronized(cache) {
            cache.get(ENGINE_CACHE_ID) ?: FlutterEngine(context.applicationContext).also {
                cache.put(ENGINE_CACHE_ID, it)
            }
        }
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Prevent screenshots and sensitive content in the Android recents preview.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ScanServiceContract.METHOD_CHANNEL
        ).setMethodCallHandler { call, result ->
            val appContext = applicationContext
            val preferences = appContext.getSharedPreferences(
                ScanServiceContract.PREFERENCES,
                android.content.Context.MODE_PRIVATE
            )

            when (call.method) {
                "requestNotificationPermission" -> requestNotificationPermission(result)

                "start" -> {
                    val batchNumber = call.argument<Int>("batchNumber") ?: 0
                    val totalPhrases = call.argument<Int>("totalPhrases") ?: 0
                    if (batchNumber <= 0 || totalPhrases <= 0) {
                        result.error("INVALID_SCAN", "Invalid scan metadata.", null)
                    } else {
                        preferences.edit()
                            .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, true)
                            .putBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, false)
                            .putInt(ScanServiceContract.KEY_BATCH_NUMBER, batchNumber)
                            .putInt(ScanServiceContract.KEY_CURRENT_PHRASE, 0)
                            .putInt(ScanServiceContract.KEY_TOTAL_PHRASES, totalPhrases)
                            .apply()

                        val serviceIntent = Intent(
                            appContext,
                            BalanceScanForegroundService::class.java
                        ).apply {
                            action = ScanServiceContract.ACTION_START
                            putExtra(
                                BalanceScanForegroundService.EXTRA_BATCH_NUMBER,
                                batchNumber
                            )
                            putExtra(
                                BalanceScanForegroundService.EXTRA_TOTAL_PHRASES,
                                totalPhrases
                            )
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                appContext.startForegroundService(serviceIntent)
                            } else {
                                appContext.startService(serviceIntent)
                            }
                            result.success(true)
                        } catch (error: RuntimeException) {
                            preferences.edit()
                                .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)
                                .apply()
                            result.error("FOREGROUND_SERVICE_START_FAILED", error.message, null)
                        }
                    }
                }

                "update" -> {
                    val batchNumber = call.argument<Int>("batchNumber") ?: 0
                    val currentPhrase = call.argument<Int>("currentPhrase") ?: 0
                    val totalPhrases = call.argument<Int>("totalPhrases") ?: 0
                    preferences.edit()
                        .putInt(ScanServiceContract.KEY_BATCH_NUMBER, batchNumber)
                        .putInt(ScanServiceContract.KEY_CURRENT_PHRASE, currentPhrase)
                        .putInt(ScanServiceContract.KEY_TOTAL_PHRASES, totalPhrases)
                        .apply()
                    result.success(null)
                }

                "requestPause" -> {
                    preferences.edit()
                        .putBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, true)
                        .apply()
                    result.success(null)
                }

                "isPauseRequested" -> result.success(
                    preferences.getBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, false)
                )

                "isRunning" -> result.success(
                    preferences.getBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)
                )

                "stop" -> {
                    preferences.edit()
                        .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)
                        .putBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, false)
                        .apply()
                    appContext.stopService(
                        Intent(appContext, BalanceScanForegroundService::class.java)
                    )
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        // A host-provided FlutterEngine does NOT execute Dart automatically.
        // Start the Activity-selected entrypoint only after native channels and
        // the initial route are ready, so Dart startup cannot race channel setup.
        ensureDartEntrypointStarted(flutterEngine)
    }

    private fun ensureDartEntrypointStarted(engine: FlutterEngine) {
        synchronized(entrypointLock) {
            if (startedEngines.contains(engine)) return

            // A cached engine can also have been started by an application-level
            // pre-warm path. Record that state instead of executing main twice.
            if (engine.dartExecutor.isExecutingDart) {
                startedEngines.add(engine)
                return
            }

            try {
                // FlutterActivity normally sends the initial route immediately
                // before starting Dart. Because this Activity owns the start of
                // a host-provided engine, do that explicitly here as well.
                val initialRoute = getInitialRoute()
                    ?: (if (shouldHandleDeeplinking()) intent?.data?.toString() else null)
                    ?: "/"
                engine.navigationChannel.setInitialRoute(initialRoute)

                val appBundlePath = getAppBundlePath().takeIf { it.isNotBlank() }
                    ?: FlutterInjector.instance().flutterLoader().findAppBundlePath()
                val entrypointLibraryUri = getDartEntrypointLibraryUri()
                val entrypoint = if (entrypointLibraryUri.isNullOrBlank()) {
                    DartExecutor.DartEntrypoint(
                        appBundlePath,
                        getDartEntrypointFunctionName()
                    )
                } else {
                    DartExecutor.DartEntrypoint(
                        appBundlePath,
                        entrypointLibraryUri,
                        getDartEntrypointFunctionName()
                    )
                }

                engine.dartExecutor.executeDartEntrypoint(
                    entrypoint,
                    getDartEntrypointArgs()
                )
                startedEngines.add(engine)
            } catch (error: RuntimeException) {
                FlutterEngineCache.getInstance().remove(ENGINE_CACHE_ID)
                engine.destroy()
                throw error
            }
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }

        if (notificationPermissionResult != null) {
            result.error(
                "PERMISSION_REQUEST_IN_PROGRESS",
                "Notification permission request is already in progress.",
                null
            )
            return
        }

        notificationPermissionResult = result
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_PERMISSION_REQUEST_CODE
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST_CODE) return

        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        notificationPermissionResult?.success(granted)
        notificationPermissionResult = null
    }

    companion object {
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 9045
        private const val ENGINE_CACHE_ID = "no_secret_shared_flutter_engine"
        private val ENGINE_ENTRYPOINT_LOCK = Any()
        private val startedEngines = Collections.newSetFromMap(
            WeakHashMap<FlutterEngine, Boolean>()
        )
    }
}
