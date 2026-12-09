package com.example.personal_assistant

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject

class AssistantNotificationListener : NotificationListenerService() {
    companion object {
        private const val PREFS_NAME = "pa_notification_queue"
        private const val KEY_QUEUE = "pending_messages"

        private val CHANNEL_MAP = mapOf(
            "com.whatsapp" to "whatsapp",
            "com.whatsapp.w4b" to "whatsapp",
            "com.google.android.apps.messaging" to "sms",
            "com.android.mms" to "sms",
            "com.samsung.android.messaging" to "sms",
            "com.microsoft.teams" to "teams",
            "org.telegram.messenger" to "telegram",
            "com.skype.raider" to "skype",
            "com.cisco.webex.meetings" to "webex",
            "com.google.android.gm" to "email"
        )

        fun drainQueue(context: android.content.Context): String {
            val prefs = context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            val data = prefs.getString(KEY_QUEUE, "[]") ?: "[]"
            prefs.edit().putString(KEY_QUEUE, "[]").apply()
            return data
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val channel = CHANNEL_MAP[sbn.packageName] ?: return
        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim() ?: ""
        if (title.isEmpty() || text.isEmpty()) return

        val prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
        val arr = JSONArray(prefs.getString(KEY_QUEUE, "[]") ?: "[]")
        val item = JSONObject().apply {
            put("channel", channel)
            put("sender_name", title)
            put("sender_address", title)
            put("body", text)
            put("external_id", "${sbn.packageName}:${sbn.id}:${sbn.postTime}")
        }
        arr.put(item)
        prefs.edit().putString(KEY_QUEUE, arr.toString()).apply()
    }
}
