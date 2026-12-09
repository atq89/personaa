package com.atq_89.personaa

import android.content.Intent
import android.media.MediaPlayer
import android.net.Uri
import android.provider.Settings
import android.speech.tts.TextToSpeech
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

class MainActivity : FlutterFragmentActivity(), TextToSpeech.OnInitListener {
    private val notifChannelName = "personal_assistant/notifications"
    private val voiceChannelName = "personal_assistant/voice"

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var mediaPlayer: MediaPlayer? = null
    private var pendingTtsText: String? = null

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

    private fun playAudioFile(path: String) {
        stopPlayback()
        val file = File(path)
        if (!file.exists()) return
        val player = MediaPlayer()
        mediaPlayer = player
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
            true
        }
        player.prepare()
        player.start()
    }

    private fun isNotificationAccessEnabled(): Boolean {
        val enabled = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners"
        ) ?: return false
        return enabled.contains(packageName)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureTts()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, notifChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "drainCapturedNotifications" -> {
                        result.success(AssistantNotificationListener.drainQueue(this))
                    }
                    "isNotificationAccessEnabled" -> {
                        result.success(isNotificationAccessEnabled())
                    }
                    "openNotificationAccessSettings" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(true)
                    }
                    "openAppDetailsSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                        }
                        startActivity(intent)
                        result.success(true)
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
                        if (path.isNotBlank()) playAudioFile(path)
                        result.success(true)
                    }
                    "stop" -> {
                        stopPlayback()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopPlayback()
        tts?.shutdown()
        tts = null
        super.onDestroy()
    }
}
