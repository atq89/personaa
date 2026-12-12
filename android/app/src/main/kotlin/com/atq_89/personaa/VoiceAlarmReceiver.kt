package com.atq_89.personaa

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager

/** Fires voice alarms and re-arms them after a reboot, app update or clock change. */
class VoiceAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        if (intent.action == VoiceAlarms.ACTION_FIRE) {
            val id = intent.getIntExtra("id", -1)
            if (id < 0) return
            val pending = goAsync()
            val pm = app.getSystemService(Context.POWER_SERVICE) as PowerManager
            val wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "personaa:voice-alarm")
            try {
                wake.acquire(30_000L)
            } catch (_: Exception) {
            }
            Thread {
                try {
                    VoiceAlarms.fire(app, id)
                } catch (_: Exception) {
                } finally {
                    try { if (wake.isHeld) wake.release() } catch (_: Exception) {}
                    pending.finish()
                }
            }.start()
        } else {
            VoiceAlarms.rearm(app)
        }
    }
}
