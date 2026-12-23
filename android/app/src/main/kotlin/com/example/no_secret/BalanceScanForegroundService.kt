package com.example.no_secret

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

/**
 * Keeps the app process at foreground-service importance during an explicit
 * user-started balance scan. The scan logic remains in the Flutter isolate;
 * this service supplies the Android lifecycle/notification/wake-lock contract.
 */
class BalanceScanForegroundService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastNotificationText: String? = null

    private val refreshNotification = object : Runnable {
        override fun run() {
            updateNotificationIfChanged()
            handler.postDelayed(this, NOTIFICATION_REFRESH_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()

        val initialNotification = buildNotification(
            "اسکن موجودی در حال آماده‌سازی است…",
            0,
            0,
            false
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                ScanServiceContract.NOTIFICATION_ID,
                initialNotification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(ScanServiceContract.NOTIFICATION_ID, initialNotification)
        }
        acquirePartialWakeLock()
        handler.post(refreshNotification)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ScanServiceContract.ACTION_START) {
            val batchNumber = intent.getIntExtra(EXTRA_BATCH_NUMBER, 0)
            val totalPhrases = intent.getIntExtra(EXTRA_TOTAL_PHRASES, 0)
            getPreferences().edit()
                .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, true)
                .putBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, false)
                .putInt(ScanServiceContract.KEY_BATCH_NUMBER, batchNumber)
                .putInt(ScanServiceContract.KEY_CURRENT_PHRASE, 0)
                .putInt(ScanServiceContract.KEY_TOTAL_PHRASES, totalPhrases)
                .apply()
            lastNotificationText = null
            updateNotificationIfChanged()
        }
        // Do not auto-restart a service whose Dart scan isolate may have died.
        // The persisted scan checkpoint is resumed safely when the user reopens
        // the app and presses Resume.
        return START_NOT_STICKY
    }

    private fun getPreferences() = getSharedPreferences(
        ScanServiceContract.PREFERENCES,
        MODE_PRIVATE
    )

    private fun acquirePartialWakeLock() {
        try {
            val powerManager = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "$packageName:NoSecretBalanceScan"
            ).apply {
                setReferenceCounted(false)
                if (!isHeld) acquire()
            }
        } catch (_: RuntimeException) {
            // The foreground service still protects process importance if a
            // device/OEM refuses a partial wake lock.
            wakeLock = null
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            ScanServiceContract.NOTIFICATION_CHANNEL_ID,
            "بررسی موجودی No Secret",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "وضعیت اسکن دستی موجودی در پس‌زمینه"
            setShowBadge(false)
        }
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(channel)
    }

    private fun updateNotificationIfChanged() {
        val preferences = getPreferences()
        if (!preferences.getBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)) {
            return
        }

        val batchNumber = preferences.getInt(ScanServiceContract.KEY_BATCH_NUMBER, 0)
        val current = preferences.getInt(ScanServiceContract.KEY_CURRENT_PHRASE, 0)
        val total = preferences.getInt(ScanServiceContract.KEY_TOTAL_PHRASES, 0)
        val pauseRequested = preferences.getBoolean(
            ScanServiceContract.KEY_PAUSE_REQUESTED,
            false
        )
        val content = if (pauseRequested) {
            "درخواست توقف ثبت شد؛ عبارت جاری تکمیل می‌شود."
        } else {
            "پوشه $batchNumber · عبارت $current از $total"
        }
        if (content == lastNotificationText) return
        lastNotificationText = content

        val notification = buildNotification(content, current, total, pauseRequested)
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(ScanServiceContract.NOTIFICATION_ID, notification)
    }

    private fun buildNotification(
        content: String,
        current: Int,
        total: Int,
        pauseRequested: Boolean
    ): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, ScanServiceContract.NOTIFICATION_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("No Secret · بررسی موجودی")
            .setContentText(content)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setPriority(Notification.PRIORITY_LOW)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)

        if (total > 0) {
            builder.setProgress(total, current.coerceIn(0, total), false)
        }

        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        if (launchIntent != null) {
            val contentPendingIntent = PendingIntent.getActivity(
                this,
                CONTENT_REQUEST_CODE,
                launchIntent,
                pendingIntentFlags()
            )
            builder.setContentIntent(contentPendingIntent)
        }

        if (!pauseRequested) {
            val pauseIntent = Intent(this, PauseScanReceiver::class.java).apply {
                action = ScanServiceContract.ACTION_PAUSE
            }
            val pausePendingIntent = PendingIntent.getBroadcast(
                this,
                PAUSE_REQUEST_CODE,
                pauseIntent,
                pendingIntentFlags()
            )
            builder.addAction(
                android.R.drawable.ic_media_pause,
                "توقف پس از عبارت جاری",
                pausePendingIntent
            )
        }

        return builder.build()
    }

    private fun pendingIntentFlags(): Int {
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            flags = flags or PendingIntent.FLAG_IMMUTABLE
        }
        return flags
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15+ imposes a six-hour / 24-hour budget on dataSync FGS.
        // Stop cleanly at the OS deadline; SQLite checkpoints remain intact.
        getPreferences().edit()
            .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)
            .apply()
        stopSelf(startId)
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        getPreferences().edit()
            .putBoolean(ScanServiceContract.KEY_SERVICE_ACTIVE, false)
            .apply()
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: RuntimeException) {
            // Nothing else should prevent the foreground notification removal.
        } finally {
            wakeLock = null
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val EXTRA_BATCH_NUMBER = "batch_number"
        const val EXTRA_TOTAL_PHRASES = "total_phrases"

        private const val CONTENT_REQUEST_CODE = 9043
        private const val PAUSE_REQUEST_CODE = 9044
        private const val NOTIFICATION_REFRESH_MS = 1000L
    }
}
