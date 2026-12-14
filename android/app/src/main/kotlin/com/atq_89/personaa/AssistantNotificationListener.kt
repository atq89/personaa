package com.atq_89.personaa

import android.app.Notification
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject

class AssistantNotificationListener : NotificationListenerService() {
    companion object {
        private const val PREFS_NAME = "pa_notification_queue"
        private const val KEY_QUEUE = "pending_messages"
        private const val MAX_QUEUE = 300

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
            "com.google.android.gm" to "email",
            "com.microsoft.office.outlook" to "email",
            "com.samsung.android.email.provider" to "email",
            "com.yahoo.mobile.client.android.mail" to "email"
        )

        fun drainQueue(context: android.content.Context): String {
            val prefs = context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            val data = prefs.getString(KEY_QUEUE, "[]") ?: "[]"
            prefs.edit().putString(KEY_QUEUE, "[]").apply()
            return data
        }
    }

    private fun cleanBidi(s: String?): String {
        if (s == null) return ""
        return s.replace(Regex("[\u200E\u200F\u202A-\u202E\u2066-\u2069]"), "").trim()
    }

    private fun extractPhoneHint(extras: Bundle, fallbackTitle: String): String {
        val candidates = mutableListOf(
            fallbackTitle,
            cleanBidi(extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()),
            cleanBidi(extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()),
            cleanBidi(extras.getCharSequence(Notification.EXTRA_INFO_TEXT)?.toString())
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val msgs = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
            msgs?.forEach { p ->
                val b = p as? Bundle ?: return@forEach
                candidates.add(cleanBidi(b.getCharSequence("sender")?.toString()))
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    val person = b.getParcelable<android.app.Person>("sender_person")
                    person?.uri?.let { uri ->
                        // Only extract tel: URIs; ignore content:// contact lookup IDs
                        if (uri.startsWith("tel:", ignoreCase = true)) {
                            candidates.add(cleanBidi(uri.substring(4)))
                        }
                    }
                    person?.name?.let { candidates.add(cleanBidi(it.toString())) }
                }
            }
        }
        val phoneRx = Regex("(?:\\+|00|0)\\d[\\d\\s\\-()]{7,15}\\d")
        for (c in candidates) {
            val m = phoneRx.find(c)
            if (m != null) {
                val digits = m.value.replace(Regex("\\D"), "")
                if (digits.length in 9..15) return m.value.trim()
            }
        }
        return fallbackTitle
    }

    /** Latest message of a MessagingStyle notification (WhatsApp/Telegram/SMS),
     *  so cumulative "3 new messages" updates are not re-ingested as new text. */
    private fun latestMessagingLine(extras: Bundle): Pair<String, String>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return null
        val msgs = extras.getParcelableArray(Notification.EXTRA_MESSAGES) ?: return null
        val last = msgs.lastOrNull() as? Bundle ?: return null
        val text = cleanBidi(last.getCharSequence("text")?.toString())
        if (text.isEmpty()) return null
        var sender = cleanBidi(last.getCharSequence("sender")?.toString())
        if (sender.isEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            val person = last.getParcelable<android.app.Person>("sender_person")
            sender = cleanBidi(person?.name?.toString())
        }
        return Pair(sender, text)
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        // Keeps the missed-call watcher alive whenever message capture is running.
        MissedCallAutoReply.ensureWatching(applicationContext)
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        try {
            handleNotification(sbn)
        } catch (_: Exception) {
            // Never let one malformed notification crash the listener service.
        }
    }

    private fun handleNotification(sbn: StatusBarNotification) {
        val flags = sbn.notification.flags
        if ((flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if ((flags and Notification.FLAG_ONGOING_EVENT) != 0) return
        val channel = CHANNEL_MAP[sbn.packageName] ?: return
        val extras = sbn.notification.extras
        val rawTitle = cleanBidi(
            (extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)
                ?: extras.getCharSequence(Notification.EXTRA_TITLE))?.toString()
        )
        val title = rawTitle.removePrefix("~").trim()
        val bigText = cleanBidi(extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString())
        val baseText = cleanBidi(extras.getCharSequence(Notification.EXTRA_TEXT)?.toString())
        val textLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.mapNotNull { cleanBidi(it?.toString()).takeIf { s -> s.isNotEmpty() } }
            ?.joinToString("\n") ?: ""
        val latest = latestMessagingLine(extras)
        val isGroup = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            extras.getBoolean(Notification.EXTRA_IS_GROUP_CONVERSATION, false)
        val text = when {
            latest != null && isGroup && latest.first.isNotEmpty() &&
                !latest.first.equals(title, ignoreCase = true) -> "${latest.first}: ${latest.second}"
            latest != null -> latest.second
            bigText.isNotEmpty() -> bigText
            textLines.isNotEmpty() -> textLines
            else -> baseText
        }
        if (title.isEmpty() || text.isEmpty()) return
        val lowerText = text.lowercase()
        if (Regex("^\\d+\\s+(?:new\\s+)?messages?\$").matches(lowerText) ||
            lowerText.contains("checking for new messages")) {
            return
        }

        val senderAddress = extractPhoneHint(extras, title)
        val contentId = "${sbn.packageName}:${title.lowercase().hashCode()}:${text.trim().hashCode()}"
        val prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
        val arr = try {
            JSONArray(prefs.getString(KEY_QUEUE, "[]") ?: "[]")
        } catch (_: Exception) {
            JSONArray()
        }
        for (i in 0 until arr.length()) {
            if (arr.optJSONObject(i)?.optString("external_id") == contentId) {
                return
            }
        }
        val item = JSONObject().apply {
            put("channel", channel)
            put("sender_name", title)
            put("sender_address", senderAddress)
            put("body", text)
            put("external_id", contentId)
            put("is_group", isGroup)
        }
        arr.put(item)
        // Cap the queue if the app has not been opened for a long time.
        val trimmed = if (arr.length() > MAX_QUEUE) {
            val keep = JSONArray()
            for (i in (arr.length() - MAX_QUEUE) until arr.length()) keep.put(arr.get(i))
            keep
        } else {
            arr
        }
        prefs.edit().putString(KEY_QUEUE, trimmed.toString()).apply()
        // An answer to a missed-call message continues as a conversation (booking a time, a call back).
        Dialogue.onIncoming(applicationContext, sbn, channel, title, senderAddress, text, contentId)
        // A WhatsApp voice message: remember who it is from, so its audio file can be matched to the sender.
        if (channel == "whatsapp") VoiceNotes.onPlaceholder(applicationContext, sbn, title, senderAddress, text)
    }
}
