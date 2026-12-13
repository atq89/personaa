package com.atq_89.personaa

import android.Manifest
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.provider.CallLog
import android.provider.Settings
import android.telephony.PhoneNumberUtils
import android.telephony.SmsManager
import android.telephony.TelephonyManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.util.Locale

/**
 * Replies to missed calls once per call:
 * 1. WhatsApp, sent automatically through [AutoReplyAccessibilityService];
 * 2. SMS when the caller is not on WhatsApp;
 * 3. a "tap to send" notification (message prefilled) when automation is not possible.
 * Business, toll-free (800, 900, 920 ...) and short-code numbers are never answered.
 */
object MissedCallAutoReply {
    private const val PREFS = "pa_missed_call_reply"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_MESSAGE = "message"
    private const val KEY_LAST_DATE = "last_date"
    private const val COOLDOWN_MS = 30L * 60L * 1000L
    private const val PENDING_MAX_AGE_MS = 3L * 60L * 60L * 1000L
    private const val CHANNEL_ID = "pa_missed_call_reply"
    private const val DEFAULT_MESSAGE =
        "Hi, sorry I missed your call. I will get back to you as soon as I can."

    private val COUNTRY_CODES = arrayOf("966", "971", "965", "974", "973", "968", "962", "20", "44", "1")
    private val TOLL_PREFIXES = arrayOf("800", "900", "920", "921", "888", "877", "866", "855", "844", "833")

    private val lock = Any()
    private var observer: ContentObserver? = null
    private var unlockReceiver: BroadcastReceiver? = null
    private var worker: HandlerThread? = null
    private var workerHandler: Handler? = null
    private val pending = ArrayList<PendingReply>()

    private class PendingReply(val number: String, val text: String, val createdAt: Long)

    private fun prefs(ctx: Context) =
        ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isEnabled(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_ENABLED, false)

    fun rawMessage(ctx: Context): String = prefs(ctx).getString(KEY_MESSAGE, "") ?: ""

    private fun message(ctx: Context): String {
        val m = rawMessage(ctx).trim()
        return if (m.isEmpty()) DEFAULT_MESSAGE else m
    }

    fun configure(ctx: Context, enabled: Boolean, message: String) {
        val p = prefs(ctx)
        val wasEnabled = p.getBoolean(KEY_ENABLED, false)
        val editor = p.edit().putBoolean(KEY_ENABLED, enabled).putString(KEY_MESSAGE, message.trim())
        // Never answer calls that were missed before the feature was switched on.
        if (enabled && !wasEnabled) editor.putLong(KEY_LAST_DATE, System.currentTimeMillis())
        editor.apply()
        if (enabled) ensureWatching(ctx)
    }

    fun hasCallLogPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_CALL_LOG) ==
            PackageManager.PERMISSION_GRANTED

    fun hasSmsPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.SEND_SMS) ==
            PackageManager.PERMISSION_GRANTED

    fun whatsappPackage(ctx: Context): String? {
        for (pkg in arrayOf("com.whatsapp", "com.whatsapp.w4b")) {
            try {
                ctx.packageManager.getPackageInfo(pkg, 0)
                return pkg
            } catch (_: Exception) {
            }
        }
        return null
    }

    fun isAccessibilityEnabled(ctx: Context): Boolean {
        val enabled = Settings.Secure.getString(
            ctx.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: return false
        val cn = ComponentName(ctx, AutoReplyAccessibilityService::class.java)
        return enabled.split(':').any {
            it.equals(cn.flattenToString(), true) || it.equals(cn.flattenToShortString(), true)
        }
    }

    /** True for numbers that must never get an automatic reply (toll-free, business, short codes, private). */
    fun isDoNotRespond(number: String): Boolean {
        val digits = number.filter { it.isDigit() }
        if (digits.length < 7) return true
        var d = if (digits.startsWith("00")) digits.substring(2) else digits
        for (cc in COUNTRY_CODES) {
            if (d.startsWith(cc) && d.length > cc.length + 6) {
                d = d.substring(cc.length)
                break
            }
        }
        d = d.trimStart('0')
        return TOLL_PREFIXES.any { d.startsWith(it) } && d.length in 8..10
    }

    /** International digits without "+", as wa.me expects. */
    fun toE164(ctx: Context, number: String): String {
        val raw = number.trim()
        val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
        val iso: String = listOf(tm?.simCountryIso, tm?.networkCountryIso, Locale.getDefault().country)
            .firstOrNull { !it.isNullOrBlank() } ?: "SA"
        val e164 = try {
            PhoneNumberUtils.formatNumberToE164(raw, iso.uppercase(Locale.US))
        } catch (_: Exception) {
            null
        }
        val digits = (e164 ?: raw).filter { it.isDigit() }
        return if (digits.startsWith("00")) digits.substring(2) else digits
    }

    /** Starts watching the call log. Safe to call repeatedly. */
    fun ensureWatching(ctx: Context) {
        val app = ctx.applicationContext
        synchronized(lock) {
            if (observer != null) return
            if (!isEnabled(app) || !hasCallLogPermission(app)) return
            val thread = HandlerThread("pa-missed-call")
            thread.start()
            val handler = Handler(thread.looper)
            val obs = object : ContentObserver(handler) {
                override fun onChange(selfChange: Boolean) {
                    checkCallLog(app)
                }
            }
            try {
                app.contentResolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, obs)
            } catch (_: Exception) {
                thread.quitSafely()
                return
            }
            worker = thread
            workerHandler = handler
            observer = obs
            registerUnlockReceiver(app)
        }
    }

    private fun registerUnlockReceiver(app: Context) {
        if (unlockReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                workerHandler?.postDelayed({ runPending(app) }, 2500)
            }
        }
        try {
            val filter = IntentFilter(Intent.ACTION_USER_PRESENT)
            if (Build.VERSION.SDK_INT >= 33) {
                app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                app.registerReceiver(receiver, filter)
            }
            unlockReceiver = receiver
        } catch (_: Exception) {
        }
    }

    private fun checkCallLog(ctx: Context) {
        synchronized(lock) {
            if (!isEnabled(ctx) || !hasCallLogPermission(ctx)) return
            val p = prefs(ctx)
            val last = p.getLong(KEY_LAST_DATE, System.currentTimeMillis())
            var newest = last
            try {
                val cursor = ctx.contentResolver.query(
                    CallLog.Calls.CONTENT_URI,
                    arrayOf(CallLog.Calls.NUMBER, CallLog.Calls.DATE),
                    "${CallLog.Calls.TYPE}=? AND ${CallLog.Calls.DATE}>?",
                    arrayOf(CallLog.Calls.MISSED_TYPE.toString(), last.toString()),
                    "${CallLog.Calls.DATE} ASC"
                )
                if (cursor != null) {
                    cursor.use { c ->
                        val iNum = c.getColumnIndex(CallLog.Calls.NUMBER)
                        val iDate = c.getColumnIndex(CallLog.Calls.DATE)
                        while (c.moveToNext()) {
                            val number = c.getString(iNum) ?: ""
                            val date = c.getLong(iDate)
                            if (date > newest) newest = date
                            handleMissed(ctx, number)
                        }
                    }
                }
            } catch (_: Exception) {
            }
            if (newest > last) p.edit().putLong(KEY_LAST_DATE, newest).apply()
        }
    }

    private fun handleMissed(ctx: Context, number: String) {
        if (isDoNotRespond(number)) return
        val digits = number.filter { it.isDigit() }
        val p = prefs(ctx)
        val now = System.currentTimeMillis()
        val key = "sent_" + digits.takeLast(9)
        // One reply per missed call: also skip a caller who was already answered moments ago.
        if (now - p.getLong(key, 0L) < COOLDOWN_MS) return
        p.edit().putLong(key, now).apply()
        dispatch(ctx, number, message(ctx))
        // If the caller answers on WhatsApp / SMS, Personaa continues the conversation (see Dialogue).
        Dialogue.openThread(ctx, number, Dialogue.lookupName(ctx, number))
    }

    /** Sends a message to a number the same way as the missed-call reply (WhatsApp by accessibility, SMS, or tap to send). */
    fun sendTo(ctx: Context, number: String, text: String) = dispatch(ctx, number, text)

    fun sendSmsPublic(ctx: Context, number: String, text: String): Boolean = sendSms(ctx, number, text)

    private fun dispatch(ctx: Context, number: String, text: String) {
        if (AutoReplyAccessibilityService.instance == null) {
            notifyTapToSend(ctx, number, text, false)
            return
        }
        val km = ctx.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (km != null && km.isKeyguardLocked) {
            // WhatsApp cannot be driven while the phone is locked: send right after unlock.
            pending.add(PendingReply(number, text, System.currentTimeMillis()))
            return
        }
        runViaAccessibility(ctx, number, text)
    }

    private fun runPending(ctx: Context) {
        val items = ArrayList<PendingReply>()
        synchronized(lock) {
            val now = System.currentTimeMillis()
            for (r in pending) if (now - r.createdAt < PENDING_MAX_AGE_MS) items.add(r)
            pending.clear()
        }
        for (r in items) runViaAccessibility(ctx, r.number, r.text)
    }

    private fun runViaAccessibility(ctx: Context, number: String, text: String) {
        val service = AutoReplyAccessibilityService.instance
        if (service == null) {
            notifyTapToSend(ctx, number, text, false)
            return
        }
        service.sendWhatsApp(number, text) { outcome ->
            when (outcome) {
                AutoReplyAccessibilityService.Outcome.SENT -> {}
                AutoReplyAccessibilityService.Outcome.NO_WHATSAPP -> {
                    // Caller has no WhatsApp: fall back to a plain SMS.
                    if (!sendSms(ctx, number, text)) notifyTapToSend(ctx, number, text, true)
                }
                AutoReplyAccessibilityService.Outcome.FAILED -> notifyTapToSend(ctx, number, text, false)
            }
        }
    }

    private fun sendSms(ctx: Context, number: String, text: String): Boolean {
        if (!hasSmsPermission(ctx)) return false
        return try {
            val mgr: SmsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                ctx.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
            mgr.sendMultipartTextMessage(number, null, mgr.divideMessage(text), null, null)
            true
        } catch (_: Exception) {
            false
        }
    }

    /** Fallback: a notification whose tap opens the chat (or SMS) with the reply ready to send. */
    private fun notifyTapToSend(ctx: Context, number: String, text: String, sms: Boolean) {
        try {
            val intent = if (sms) {
                Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:" + Uri.encode(number)))
                    .putExtra("sms_body", text)
            } else {
                Intent(Intent.ACTION_VIEW, Uri.parse("https://wa.me/" + toE164(ctx, number) + "?text=" + Uri.encode(text)))
            }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
            val id = number.hashCode() and 0x7fffffff
            val pi = PendingIntent.getActivity(ctx, id % 100000, intent, flags)
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Missed call replies", NotificationManager.IMPORTANCE_DEFAULT)
                )
            }
            val note = NotificationCompat.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.sym_call_missed)
                .setContentTitle("Missed call from $number")
                .setContentText(if (sms) "Tap to send your SMS reply" else "Tap to send your WhatsApp reply")
                .setContentIntent(pi)
                .setAutoCancel(true)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .build()
            NotificationManagerCompat.from(ctx).notify(id % 100000, note)
        } catch (_: Exception) {
        }
    }
}
