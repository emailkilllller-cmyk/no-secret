package com.example.no_secret

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Stores a pause request; Dart applies it after the currently active phrase. */
class PauseScanReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ScanServiceContract.ACTION_PAUSE) return

        context.getSharedPreferences(
            ScanServiceContract.PREFERENCES,
            Context.MODE_PRIVATE
        ).edit()
            .putBoolean(ScanServiceContract.KEY_PAUSE_REQUESTED, true)
            .apply()
    }
}
