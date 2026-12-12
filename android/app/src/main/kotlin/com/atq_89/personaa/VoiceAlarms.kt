package com.atq_89.personaa

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Reminders and appointment alerts that speak even when the phone is locked.
 *
 * The app's own timers stop when Android suspends the app with the screen off, so these are
 * handed to AlarmManager. When one fires, [VoiceAlarmReceiver] posts the notification and reads
 * it aloud with the phone's text-to-speech voice (no app process or screen needed).
 */
object VoiceAlarms {
    const val ACTION_FIRE = "com.atq_89.personaa.VOICE_ALARM"
    private const val PREFS = "pa_voice_alarms"
    private const val KEY_LIST = "list"
    private const val KEY_VOICE = "voice"
    private const val KEY_QUIET = "quiet"
    private const val KEY_SLEEP_START = "sleep_start"
    private const val KEY_SLEEP_END = "sleep_end"
    private const val CHANNEL = "pa_voice_reminders"
    private const val SPEAK_MAX_MS = 9000L
    private val lock = Any()

    private fun prefs(ctx: Context) = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun load(ctx: Context): JSONArray =
        try { JSONArray(prefs(ctx).getString(KEY_LIST, "[]")) } catch (_: Exception) { JSONArray() }

    private fun save(ctx: Context, arr: JSONArray) {
        prefs(ctx).edit().putString(KEY_LIST, arr.toString()).apply()
    }

    private fun find(arr: JSONArray, id: Int): JSONObject? {
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            if (o.optInt("id") == id) return o
        }
        return null
    }

    private fun remove(arr: JSONArray, id: Int): JSONArray {
        val out = JSONArray()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            if (o.optInt("id") != id) out.put(o)
        }
        return out
    }

    fun setConfig(ctx: Context, voice: Boolean, quiet: Boolean, sleepStart: String, sleepEnd: String) {
        prefs(ctx).edit().putBoolean(KEY_VOICE, voice).putBoolean(KEY_QUIET, quiet)
            .putString(KEY_SLEEP_START, sleepStart).putString(KEY_SLEEP_END, sleepEnd).apply()
    }

    private fun minutesOfDay(hhmm: String): Int {
        val p = hhmm.split(":")
        val h = p.getOrNull(0)?.trim()?.toIntOrNull() ?: return -1
        val m = p.getOrNull(1)?.trim()?.toIntOrNull() ?: 0
        return h * 60 + m
    }

    private fun mayTalkNow(ctx: Context): Boolean {
        val p = prefs(ctx)
        if (!p.getBoolean(KEY_VOICE, true)) return false
        if (!p.getBoolean(KEY_QUIET, true)) return true
        val s = minutesOfDay(p.getString(KEY_SLEEP_START, "23:00") ?: "23:00")
        val e = minutesOfDay(p.getString(KEY_SLEEP_END, "07:00") ?: "07:00")
        if (s < 0 || e < 0 || s == e) return true
        val c = Calendar.getInstance()
        val now = c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE)
        val asleep = if (s < e) now in s until e else (now >= s || now < e)
        return !asleep
    }

    fun canScheduleExact(ctx: Context): Boolean {
        if (Build.VERSION.SDK_INT < 31) return true
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return am.canScheduleExactAlarms()
    }

    private fun nextDaily(at: Long, now: Long): Long {
        if (at > now) return at
        val c = Calendar.getInstance()
        c.timeInMillis = at
        while (c.timeInMillis <= now) c.add(Calendar.DAY_OF_YEAR, 1)
        return c.timeInMillis
    }

    private fun pendingIntent(ctx: Context, id: Int): PendingIntent {
        val intent = Intent(ctx, VoiceAlarmReceiver::class.java).setAction(ACTION_FIRE).putExtra("id", id)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getBroadcast(ctx, id, intent, flags)
    }

    private fun arm(ctx: Context, id: Int, at: Long) {
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val pi = pendingIntent(ctx, id)
        try {
            if (canScheduleExact(ctx)) {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
            } else {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
            }
        } catch (_: SecurityException) {
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
        }
    }

    /** 1 = armed, 2 = this alert already fired (do not repeat it), 0 = could not be scheduled. */
    fun schedule(ctx: Context, id: Int, atMillis: Long, title: String, body: String, spoken: String, daily: Boolean): Int {
        val now = System.currentTimeMillis()
        synchronized(lock) {
            val fired = prefs(ctx).getLong("fired_$id", 0L)
            var at = atMillis
            if (daily) {
                at = nextDaily(at, now)
            } else if (at < now + 3000) {
                return if (fired > 0 && now - fired < 30 * 60 * 1000L) 2 else 0
            }
            val rec = JSONObject().put("id", id).put("at", at).put("title", title)
                .put("body", body).put("spoken", spoken).put("daily", daily)
            save(ctx, remove(load(ctx), id).put(rec))
            arm(ctx, id, at)
            return 1
        }
    }

    fun cancel(ctx: Context, id: Int) {
        synchronized(lock) {
            save(ctx, remove(load(ctx), id))
            val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            am.cancel(pendingIntent(ctx, id))
        }
    }

    /** armed? when is it due? and how long ago did it last fire? */
    fun state(ctx: Context, id: Int): Map<String, Any> {
        synchronized(lock) {
            val rec = find(load(ctx), id)
            val fired = prefs(ctx).getLong("fired_$id", 0L)
            return mapOf(
                "armed" to (rec != null),
                "at" to (rec?.optLong("at") ?: 0L),
                "firedAgoMs" to (if (fired > 0) System.currentTimeMillis() - fired else -1L)
            )
        }
    }

    /** Re-creates every alarm after a reboot, app update or clock/timezone change. */
    fun rearm(ctx: Context) {
        synchronized(lock) {
            val now = System.currentTimeMillis()
            val out = JSONArray()
            val arr = load(ctx)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val daily = o.optBoolean("daily")
                var at = o.optLong("at")
                if (daily) {
                    at = nextDaily(at, now)
                    o.put("at", at)
                } else if (at < now) {
                    continue
                }
                out.put(o)
                arm(ctx, o.optInt("id"), at)
            }
            save(ctx, out)
        }
    }

    /** Called by the receiver when an alarm goes off. Runs on a worker thread. */
    fun fire(ctx: Context, id: Int) {
        val rec: JSONObject
        synchronized(lock) {
            val arr = load(ctx)
            rec = find(arr, id) ?: return
            prefs(ctx).edit().putLong("fired_$id", System.currentTimeMillis()).apply()
            if (rec.optBoolean("daily")) {
                val next = nextDaily(rec.optLong("at") + 1000, System.currentTimeMillis())
                rec.put("at", next)
                save(ctx, arr)
                arm(ctx, id, next)
            } else {
                save(ctx, remove(arr, id))
            }
        }
        val title = rec.optString("title")
        val body = rec.optString("body")
        notify(ctx, id, title, body)
        val spoken = rec.optString("spoken").ifBlank { "$title. $body" }
        if (mayTalkNow(ctx)) speak(ctx, spoken.take(220))
    }

    private fun notify(ctx: Context, id: Int, title: String, body: String) {
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL, "Voice reminders", NotificationManager.IMPORTANCE_HIGH)
                )
            }
            val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = if (open != null) PendingIntent.getActivity(ctx, id, open, flags) else null
            val n = NotificationCompat.Builder(ctx, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_popup_reminder)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .apply { if (pi != null) setContentIntent(pi) }
                .build()
            NotificationManagerCompat.from(ctx).notify(id, n)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun isArabic(s: String): Boolean {
        var ar = 0
        var letters = 0
        for (c in s) if (c.isLetter()) { letters++; if (c in '؀'..'ۿ') ar++ }
        return letters > 0 && ar * 10 >= letters * 3
    }

    private fun speak(ctx: Context, text: String) {
        var tts: TextToSpeech? = null
        try {
            val ready = CountDownLatch(1)
            var ok = false
            tts = TextToSpeech(ctx.applicationContext) { status ->
                ok = status == TextToSpeech.SUCCESS
                ready.countDown()
            }
            if (!ready.await(4, TimeUnit.SECONDS) || !ok) return
            val engine = tts ?: return
            val locale = if (isArabic(text)) Locale("ar") else if (Locale.getDefault().language == "en") Locale.getDefault() else Locale.US
            engine.language = locale
            // The alarm stream is audible with the phone locked and ignores a muted media volume.
            engine.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            val finished = CountDownLatch(1)
            engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {}
                override fun onDone(utteranceId: String?) { finished.countDown() }
                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) { finished.countDown() }
            })
            engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "pa-voice-alarm")
            finished.await(SPEAK_MAX_MS, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
        } finally {
            try { tts?.stop() } catch (_: Exception) {}
            try { tts?.shutdown() } catch (_: Exception) {}
        }
    }
}
