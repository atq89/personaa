package com.atq_89.personaa

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Restarts the background service after the phone reboots or the app is updated (only when the setting is on). */
class BackgroundBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val a = intent?.action ?: return
        if (a == Intent.ACTION_BOOT_COMPLETED || a == Intent.ACTION_MY_PACKAGE_REPLACED) BackgroundService.start(context)
    }
}
