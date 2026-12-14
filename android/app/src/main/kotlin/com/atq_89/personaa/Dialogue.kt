package com.atq_89.personaa

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.ContactsContract
import android.service.notification.StatusBarNotification
import android.net.Uri
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * A short conversation with a caller after the missed-call message.
 *
 * When Personaa sends the missed-call reply it opens a "thread" for that number (24 h). If the person answers on WhatsApp
 * or SMS, the answer is sent to the PC server (/dialogue/message), which understands it (appointment request, choice of
 * a time, "call me back"), books or notes it, and returns the reply to send. The reply goes out through the chat
 * notification's own reply button, so it also works while the phone is locked.
 * Modes: "auto" (answers and books by itself), "ask" (only prepares the reply for the owner), "off".
 */
object Dialogue {
    private const val PREFS = "pa_dialogue"
    private const val TTL_MS = 24L * 60L * 60L * 1000L
    private const val CHANNEL_ID = "pa_dialogue"
    private val ENGINES = setOf("whatsapp", "sms")

    private fun prefs(ctx: Context) = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun configure(ctx: Context, baseUrl: String, token: String, mode: String) {
        prefs(ctx).edit()
            .putString("base_url", baseUrl.trim().trimEnd('/'))
            .putString("token", token)
            .putString("mode", if (mode in setOf("auto", "ask", "off")) mode else "auto")
            .apply()
    }

    fun mode(ctx: Context): String = prefs(ctx).getString("mode", "auto") ?: "auto"

    private fun digits(s: String) = s.filter { it.isDigit() }
    private fun key(number: String): String = digits(number).takeLast(9)

    // ------------------------------------------------------------------ threads

    private fun readThreads(ctx: Context): JSONObject =
        try { JSONObject(prefs(ctx).getString("threads", "{}") ?: "{}") } catch (_: Exception) { JSONObject() }

    /** Called when the missed-call reply is sent: answers from this person are now part of a conversation. */
    fun openThread(ctx: Context, number: String, name: String) {
        if (mode(ctx) == "off" || key(number).length < 7) return
        val t = readThreads(ctx)
        val now = System.currentTimeMillis()
        for (k in t.keys().asSequence().toList()) if (now - (t.optJSONObject(k)?.optLong("openedAt") ?: 0L) > TTL_MS) t.remove(k)
        t.put(key(number), JSONObject().put("number", number).put("name", name).put("openedAt", now))
        prefs(ctx).edit().putString("threads", t.toString()).apply()
    }

    private class Thread0(val number: String, val name: String)

    private fun findThread(ctx: Context, title: String, addrHint: String): Thread0? {
        val t = readThreads(ctx)
        val now = System.currentTimeMillis()
        val tDigits = digits(title)
        val aDigits = digits(addrHint)
        for (k in t.keys()) {
            val o = t.optJSONObject(k) ?: continue
            if (now - o.optLong("openedAt") > TTL_MS) continue
            val number = o.optString("number")
            val name = o.optString("name")
            val nk = key(number)
            if (nk.length >= 7 && ((tDigits.length >= 7 && tDigits.endsWith(nk)) || (aDigits.length >= 7 && aDigits.endsWith(nk)))) {
                return Thread0(number, name)
            }
            if (name.isNotBlank() && name.equals(title.trim(), ignoreCase = true)) return Thread0(number, name)
        }
        return null
    }

    /** Display name of a saved contact, or "" (needs the contacts permission). */
    fun lookupName(ctx: Context, number: String): String {
        return try {
            val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number))
            ctx.contentResolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) ?: "" else ""
            } ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    // ------------------------------------------------------------------ incoming message

    private fun handled(ctx: Context, id: String): Boolean {
        val arr = try { JSONArray(prefs(ctx).getString("handled", "[]") ?: "[]") } catch (_: Exception) { JSONArray() }
        for (i in 0 until arr.length()) if (arr.optString(i) == id) return true
        arr.put(id)
        val keep = JSONArray()
        for (i in maxOf(0, arr.length() - 60) until arr.length()) keep.put(arr.get(i))
        prefs(ctx).edit().putString("handled", keep.toString()).apply()
        return false
    }

    /** Called by the notification listener for every chat message. Does nothing unless it belongs to an open thread. */
    fun onIncoming(ctx: Context, sbn: StatusBarNotification, channel: String, title: String, addrHint: String, text: String, externalId: String) {
        if (channel !in ENGINES) return
        if (VoiceNotes.isPlaceholder(text)) return // "🎤 Voice message": VoiceNotes brings the real words later
        val dlgMode = mode(ctx)
        if (dlgMode == "off") return
        val base = prefs(ctx).getString("base_url", "") ?: ""
        if (base.isEmpty()) return
        val th = findThread(ctx, title, addrHint) ?: return
        if (handled(ctx, externalId)) return
        java.lang.Thread {
            try {
                val body = JSONObject()
                    .put("channel", channel)
                    .put("sender_name", title.ifBlank { th.name })
                    .put("sender_address", th.number)
                    .put("body", text)
                    .put("external_id", externalId)
                    .put("mode", dlgMode)
                val res = post(ctx, "$base/dialogue/message", body) ?: return@Thread
                val reply = res.optString("reply")
                val action = res.optString("action")
                if (reply.isNotBlank() && dlgMode == "auto") {
                    sendReply(ctx, sbn, channel, th.number, reply)
                }
                if (action != "none" && action.isNotEmpty()) notifyOwner(ctx, title.ifBlank { th.name }, action, reply, dlgMode)
            } catch (_: Exception) {
                // The normal inbox still receives the message.
            }
        }.start()
    }

    private fun post(ctx: Context, url: String, body: JSONObject): JSONObject? {
        val conn = URL(url).openConnection() as HttpURLConnection
        return try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 6000
            conn.readTimeout = 25_000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            val token = prefs(ctx).getString("token", "") ?: ""
            if (token.isNotEmpty()) conn.setRequestProperty("X-PA-Token", token)
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            if (conn.responseCode !in 200..299) null
            else JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
        } catch (_: Exception) {
            null
        } finally {
            conn.disconnect()
        }
    }

    // ------------------------------------------------------------------ sending

    private fun sendReply(ctx: Context, sbn: StatusBarNotification, channel: String, number: String, text: String) {
        if (replyViaNotification(ctx, sbn, text)) return
        if (channel == "sms" && MissedCallAutoReply.sendSmsPublic(ctx, number, text)) return
        // No reply button on that notification: use the same route as the missed-call message (accessibility / SMS / tap to send).
        MissedCallAutoReply.sendTo(ctx, number, text)
    }

    /** Types the reply into the chat notification's own reply box and sends it. */
    private fun replyViaNotification(ctx: Context, sbn: StatusBarNotification, text: String): Boolean {
        val actions = sbn.notification.actions ?: return false
        for (a in actions) {
            val inputs = a.remoteInputs ?: continue
            val ri = inputs.firstOrNull { it.allowFreeFormInput } ?: continue
            val intent = Intent()
            val bundle = Bundle()
            bundle.putCharSequence(ri.resultKey, text)
            RemoteInput.addResultsToIntent(inputs, intent, bundle)
            try {
                a.actionIntent.send(ctx, 0, intent)
                return true
            } catch (_: PendingIntent.CanceledException) {
            }
        }
        return false
    }

    /** Tells the owner what Personaa just did, so nothing happens silently. */
    private fun notifyOwner(ctx: Context, who: String, action: String, reply: String, mode: String) {
        try {
            val (title, text) = when (action) {
                "book" -> Pair("Appointment booked with $who", reply.lineSequence().firstOrNull { it.isNotBlank() } ?: "")
                "offer" -> Pair("Offered times to $who", "Waiting for their choice")
                "callback" -> Pair("$who asked you to call back", "Added to your actions")
                "handover" -> Pair("$who needs a time from you", "No suitable slot: please reply")
                "clarify" -> Pair("Asked $who to pick a time", "")
                else -> return
            }
            val note = if (mode == "ask") Pair("$who: reply ready for you", "Open Personaa to review and send") else Pair(title, text)
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, "Caller conversations", NotificationManager.IMPORTANCE_DEFAULT))
            }
            val open = PendingIntent.getActivity(
                ctx, 11, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val n = NotificationCompat.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.sym_action_chat)
                .setContentTitle(note.first)
                .setContentText(note.second)
                .setStyle(NotificationCompat.BigTextStyle().bigText(note.second))
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
            NotificationManagerCompat.from(ctx).notify(("dlg-" + who).hashCode() and 0x7fffffff, n)
        } catch (_: Exception) {
        }
    }
}
