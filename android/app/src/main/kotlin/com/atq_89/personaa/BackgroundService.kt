package com.atq_89.personaa

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * Keeps Personaa working after the app is closed (Back button or swiped away): a foreground service that runs the same
 * sync and alert checks in a headless Flutter engine (Dart entry point `backgroundMain`) and posts the notifications.
 * Only runs when the person turns "Run in background" on in Settings. While the app itself is open it stays idle
 * (the app writes a heartbeat) so nothing is processed twice.
 */
class BackgroundService : Service() {
    private var engine: FlutterEngine? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!enabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Personaa background", NotificationManager.IMPORTANCE_LOW))
        }
        val ar = Locale.getDefault().language == "ar"
        val open = PendingIntent.getActivity(
            this, 2, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n: Notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle(if (ar) "بيرسونا يعمل في الخلفية" else "Personaa is running in the background")
            .setContentText(if (ar) "يراقب الرسائل المهمة والتنبيهات" else "Watching for critical actions and alerts")
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= 34) startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            else startForeground(NOTIF_ID, n)
        } catch (_: Throwable) {
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        if (engine == null) startEngine()
        return START_STICKY
    }

    private fun startEngine() {
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)
            val e = FlutterEngine(applicationContext)
            // Only what the sync needs; every other call from Dart answers "not implemented" and the app handles that.
            MethodChannel(e.dartExecutor.binaryMessenger, "personal_assistant/notifications").setMethodCallHandler { call, result ->
                when (call.method) {
                    "drainCapturedNotifications" -> result.success(AssistantNotificationListener.drainQueue(this))
                    "drainCapturedCalls" -> result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) AssistantCallScreeningService.drainQueue(this) else "[]"
                    )
                    "netMetered" -> {
                        val metered = try {
                            (getSystemService(CONNECTIVITY_SERVICE) as android.net.ConnectivityManager).isActiveNetworkMetered
                        } catch (_: Throwable) { false }
                        result.success(metered)
                    }
                    else -> result.notImplemented()
                }
            }
            e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "backgroundMain"))
            engine = e
        } catch (_: Throwable) {
            engine = null
        }
    }

    override fun onDestroy() {
        running = false
        try {
            engine?.destroy()
        } catch (_: Throwable) {
        }
        engine = null
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "personaa_background"
        private const val NOTIF_ID = 4711
        private const val PREFS = "personaa_background"

        @Volatile
        var running = false

        fun enabled(ctx: Context): Boolean = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("enabled", false)

        fun setEnabled(ctx: Context, on: Boolean) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("enabled", on).apply()
            if (on) start(ctx) else stop(ctx)
        }

        /** Starts the service when the setting is on. Safe to call repeatedly. */
        fun start(ctx: Context) {
            if (!enabled(ctx) || running) return
            try {
                ContextCompat.startForegroundService(ctx, Intent(ctx, BackgroundService::class.java))
            } catch (_: Throwable) {
            }
        }

        fun stop(ctx: Context) {
            try {
                ctx.stopService(Intent(ctx, BackgroundService::class.java))
            } catch (_: Throwable) {
            }
        }
    }
}
