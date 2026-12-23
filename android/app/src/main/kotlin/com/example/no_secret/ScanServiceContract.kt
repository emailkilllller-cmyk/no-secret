package com.example.no_secret

internal object ScanServiceContract {
    const val METHOD_CHANNEL = "no_secret/scan_service"
    const val PREFERENCES = "no_secret_foreground_scan"

    const val KEY_SERVICE_ACTIVE = "service_active"
    const val KEY_PAUSE_REQUESTED = "pause_requested"
    const val KEY_BATCH_NUMBER = "batch_number"
    const val KEY_CURRENT_PHRASE = "current_phrase"
    const val KEY_TOTAL_PHRASES = "total_phrases"

    const val ACTION_START = "com.example.no_secret.action.START_SCAN"
    const val ACTION_PAUSE = "com.example.no_secret.action.PAUSE_AFTER_PHRASE"

    const val NOTIFICATION_CHANNEL_ID = "no_secret_balance_scan"
    const val NOTIFICATION_ID = 9042
}
