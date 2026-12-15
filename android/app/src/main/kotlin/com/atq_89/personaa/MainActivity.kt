package com.atq_89.personaa

import android.app.Activity
import android.app.role.RoleManager
import android.content.Intent
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import android.speech.RecognizerIntent
import android.speech.tts.TextToSpeech
import android.telephony.SmsManager
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

class MainActivity : FlutterFragmentActivity(), TextToSpeech.OnInitListener {
    private val notifChannelName = "personal_assistant/notifications"
    private val voiceChannelName = "personal_assistant/voice"
    private val speechChannelName = "personal_assistant/speech"
    private val reqSpeechCode = 9402
    private val reqScreeningRoleCode = 9403
    private val reqVoiceFolderCode = 9404
    private var pendingRoleResult: MethodChannel.Result? = null

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var mediaPlayer: MediaPlayer? = null
    private var pendingTtsText: String? = null
    private var pendingSpeechResult: MethodChannel.Result? = null
    private var pcRecording = false
    private var pendingFolderResult: MethodChannel.Result? = null

    override fun onInit(status: Int) {
        ttsReady = status == TextToSpeech.SUCCESS
        if (ttsReady) {
            pendingTtsText?.let { text ->
                pendingTtsText = null
                speakWithTts(text)
            }
        }
    }

    private fun ensureTts() {
        if (tts == null) {
            tts = TextToSpeech(this, this)
        }
    }

    private fun stopPlayback() {
        tts?.stop()
        try {
            mediaPlayer?.stop()
        } catch (_: Exception) {
        }
        try {
            mediaPlayer?.release()
        } catch (_: Exception) {
        }
        mediaPlayer = null
    }

    private fun speakWithTts(text: String) {
        ensureTts()
        if (!ttsReady) {
            pendingTtsText = text
            return
        }
        val hasArabic = Regex("[\u0600-\u06FF]").containsMatchIn(text)
        tts?.language = if (hasArabic) Locale("ar") else Locale.US
        tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "personaa_tts")
    }

    /** Returns false (instead of crashing the app) when the audio cannot be played. */
    private fun playAudioFile(path: String): Boolean {
        stopPlayback()
        val file = File(path)
        if (!file.exists()) return false
        val player = MediaPlayer()
        mediaPlayer = player
        return try {
            player.setDataSource(path)
            player.setOnCompletionListener { mp ->
                try {
                    mp.release()
                } catch (_: Exception) {
                }
                if (mediaPlayer === mp) mediaPlayer = null
                file.delete()
            }
            player.setOnErrorListener { mp, _, _ ->
                try {
                    mp.release()
                } catch (_: Exception) {
                }
                if (mediaPlayer === mp) mediaPlayer = null
                file.delete()
                true
            }
            player.prepare()
            player.start()
            true
        } catch (_: Exception) {
            try {
                player.release()
            } catch (_: Exception) {
            }
            if (mediaPlayer === player) mediaPlayer = null
            file.delete()
            false
        }
    }

    /** Opens Google's code scanner and returns the QR text ("" if cancelled). */
    private fun scanQrCode(result: MethodChannel.Result) {
        try {
            val options = GmsBarcodeScannerOptions.Builder()
                .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
                .build()
            GmsBarcodeScanning.getClient(this, options)
                .startScan()
                .addOnSuccessListener { barcode -> result.success(barcode.rawValue ?: "") }
                .addOnCanceledListener { result.success("") }
                .addOnFailureListener { e -> result.error("scan_failed", e.message ?: "Scanner unavailable", null) }
        } catch (e: Exception) {
            result.error("scan_failed", e.message ?: "Scanner unavailable", null)
        }
    }

    private fun isCallScreeningRoleHeld(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val rm = getSystemService(RoleManager::class.java) ?: return false
        return rm.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING) &&
            rm.isRoleHeld(RoleManager.ROLE_CALL_SCREENING)
    }

    private fun requestCallScreeningRole(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(false)
            return
        }
        val rm = getSystemService(RoleManager::class.java)
        if (rm == null || !rm.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING)) {
            result.success(false)
            return
        }
        if (rm.isRoleHeld(RoleManager.ROLE_CALL_SCREENING)) {
            result.success(true)
            return
        }
        if (pendingRoleResult != null) {
            result.success(false)
            return
        }
        try {
            pendingRoleResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(
                rm.createRequestRoleIntent(RoleManager.ROLE_CALL_SCREENING),
                reqScreeningRoleCode
            )
        } catch (_: Exception) {
            pendingRoleResult = null
            result.success(false)
        }
    }

    private fun isNotificationAccessEnabled(): Boolean {
        val enabled = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners"
        ) ?: return false
        return enabled.contains(packageName)
    }

    private fun openInstalledApp(appName: String): Boolean {
        val query = appName.trim().lowercase()
        if (query.isEmpty()) return false
        if (query == "settings" || query == "android settings" ||
            query == "الإعدادات" || query == "اعدادات") {
            startActivity(Intent(Settings.ACTION_SETTINGS))
            return true
        }
        val knownPackages = mapOf(
            "whatsapp" to "com.whatsapp",
            "واتساب" to "com.whatsapp",
            "واتس اب" to "com.whatsapp",
            "whatsapp business" to "com.whatsapp.w4b",
            "gmail" to "com.google.android.gm",
            "جيميل" to "com.google.android.gm",
            "outlook" to "com.microsoft.office.outlook",
            "اوتلوك" to "com.microsoft.office.outlook",
            "telegram" to "org.telegram.messenger",
            "تليجرام" to "org.telegram.messenger",
            "تيليجرام" to "org.telegram.messenger",
            "teams" to "com.microsoft.teams",
            "تيمز" to "com.microsoft.teams",
            "messages" to "com.google.android.apps.messaging",
            "الرسائل" to "com.google.android.apps.messaging",
            "youtube" to "com.google.android.youtube",
            "يوتيوب" to "com.google.android.youtube",
            "maps" to "com.google.android.apps.maps",
            "الخرائط" to "com.google.android.apps.maps",
            "خرائط" to "com.google.android.apps.maps",
            "chrome" to "com.android.chrome",
            "كروم" to "com.android.chrome",
            "calendar" to "com.google.android.calendar",
            "التقويم" to "com.google.android.calendar"
        )
        knownPackages[query]?.let { pkg ->
            packageManager.getLaunchIntentForPackage(pkg)?.let { intent ->
                startActivity(intent)
                return true
            }
        }
        val launcherIntent = Intent(Intent.ACTION_MAIN, null).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        val apps = packageManager.queryIntentActivities(launcherIntent, 0)
        for (info in apps) {
            val label = info.loadLabel(packageManager).toString().lowercase()
            if (label == query || label.contains(query)) {
                packageManager.getLaunchIntentForPackage(info.activityInfo.packageName)?.let { intent ->
                    startActivity(intent)
                    return true
                }
            }
        }
        return false
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == reqScreeningRoleCode) {
            val res = pendingRoleResult
            pendingRoleResult = null
            res?.success(isCallScreeningRoleHeld())
            return
        }
        if (requestCode == reqVoiceFolderCode) {
            val res = pendingFolderResult
            pendingFolderResult = null
            val uri = data?.data
            if (resultCode == Activity.RESULT_OK && uri != null) {
                VoiceNotes.saveTree(this, uri)
                res?.success(true)
            } else {
                res?.success(false)
            }
            return
        }
        if (requestCode == reqSpeechCode) {
            WakeWordService.pauseListening(false)
            val res = pendingSpeechResult
            pendingSpeechResult = null
            if (res != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    res.success(matches?.firstOrNull() ?: "")
                } else {
                    res.success("")
                }
            }
        }
    }

    // ---- Files shared INTO the app from other apps (WhatsApp, Gmail, Files ...): copied to the cache, collected by Dart ----
    private val sharedFiles = ArrayList<Map<String, String>>()
    private var sharedBusy = 0
    private var lastSharedIntent: Intent? = null

    @Suppress("DEPRECATION")
    private fun collectSharedFiles(intent: Intent?) {
        if (intent == null || intent === lastSharedIntent) return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        lastSharedIntent = intent
        val uris = ArrayList<Uri>()
        try {
            if (action == Intent.ACTION_SEND) {
                val one = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
                if (one != null) uris.add(one)
            } else {
                val many = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                }
                if (many != null) uris.addAll(many)
            }
        } catch (_: Exception) {
            return
        }
        if (uris.isEmpty()) return
        synchronized(sharedFiles) { sharedBusy += uris.size }
        Thread {
            for (uri in uris) {
                try {
                    var name = "shared_file"
                    contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val n = c.getString(0)
                            if (!n.isNullOrBlank()) name = n
                        }
                    }
                    val safe = File(name).name.ifBlank { "shared_file" }
                    val dir = File(cacheDir, "shared")
                    dir.mkdirs()
                    val out = File(dir, "${System.nanoTime()}_$safe")
                    contentResolver.openInputStream(uri)?.use { input ->
                        out.outputStream().use { input.copyTo(it) }
                    }
                    if (out.length() > 0) {
                        synchronized(sharedFiles) { sharedFiles.add(mapOf("path" to out.absolutePath, "name" to safe)) }
                    }
                } catch (_: Exception) {
                } finally {
                    synchronized(sharedFiles) { sharedBusy -= 1 }
                }
            }
        }.start()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        collectSharedFiles(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        collectSharedFiles(intent)
        ensureTts()
        MissedCallAutoReply.ensureWatching(this)
        VoiceAlarms.rearm(this)
        if (WakeWord.enabled(this) && !WakeWordService.isRunning()) WakeWord.start(this)
        BackgroundChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        BackgroundService.start(this)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, notifChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "drainCapturedNotifications" -> {
                        result.success(AssistantNotificationListener.drainQueue(this))
                    }
                    "getSharedFiles" -> {
                        val files = ArrayList<Map<String, String>>()
                        var busy = 0
                        synchronized(sharedFiles) {
                            files.addAll(sharedFiles)
                            sharedFiles.clear()
                            busy = sharedBusy
                        }
                        result.success(mapOf("files" to files, "busy" to (busy > 0)))
                    }
                    "drainCapturedCalls" -> {
                        result.success(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                AssistantCallScreeningService.drainQueue(this)
                            } else {
                                "[]"
                            }
                        )
                    }
                    "isNotificationAccessEnabled" -> {
                        result.success(isNotificationAccessEnabled())
                    }
                    "openNotificationAccessSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openAppDetailsSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.fromParts("package", packageName, null)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "scanQrCode" -> {
                        scanQrCode(result)
                    }
                    "isCallScreeningRoleHeld" -> {
                        result.success(isCallScreeningRoleHeld())
                    }
                    "requestCallScreeningRole" -> {
                        requestCallScreeningRole(result)
                    }
                    "scheduleVoiceAlarm" -> {
                        val status = VoiceAlarms.schedule(
                            this,
                            call.argument<Int>("id") ?: 0,
                            (call.argument<Number>("atMillis") ?: 0).toLong(),
                            call.argument<String>("title") ?: "",
                            call.argument<String>("body") ?: "",
                            call.argument<String>("spoken") ?: "",
                            call.argument<Boolean>("daily") ?: false
                        )
                        result.success(status)
                    }
                    "cancelVoiceAlarm" -> {
                        VoiceAlarms.cancel(this, call.argument<Int>("id") ?: 0)
                        result.success(true)
                    }
                    "voiceAlarmState" -> {
                        result.success(VoiceAlarms.state(this, call.argument<Int>("id") ?: 0))
                    }
                    "setVoiceAlarmConfig" -> {
                        VoiceAlarms.setConfig(
                            this,
                            call.argument<Boolean>("voice") ?: true,
                            call.argument<Boolean>("quiet") ?: true,
                            call.argument<String>("sleepStart") ?: "23:00",
                            call.argument<String>("sleepEnd") ?: "07:00"
                        )
                        result.success(true)
                    }
                    "getVoiceAlarmStatus" -> {
                        val pm = getSystemService(android.content.Context.POWER_SERVICE) as android.os.PowerManager
                        result.success(
                            mapOf(
                                "exactAllowed" to VoiceAlarms.canScheduleExact(this),
                                "ignoringBattery" to pm.isIgnoringBatteryOptimizations(packageName)
                            )
                        )
                    }
                    "openExactAlarmSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= 31) {
                                startActivity(
                                    Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName"))
                                )
                            } else {
                                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                            }
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openBatterySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "requestIgnoreBattery" -> {
                        // Asks Android to let Personaa run unrestricted in the background; falls back to the full list.
                        try {
                            startActivity(
                                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "dataSaverStatus" -> {
                        // "off" = Data Saver is off, "allowed" = Data Saver is on but Personaa may use data, "restricted" = blocked.
                        val st = try {
                            val cm = getSystemService(CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
                            when (cm.restrictBackgroundStatus) {
                                android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED -> "restricted"
                                android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED -> "allowed"
                                else -> "off"
                            }
                        } catch (_: Throwable) { "off" }
                        result.success(st)
                    }
                    "openDataSaverException" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS, Uri.parse("package:$packageName"))
                            )
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "wakeSetConfig" -> {
                        @Suppress("UNCHECKED_CAST")
                        val m = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        WakeWord.setConfig(this, m)
                        result.success(true)
                    }
                    "wakeStart" -> {
                        if (!WakeWord.hasMic(this)) {
                            result.success(false)
                        } else {
                            WakeWord.setConfig(this, mapOf("enabled" to true, "wake_note" to ""))
                            result.success(WakeWord.start(this))
                        }
                    }
                    "callRecInfo" -> {
                        result.success(
                            mapOf(
                                "manufacturer" to (Build.MANUFACTURER ?: ""),
                                "sdk" to Build.VERSION.SDK_INT,
                                "access" to CallRecordings.hasAccess(this),
                                "recording" to ConversationRecorderService.recording,
                                "recSeconds" to (if (ConversationRecorderService.recording) (System.currentTimeMillis() - ConversationRecorderService.startedAt) / 1000 else 0L)
                            )
                        )
                    }
                    "callRecScan" -> {
                        val since = (call.argument<Number>("sinceSec") ?: 0).toLong()
                        val lim = (call.argument<Number>("limit") ?: 20).toInt()
                        result.success(CallRecordings.scan(this, since, lim))
                    }
                    "callRecRead" -> {
                        val id = (call.argument<Number>("id") ?: 0).toLong()
                        Thread {
                            val b = CallRecordings.read(this, id)
                            runOnUiThread { result.success(b) }
                        }.start()
                    }
                    "voiceNoteInfo" -> result.success(
                        mapOf("access" to CallRecordings.hasAccess(this), "folder" to VoiceNotes.hasTree(this), "status" to VoiceNotes.status(this))
                    )
                    "voiceNoteScan" -> {
                        val since = (call.argument<Number>("sinceSec") ?: 0).toLong()
                        val lim = (call.argument<Number>("limit") ?: 10).toInt()
                        Thread {
                            val l = VoiceNotes.scan(this, since, lim)
                            runOnUiThread { result.success(l) }
                        }.start()
                    }
                    "voiceNoteRead" -> {
                        val ref = call.argument<String>("ref") ?: ""
                        Thread {
                            val b = VoiceNotes.read(this, ref)
                            runOnUiThread { result.success(b) }
                        }.start()
                    }
                    "voiceNotePickFolder" -> {
                        if (pendingFolderResult != null) {
                            result.success(false)
                        } else {
                            try {
                                pendingFolderResult = result
                                @Suppress("DEPRECATION")
                                startActivityForResult(VoiceNotes.pickFolderIntent(), reqVoiceFolderCode)
                            } catch (_: Exception) {
                                pendingFolderResult = null
                                result.success(false)
                            }
                        }
                    }
                    "openPhoneApp" -> result.success(CallRecordings.openPhoneApp(this))
                    "convRecStart" -> result.success(WakeWord.hasMic(this) && ConversationRecorderService.start(this))
                    "convRecStop" -> {
                        Thread {
                            val r = ConversationRecorderService.stop(this)
                            runOnUiThread {
                                result.success(if (r == null) null else mapOf("path" to r.first, "seconds" to r.second))
                            }
                        }.start()
                    }
                    "netMetered" -> {
                        val metered = try {
                            (getSystemService(CONNECTIVITY_SERVICE) as android.net.ConnectivityManager).isActiveNetworkMetered
                        } catch (_: Throwable) { false }
                        result.success(metered)
                    }
                    "wakeStop" -> {
                        WakeWord.setConfig(this, mapOf("enabled" to false))
                        WakeWord.stop(this)
                        result.success(true)
                    }
                    "wakeStatus" -> {
                        val p = WakeWord.prefs(this)
                        result.success(
                            mapOf(
                                "enabled" to WakeWord.enabled(this),
                                "running" to WakeWordService.isRunning(),
                                "mic" to WakeWord.hasMic(this),
                                "note" to (p.getString("wake_note", "") ?: ""),
                                "level" to WakeWordService.micLevel,
                                "lastWakeAt" to WakeWordService.lastWakeAt,
                                "wakeCount" to WakeWordService.wakeCount,
                                "hasProfile" to !(p.getString("eagle_profile", "") ?: "").isEmpty(),
                                "hasPpn" to !(p.getString("ppn_path", "") ?: "").isEmpty(),
                                "enrollState" to WakeWord.enrollState,
                                "enrollPercent" to WakeWord.enrollPercent,
                                "enrollMessage" to WakeWord.enrollMessage
                            )
                        )
                    }
                    "wakeEnrollStart" -> {
                        WakeWord.enrollEagle(this)
                        result.success(true)
                    }
                    "wakeEnrollClear" -> {
                        WakeWord.clearEnrollment(this)
                        result.success(true)
                    }
                    "wakeSavePpn" -> {
                        try {
                            val bytes = call.argument<ByteArray>("bytes")
                            if (bytes == null || bytes.isEmpty()) {
                                result.success(false)
                            } else {
                                val f = java.io.File(filesDir, "wake_keyword.ppn")
                                f.writeBytes(bytes)
                                WakeWord.setConfig(this, mapOf("ppn_path" to f.absolutePath))
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "getAutoReplyConfig" -> {
                        result.success(
                            mapOf(
                                "enabled" to MissedCallAutoReply.isEnabled(this),
                                "message" to MissedCallAutoReply.rawMessage(this),
                                "accessibilityEnabled" to MissedCallAutoReply.isAccessibilityEnabled(this),
                                "callLogGranted" to MissedCallAutoReply.hasCallLogPermission(this),
                                "smsGranted" to MissedCallAutoReply.hasSmsPermission(this),
                                "whatsappInstalled" to (MissedCallAutoReply.whatsappPackage(this) != null)
                            )
                        )
                    }
                    "dialogueSetConfig" -> {
                        @Suppress("UNCHECKED_CAST")
                        val m = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        Dialogue.configure(this, (m["base_url"] ?: "").toString(), (m["token"] ?: "").toString(), (m["mode"] ?: "auto").toString())
                        result.success(true)
                    }
                    "setAutoReplyConfig" -> {
                        MissedCallAutoReply.configure(
                            this,
                            call.argument<Boolean>("enabled") ?: false,
                            call.argument<String>("message") ?: ""
                        )
                        result.success(true)
                    }
                    "openAccessibilitySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openApp" -> {
                        val name = call.argument<String>("name") ?: ""
                        result.success(
                            try {
                                openInstalledApp(name)
                            } catch (_: Exception) {
                                false
                            }
                        )
                    }
                    "sendSms" -> {
                        val phone = call.argument<String>("phone") ?: ""
                        val body = call.argument<String>("body") ?: ""
                        if (phone.isBlank() || body.isBlank()) {
                            result.success(false)
                        } else {
                            try {
                                val mgr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                    getSystemService(SmsManager::class.java)
                                } else {
                                    @Suppress("DEPRECATION")
                                    SmsManager.getDefault()
                                }
                                val parts = mgr.divideMessage(body)
                                mgr.sendMultipartTextMessage(phone, null, parts, null, null)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, voiceChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "speakText" -> {
                        val text = call.argument<String>("text") ?: ""
                        stopPlayback()
                        if (text.isNotBlank()) speakWithTts(text)
                        result.success(true)
                    }
                    "playFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(path.isNotBlank() && playAudioFile(path))
                    }
                    "stop" -> {
                        stopPlayback()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, speechChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listenOnce" -> {
                        if (pendingSpeechResult != null) {
                            result.success("")
                            return@setMethodCallHandler
                        }
                        stopPlayback()
                        val lang = call.argument<String>("language")?.trim() ?: ""
                        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                            putExtra(
                                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                            )
                            if (lang.isNotEmpty()) {
                                putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
                            }
                            putExtra(
                                RecognizerIntent.EXTRA_PROMPT,
                                call.argument<String>("prompt") ?: "Speak to Personaa..."
                            )
                        }
                        try {
                            pendingSpeechResult = result
                            WakeWordService.pauseListening(true)
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqSpeechCode)
                        } catch (_: Exception) {
                            pendingSpeechResult = null
                            WakeWordService.pauseListening(false)
                            result.success("")
                        }
                    }
                    "recordWav" -> {
                        // Records one spoken command for the PC's Whisper engine. "" = nobody spoke, "!error" = could not record.
                        if (pendingSpeechResult != null || pcRecording) {
                            result.success("")
                            return@setMethodCallHandler
                        }
                        stopPlayback()
                        pcRecording = true
                        WakeWordService.pauseListening(true)
                        val maxMs = (call.argument<Int>("maxSeconds") ?: 25) * 1000
                        val silenceMs = call.argument<Int>("silenceMs") ?: 1600
                        Thread {
                            val path = try { PcRecorder.record(cacheDir, maxMs, silenceMs) } catch (_: Throwable) { null }
                            runOnUiThread {
                                pcRecording = false
                                WakeWordService.pauseListening(false)
                                result.success(path ?: "!error")
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onStart() {
        super.onStart()
        if (WakeWord.enabled(this) && !WakeWordService.isRunning()) WakeWord.start(this)
    }

    override fun onStop() {
        super.onStop()
        // "Only while the app is open" mode: the listener follows the screen.
        if (WakeWord.enabled(this) && WakeWord.mode(this) == "app") WakeWord.stop(this)
    }

    override fun onDestroy() {
        stopPlayback()
        tts?.shutdown()
        tts = null
        super.onDestroy()
    }
}
