package com.atq_89.personaa

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Settings screen controls for the background service: on/off, status and the battery-optimization exemption. */
object BackgroundChannel {
    fun register(messenger: BinaryMessenger, activity: Activity) {
        MethodChannel(messenger, "personal_assistant/background").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(
                    mapOf(
                        "enabled" to BackgroundService.enabled(activity),
                        "running" to BackgroundService.running,
                        "batteryExempt" to batteryExempt(activity),
                    )
                )
                "setEnabled" -> {
                    BackgroundService.setEnabled(activity, call.argument<Boolean>("on") == true)
                    result.success(true)
                }
                "requestBatteryExemption" -> {
                    result.success(requestExemption(activity))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun batteryExempt(a: Activity): Boolean = try {
        if (Build.VERSION.SDK_INT >= 23) (a.getSystemService(android.content.Context.POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(a.packageName) else true
    } catch (_: Throwable) { false }

    private fun requestExemption(a: Activity): Boolean {
        return try {
            a.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:" + a.packageName)))
            true
        } catch (_: Throwable) {
            try {
                a.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                true
            } catch (_: Throwable) {
                false
            }
        }
    }
}
