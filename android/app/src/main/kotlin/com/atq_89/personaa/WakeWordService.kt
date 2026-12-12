package com.atq_89.personaa

import android.Manifest
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.KeywordSpotter
import com.k2fsa.sherpa.onnx.KeywordSpotterConfig
import com.k2fsa.sherpa.onnx.OnlineModelConfig
import com.k2fsa.sherpa.onnx.OnlineStream
import com.k2fsa.sherpa.onnx.OnlineTransducerModelConfig
import org.json.JSONObject
import java.io.File
import java.lang.reflect.Proxy
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Settings and helpers for the hands-free "Hi Personaa" wake word.
 *
 * Wake modes: "bundled" = free offline keyword spotter shipped inside the app (sherpa-onnx, default),
 * "speech" = the phone's speech engine (no key), "porcupine" = Picovoice
 * Porcupine (needs a paid AccessKey and a trained .ppn file), "app" = only while the app is open.
 * Locked-phone modes: "unlock" = ask to unlock first (default), "speak" = answer without unlocking,
 * "verify" = answer only when the speaker's voice matches (Picovoice Eagle, needs a key and enrollment).
 */
object WakeWord {
    const val PREFS = "pa_wake"
    const val ACTION_STOP = "com.atq_89.personaa.WAKE_STOP"
    const val ACTION_HUSH = "com.atq_89.personaa.WAKE_HUSH"

    fun prefs(ctx: Context) = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun enabled(ctx: Context) = prefs(ctx).getBoolean("enabled", false)
    fun mode(ctx: Context) = prefs(ctx).getString("mode", "bundled") ?: "bundled"
    fun lockedMode(ctx: Context) = prefs(ctx).getString("locked", "unlock") ?: "unlock"

    fun setConfig(ctx: Context, m: Map<String, Any?>) {
        val e = prefs(ctx).edit()
        for ((k, v) in m) {
            when (v) {
                is String -> e.putString(k, v)
                is Boolean -> e.putBoolean(k, v)
                is Int -> e.putInt(k, v)
                is Long -> e.putLong(k, v)
            }
        }
        e.apply()
    }

    fun hasMic(ctx: Context) =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    /** Starts the listening service (must be called while the app is visible on Android 14+). */
    fun start(ctx: Context): Boolean {
        if (!hasMic(ctx)) return false
        return try {
            ContextCompat.startForegroundService(ctx, Intent(ctx, WakeWordService::class.java))
            true
        } catch (_: Exception) {
            false
        }
    }

    fun stop(ctx: Context) {
        try {
            ctx.stopService(Intent(ctx, WakeWordService::class.java))
        } catch (_: Exception) {
        }
    }

    // ---- Eagle voice enrollment (optional, needs a Picovoice AccessKey) ----
    @Volatile var enrollPercent = 0
    @Volatile var enrollState = "idle" // idle | running | done | error
    @Volatile var enrollMessage = ""

    fun enrollEagle(ctx: Context) {
        if (enrollState == "running") return
        val app = ctx.applicationContext
        val key = prefs(app).getString("pico_key", "") ?: ""
        if (key.isEmpty() || !hasMic(app)) {
            enrollState = "error"
            enrollMessage = if (key.isEmpty()) "Add the Picovoice AccessKey first." else "Microphone permission is needed."
            return
        }
        enrollState = "running"
        enrollPercent = 0
        enrollMessage = ""
        WakeWordService.pauseListening(true)
        Thread {
            var profiler: Any? = null
            var rec: AudioRecord? = null
            try {
                val bCls = Class.forName("ai.picovoice.eagle.EagleProfiler\$Builder")
                var b = bCls.getDeclaredConstructor().newInstance()
                b = bCls.getMethod("setAccessKey", String::class.java).invoke(b, key)
                profiler = bCls.getMethod("build", Context::class.java).invoke(b, app)
                val pCls = profiler!!.javaClass
                val minSamples = (pCls.getMethod("getMinEnrollSamples").invoke(profiler) as Number).toInt()
                val frame = if (minSamples in 160..8000) minSamples else 512
                val bufSize = maxOf(AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), frame * 4)
                @Suppress("MissingPermission")
                rec = AudioRecord(MediaRecorder.AudioSource.MIC, 16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, bufSize)
                rec.startRecording()
                val buf = ShortArray(frame)
                val enroll = pCls.getMethod("enroll", ShortArray::class.java)
                val started = System.currentTimeMillis()
                var pct = 0f
                while (pct < 100f && System.currentTimeMillis() - started < 90_000) {
                    var read = 0
                    while (read < frame) {
                        val n = rec.read(buf, read, frame - read)
                        if (n <= 0) break
                        read += n
                    }
                    if (read < frame) break
                    val r = enroll.invoke(profiler, buf)
                    pct = (r!!.javaClass.getMethod("getPercentage").invoke(r) as Number).toFloat()
                    enrollPercent = pct.toInt().coerceIn(0, 100)
                }
                if (pct >= 100f) {
                    val prof = pCls.getMethod("export").invoke(profiler)
                    val bytes = prof!!.javaClass.getMethod("getBytes").invoke(prof) as ByteArray
                    prefs(app).edit().putString("eagle_profile", Base64.encodeToString(bytes, Base64.NO_WRAP)).apply()
                    enrollState = "done"
                } else {
                    enrollState = "error"
                    enrollMessage = "Not enough speech heard. Try again in a quiet place."
                }
            } catch (e: Throwable) {
                enrollState = "error"
                enrollMessage = "Voice enrollment is unavailable: ${e.javaClass.simpleName}"
            } finally {
                try { rec?.stop() } catch (_: Exception) {}
                try { rec?.release() } catch (_: Exception) {}
                try { profiler?.javaClass?.getMethod("delete")?.invoke(profiler) } catch (_: Exception) {}
                WakeWordService.pauseListening(false)
            }
        }.start()
    }

    fun clearEnrollment(ctx: Context) {
        prefs(ctx).edit().remove("eagle_profile").apply()
        enrollState = "idle"
        enrollPercent = 0
    }
}

class WakeWordService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var player: MediaPlayer? = null
    private var speakFinish: (() -> Unit)? = null   // ends whatever is being spoken right now
    @Volatile private var fetching = false          // waiting for the assistant's answer
    @Volatile private var sessionCancel = false      // the user said stop / tapped Stop talking
    private var stopped = false
    private var paused = false
    private var busy = false          // answering / speaking: wake loop is off
    private var errorStreak = 0
    private var porcupine: Any? = null
    private var kws: KeywordSpotter? = null
    private var kwsThread: Thread? = null
    @Volatile private var kwsRun = false
    private var unlockReceiver: BroadcastReceiver? = null
    private var pendingQuery: String? = null
    private var watchdog: Runnable? = null

    companion object {
        private const val CHANNEL = "pa_wake"
        private const val NOTIF_ID = 8801
        @Volatile private var instance: WakeWordService? = null

        /** Live diagnostics for the Settings panel: mic level 0-100, last detection time, number of detections. */
        @Volatile var micLevel = 0
        @Volatile var lastWakeAt = 0L
        @Volatile var wakeCount = 0

        fun isRunning() = instance != null

        fun pauseListening(pause: Boolean) {
            val s = instance ?: return
            s.main.post { s.setPaused(pause) }
        }

        private val WAKE_EN = Regex("\\b(hi|hello|hey|ok|okay)\\s+(personaa?|persona|personal|personnel|pursona|persuna|bersona|bearsona|person a)\\b")
        private val WAKE_AR = Regex("(هلا|مرحبا|اهلا|أهلا|يا|هاي)\\s*(بيرسونا|برسونا|بيرسنا|بيرسونه|برسونه|بيرسون|بيرسونا)")
        private val BRIEF = Regex("(brief|summar|what do i have|what'?s next|catch me up|my day|agenda|schedule|ملخص|لخص|إحاطة|احاطة|ايش عندي|وش عندي|ماذا عندي|شو عندي)")

        fun normalize(s: String): String {
            val sb = StringBuilder()
            for (c in s.lowercase(Locale.ROOT)) {
                when {
                    c in 'ً'..'ٟ' || c == 'ـ' -> {}
                    c == 'أ' || c == 'إ' || c == 'آ' -> sb.append('ا')
                    c.isLetterOrDigit() || c.isWhitespace() || c == '\'' -> sb.append(c)
                    else -> sb.append(' ')
                }
            }
            return sb.toString().replace(Regex("\\s+"), " ").trim()
        }

        /** Returns the text after the wake phrase ("" if only the phrase was said) or null if absent. */
        fun matchWake(raw: String, custom: String): String? {
            val t = normalize(raw)
            if (t.isEmpty()) return null
            val m = WAKE_EN.find(t) ?: WAKE_AR.find(t)
            if (m == null && custom.isNotBlank()) {
                val c = normalize(custom)
                val i = if (c.isNotEmpty()) t.indexOf(c) else -1
                if (i >= 0) return t.substring(i + c.length).trim()
            }
            return m?.let { t.substring(it.range.last + 1).trim() }
        }
    }

    private fun cfg() = WakeWord.prefs(this)
    private fun ar() = (cfg().getString("lang", "en") ?: "en") == "ar"
    private fun t(en: String, arText: String) = if (ar()) arText else en

    // ------------------------------------------------------------------ lifecycle

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == WakeWord.ACTION_HUSH) {
            hush()
            return START_STICKY
        }
        if (intent?.action == WakeWord.ACTION_STOP) {
            WakeWord.setConfig(this, mapOf("enabled" to false))
            stopSelf()
            return START_NOT_STICKY
        }
        if (!WakeWord.hasMic(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            val n = buildNotification()
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIF_ID, n)
            }
        } catch (_: Exception) {
            // Android 14+ refuses a microphone service started from the background.
            stopSelf()
            return START_NOT_STICKY
        }
        if (tts == null) {
            tts = TextToSpeech(applicationContext) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                if (ttsReady && Build.VERSION.SDK_INT >= 21) {
                    tts?.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(if (Build.VERSION.SDK_INT >= 26) AudioAttributes.USAGE_ASSISTANT else AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                }
            }
        }
        if (!busy) main.post { beginWakeLoop() }
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        instance = null
        stopRecognizer()
        stopPorcupine()
        stopBundled()
        try { kws?.release() } catch (_: Throwable) {}
        kws = null
        unregisterUnlock()
        try { tts?.stop(); tts?.shutdown() } catch (_: Exception) {}
        tts = null
        try { player?.release() } catch (_: Exception) {}
        player = null
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Wake word", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while Personaa listens for \"Hi Personaa\""
                    setShowBadge(false)
                }
            )
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java), flags)
        val stop = PendingIntent.getService(
            this, 2, Intent(this, WakeWordService::class.java).setAction(WakeWord.ACTION_STOP), flags
        )
        val hushPi = PendingIntent.getService(
            this, 3, Intent(this, WakeWordService::class.java).setAction(WakeWord.ACTION_HUSH), flags
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(t("Listening for \"Hi Personaa\"", "أستمع لعبارة \"هلا بيرسونا\""))
            .setContentText(t("Say \"stop\" or tap Stop talking to end an answer.", "قل \"وقف\" أو اضغط إيقاف الكلام لإنهاء الرد."))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .addAction(0, t("Stop talking", "إيقاف الكلام"), hushPi)
            .addAction(0, t("Turn off", "إغلاق"), stop)
            .build()
    }

    // ------------------------------------------------------------------ wake loop

    private fun setPaused(p: Boolean) {
        paused = p
        if (p) {
            stopRecognizer()
            stopPorcupine()
            stopBundled()
        } else if (!busy && !stopped) {
            beginWakeLoop()
        }
    }

    private fun beginWakeLoop() {
        if (stopped || paused || busy) return
        val mode = cfg().getString("mode", "bundled")
        if (mode == "bundled") {
            if (kwsThread != null) return
            if (startBundled()) return
            WakeWord.setConfig(this, mapOf("wake_note" to "The built-in wake word could not start; using the phone speech engine."))
        }
        if (mode == "porcupine") {
            if (porcupine != null) return
            if (startPorcupine()) return
            // Porcupine could not start (no valid key / model): fall back to the phone speech engine.
            WakeWord.setConfig(this, mapOf("wake_note" to "Porcupine could not start; using the phone speech engine."))
        }
        listenForWake()
    }

    private fun listenForWake() {
        if (stopped || paused || busy) return
        recognize(partial = true, onPartial = { text ->
            val after = matchWake(text, cfg().getString("custom_phrase", "") ?: "")
            if (after != null && after.isEmpty()) {
                errorStreak = 0
                onWake("")
            }
        }, onDone = { text ->
            val after = if (text != null) matchWake(text, cfg().getString("custom_phrase", "") ?: "") else null
            if (after != null) {
                errorStreak = 0
                onWake(after)
            } else {
                // Back off after repeated empty results to save battery.
                errorStreak = if (text == null) minOf(errorStreak + 1, 6) else 0
                main.postDelayed({ listenForWake() }, 250L + errorStreak * 600L)
            }
        })
    }

    private fun onWake(after: String) {
        if (busy || stopped) return
        busy = true
        sessionCancel = false
        stopRecognizer()
        stopPorcupine()
        stopBundled()
        if (isStopPhrase(after)) {
            cue()
            endSession()
            return
        }
        if (after.length >= 3) {
            handleQuery(after, followUps = 2)
        } else {
            cue()
            listenForCommand(followUps = 2)
        }
    }

    private fun cue() {
        try {
            val g = ToneGenerator(android.media.AudioManager.STREAM_MUSIC, 60)
            g.startTone(ToneGenerator.TONE_PROP_ACK, 150)
            main.postDelayed({ try { g.release() } catch (_: Exception) {} }, 400)
        } catch (_: Exception) {
        }
    }

    private fun listenForCommand(followUps: Int) {
        if (stopped) return
        var delivered = false
        recognize(partial = false, onPartial = {}, onDone = { text ->
            if (delivered) return@recognize
            delivered = true
            if (text.isNullOrBlank()) {
                endSession()
            } else if (isStopPhrase(text)) {
                cue()
                endSession()
            } else {
                handleQuery(text, followUps)
            }
        }, silenceMs = 1800L, overallMs = 10_000L)
    }

    private fun endSession() {
        busy = false
        errorStreak = 0
        if (!stopped && !paused) main.postDelayed({ beginWakeLoop() }, 400)
    }

    // ------------------------------------------------------------------ recognizer

    private fun recognize(
        partial: Boolean,
        onPartial: (String) -> Unit,
        onDone: (String?) -> Unit,
        silenceMs: Long = 0L,
        overallMs: Long = 0L,
    ) {
        stopRecognizer()
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            WakeWord.setConfig(this, mapOf("wake_note" to "No speech recognition service on this phone."))
            stopSelf()
            return
        }
        val rec = SpeechRecognizer.createSpeechRecognizer(this)
        recognizer = rec
        var finished = false
        fun finish(text: String?) {
            if (finished) return
            finished = true
            watchdog?.let { main.removeCallbacks(it) }
            watchdog = null
            stopRecognizer()
            onDone(text)
        }
        rec.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: android.os.Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onEvent(eventType: Int, params: android.os.Bundle?) {}
            override fun onPartialResults(partialResults: android.os.Bundle?) {
                if (finished) return
                val l = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val s = l?.firstOrNull() ?: return
                if (partial) onPartial(s)
            }
            override fun onResults(results: android.os.Bundle?) {
                val l = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                finish(l?.firstOrNull())
            }
            override fun onError(error: Int) {
                // 7 = no match, 6 = timeout (normal when nobody speaks); 8 = recognizer busy.
                finish(null)
            }
        })
        val lang = if (ar()) "ar-SA" else Locale.getDefault().toLanguageTag().let { if (it.startsWith("ar")) "en-US" else it }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, partial)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, packageName)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            if (silenceMs > 0) {
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, silenceMs)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, silenceMs)
            }
        }
        try {
            rec.startListening(intent)
        } catch (_: Exception) {
            finish(null)
            return
        }
        if (overallMs > 0) {
            val w = Runnable { finish(null) }
            watchdog = w
            main.postDelayed(w, overallMs)
        }
    }

    private fun stopRecognizer() {
        watchdog?.let { main.removeCallbacks(it) }
        watchdog = null
        val r = recognizer ?: return
        recognizer = null
        try { r.setRecognitionListener(null) } catch (_: Exception) {}
        try { r.cancel() } catch (_: Exception) {}
        try { r.destroy() } catch (_: Exception) {}
    }

    // ------------------------------------------------------------------ bundled keyword spotter (free, offline)

    /**
     * Runs the sherpa-onnx keyword spotter on the microphone (16 kHz). The model (about 5 MB, English)
     * and keywords ("hi/hello/hey personaa") are packed inside the app, so no key and no internet are needed.
     */
    private fun startBundled(): Boolean {
        if (!WakeWord.hasMic(this)) return false
        try {
            if (kws == null) {
                val sens = cfg().getString("kws_sens", "normal") ?: "normal"
                // Calibrated on synthetic voices: the old defaults (0.25 / 1.5) caught only about 1 in 5 clips.
                val thr = when (sens) { "high" -> 0.02f; "low" -> 0.15f; else -> 0.05f }
                val boost = when (sens) { "high" -> 3.0f; "low" -> 2.0f; else -> 2.5f }
                val model = OnlineModelConfig(
                    transducer = OnlineTransducerModelConfig(
                        encoder = "kws/encoder.int8.onnx",
                        decoder = "kws/decoder.int8.onnx",
                        joiner = "kws/joiner.int8.onnx",
                    ),
                    tokens = "kws/tokens.txt",
                    modelType = "zipformer2",
                    numThreads = 1,
                )
                kws = KeywordSpotter(
                    assetManager = assets,
                    config = KeywordSpotterConfig(
                        featConfig = FeatureConfig(sampleRate = 16000, featureDim = 80),
                        modelConfig = model,
                        maxActivePaths = 4,
                        keywordsFile = "kws/keywords.txt",
                        keywordsScore = boost,
                        keywordsThreshold = thr,
                        numTrailingBlanks = 1,
                    ),
                )
            }
        } catch (_: Throwable) {
            // Native library missing for this CPU, or the model could not be loaded.
            kws = null
            return false
        }
        val spotter = kws ?: return false
        kwsRun = true
        val t = Thread {
            var rec: AudioRecord? = null
            var stream: OnlineStream? = null
            try {
                val rate = 16000
                val chunk = rate / 10
                val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                @Suppress("MissingPermission")
                rec = AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION, rate, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, chunk * 8)
                )
                if (rec.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("mic busy")
                rec.startRecording()
                stream = spotter.createStream()
                val pcm = ShortArray(chunk)
                val f = FloatArray(chunk)
                while (kwsRun) {
                    val n = rec.read(pcm, 0, chunk)
                    if (n <= 0) { Thread.sleep(50); continue }
                    var peak = 0
                    for (i in 0 until n) {
                        f[i] = pcm[i] / 32768f
                        val a = if (pcm[i] < 0) -pcm[i].toInt() else pcm[i].toInt()
                        if (a > peak) peak = a
                    }
                    micLevel = minOf(100, (peak * 100) / 8000)
                    stream.acceptWaveform(if (n == chunk) f else f.copyOf(n), rate)
                    while (spotter.isReady(stream)) {
                        spotter.decode(stream)
                        val r = spotter.getResult(stream)
                        if (r.keyword.isNotBlank()) {
                            spotter.reset(stream)
                            kwsRun = false
                            lastWakeAt = System.currentTimeMillis()
                            wakeCount += 1
                            main.post { onWake("") }
                            break
                        }
                    }
                }
            } catch (_: Throwable) {
                if (kwsRun) {
                    kwsRun = false
                    main.post {
                        WakeWord.setConfig(this, mapOf("wake_note" to "The built-in wake word stopped; using the phone speech engine."))
                        kwsThread = null
                        if (!busy && !stopped && !paused) listenForWake()
                    }
                }
            } finally {
                try { rec?.stop() } catch (_: Throwable) {}
                try { rec?.release() } catch (_: Throwable) {}
                try { stream?.release() } catch (_: Throwable) {}
            }
        }
        kwsThread = t
        t.start()
        return true
    }

    private fun stopBundled() {
        kwsRun = false
        val t = kwsThread ?: return
        kwsThread = null
        if (Thread.currentThread() !== t) {
            try { t.join(1500) } catch (_: InterruptedException) {}
        }
    }

    // ------------------------------------------------------------------ Porcupine (optional, via reflection)

    private fun startPorcupine(): Boolean {
        val key = cfg().getString("pico_key", "") ?: ""
        val ppn = cfg().getString("ppn_path", "") ?: ""
        if (key.isEmpty() || ppn.isEmpty() || !java.io.File(ppn).exists()) return false
        return try {
            val bCls = Class.forName("ai.picovoice.porcupine.PorcupineManager\$Builder")
            var b = bCls.getDeclaredConstructor().newInstance()
            b = bCls.getMethod("setAccessKey", String::class.java).invoke(b, key)
            b = bCls.getMethod("setKeywordPath", String::class.java).invoke(b, ppn)
            val cbCls = Class.forName("ai.picovoice.porcupine.PorcupineManagerCallback")
            val cb = Proxy.newProxyInstance(cbCls.classLoader, arrayOf(cbCls)) { proxy, m, args ->
                when (m.name) {
                    "invoke" -> { main.post { onWake("") }; null }
                    "hashCode" -> System.identityHashCode(proxy)
                    "equals" -> proxy === args?.firstOrNull()
                    "toString" -> "PersonaaWakeCallback"
                    else -> null
                }
            }
            val mgr = bCls.getMethod("build", Context::class.java, cbCls).invoke(b, this, cb)
            mgr!!.javaClass.getMethod("start").invoke(mgr)
            porcupine = mgr
            true
        } catch (_: Throwable) {
            porcupine = null
            false
        }
    }

    private fun stopPorcupine() {
        val m = porcupine ?: return
        porcupine = null
        try { m.javaClass.getMethod("stop").invoke(m) } catch (_: Throwable) {}
        try { m.javaClass.getMethod("delete").invoke(m) } catch (_: Throwable) {}
    }

    // ------------------------------------------------------------------ answering

    private fun isLocked(): Boolean {
        val km = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        return km.isKeyguardLocked
    }

    private fun handleQuery(query: String, followUps: Int) {
        if (stopped) return
        if (!isLocked()) {
            answer(query, followUps)
            return
        }
        when (WakeWord.lockedMode(this)) {
            "speak" -> answer(query, followUps)
            "verify" -> verifyThen(
                onPass = { answer(query, followUps) },
                onFail = { askUnlock(query) },
            )
            else -> askUnlock(query)
        }
    }

    private fun askUnlock(query: String) {
        pendingQuery = query
        registerUnlock()
        // Nothing private is spoken here.
        speak(t("Please unlock your phone and I will read it to you.", "من فضلك افتح قفل الهاتف وسأقرأها لك.")) {
            busy = false
            if (!stopped && !paused) beginWakeLoop()
        }
    }

    private fun registerUnlock() {
        unregisterUnlock()
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) {
                val q = pendingQuery ?: return
                pendingQuery = null
                unregisterUnlock()
                main.postDelayed({
                    if (!busy && !stopped) {
                        busy = true
                        stopRecognizer()
                        stopPorcupine()
                        stopBundled()
                        answer(q, followUps = 0)
                    }
                }, 800)
            }
        }
        unlockReceiver = r
        ContextCompat.registerReceiver(this, r, IntentFilter(Intent.ACTION_USER_PRESENT), ContextCompat.RECEIVER_NOT_EXPORTED)
        main.postDelayed({ if (pendingQuery != null) { pendingQuery = null; unregisterUnlock() } }, 5 * 60_000L)
    }

    private fun unregisterUnlock() {
        unlockReceiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        unlockReceiver = null
    }

    private fun answer(query: String, followUps: Int) {
        fetching = true
        Thread {
            val text = try { fetchAnswer(query) } catch (_: Exception) {
                t("I could not reach your assistant right now.", "تعذر الوصول إلى المساعد الآن.")
            }
            main.post {
                fetching = false
                if (stopped) return@post
                speak(text) {
                    if (sessionCancel) {
                        sessionCancel = false
                        endSession()
                    } else if (followUps > 0 && !stopped) {
                        cue()
                        listenForCommand(followUps - 1)
                    } else {
                        endSession()
                    }
                }
            }
        }.start()
    }

    private fun fetchAnswer(query: String): String {
        val base = (cfg().getString("base_url", "") ?: "").trim().trimEnd('/')
        if (base.isNotEmpty()) {
            val conn = URL("$base/agent/ask").openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.connectTimeout = 8000
                conn.readTimeout = 90_000
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                val token = cfg().getString("token", "") ?: ""
                if (token.isNotEmpty()) conn.setRequestProperty("X-PA-Token", token)
                val payload = JSONObject().put("query", query)
                currentLatLon()?.let { payload.put("lat", it.first).put("lon", it.second) }
                conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }
                if (conn.responseCode !in 200..299) {
                    return t("The assistant server answered with an error.", "خادم المساعد أعاد خطأ.")
                }
                val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                val j = JSONObject(body)
                val sp = j.optString("speech", "")
                return cleanForSpeech(if (sp.isNotBlank()) sp else j.optString("reply", ""))
            } finally {
                conn.disconnect()
            }
        }
        // Standalone phone mode: the app prepares the summary ahead of time.
        if (BRIEF.containsMatchIn(normalize(query))) {
            val snap = cfg().getString("snap_speech", "") ?: ""
            if (snap.isBlank()) return t("Open Personaa once so I can prepare your summary.", "افتح بيرسونا مرة واحدة لأجهز ملخصك.")
            val at = cfg().getLong("snap_at", 0L)
            val ageMin = (System.currentTimeMillis() - at) / 60000
            val prefix = if (at > 0 && ageMin > 10) {
                val hm = SimpleDateFormat("HH:mm", Locale.US).format(Date(at))
                t("As of $hm. ", "حسب آخر تحديث الساعة $hm. ")
            } else ""
            return prefix + snap
        }
        return t(
            "On this phone I can read your summary by voice. For other questions, please open the app.",
            "على هذا الهاتف أقرأ لك الملخص بالصوت. للأسئلة الأخرى افتح التطبيق."
        )
    }

    /** Newest position the phone already knows (no new fix): the system's last known one, else the one the app saved. */
    private fun currentLatLon(): Pair<Double, Double>? {
        try {
            val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val coarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            if (fine || coarse) {
                val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
                var best: android.location.Location? = null
                for (prov in lm.getProviders(true)) {
                    @Suppress("MissingPermission")
                    val l = try { lm.getLastKnownLocation(prov) } catch (_: SecurityException) { null } ?: continue
                    if (best == null || l.time > best.time) best = l
                }
                if (best != null && System.currentTimeMillis() - best.time < 6 * 3600_000L) return Pair(best.latitude, best.longitude)
            }
        } catch (_: Throwable) {}
        val saved = cfg().getString("loc", "") ?: ""
        val at = cfg().getLong("loc_at", 0L)
        if (saved.isNotEmpty() && System.currentTimeMillis() - at < 24 * 3600_000L) {
            val parts = saved.split(",")
            val la = parts.getOrNull(0)?.toDoubleOrNull()
            val lo = parts.getOrNull(1)?.toDoubleOrNull()
            if (la != null && lo != null) return Pair(la, lo)
        }
        return null
    }

    private fun cleanForSpeech(raw: String): String {
        var s = raw
        s = s.replace(Regex("\\[\\[PROMPT[\\s\\S]*?\\[\\[/PROMPT\\]\\]"), " ")
        s = s.replace(Regex("https?://\\S+"), " ")
        s = s.replace(Regex("^🔎.*$", RegexOption.MULTILINE), " ")
        s = s.replace(Regex("[*_`#>]+"), " ")
        s = s.replace(Regex("[\\p{So}\\p{Cs}\\u2022\\u25B6\\u26A0]"), " ")
        s = s.replace(Regex("^\\s*[-•]\\s+", RegexOption.MULTILINE), "")
        s = s.replace(Regex("\\s*\\n\\s*"), ". ").replace(Regex("\\.\\s*\\.+"), ".").replace(Regex("\\s+"), " ").trim()
        if (s.length > 1400) {
            val cut = s.lastIndexOf('.', 1400)
            s = s.substring(0, if (cut > 600) cut + 1 else 1400)
        }
        return s.ifBlank { t("I have nothing to add.", "لا يوجد ما أضيفه.") }
    }

    // ------------------------------------------------------------------ speaking

    /** Speaks with the voice chosen in Settings (PC voice, ChatGPT voice or phone voice). A failed PC/ChatGPT voice falls back to the phone voice. */
    private fun speak(text: String, onDone: () -> Unit) {
        val engine = cfg().getString("voice_engine", "") ?: ""
        val base = (cfg().getString("base_url", "") ?: "").trim().trimEnd('/')
        val key = cfg().getString("openai_key", "") ?: ""
        val useNeural = (engine == "pc" && base.isNotEmpty()) || (engine == "openai" && key.isNotEmpty())
        if (!useNeural) {
            speakPhone(text, onDone)
            return
        }
        // Fetch the audio off the main thread; text is sent to the PC (or OpenAI) exactly like the in-app voice does.
        fetching = true
        Thread {
            val audio = try { fetchNeural(engine, text.take(1200)) } catch (_: Exception) { null }
            main.post {
                fetching = false
                if (stopped) return@post
                if (sessionCancel) {
                    onDone()
                } else if (audio == null) {
                    speakPhone(text, onDone)
                } else {
                    playAudio(audio.first, audio.second, onDone) { speakPhone(text, onDone) }
                }
            }
        }.start()
    }

    private fun fetchNeural(engine: String, text: String): Pair<ByteArray, String>? {
        if (engine == "pc") {
            val base = (cfg().getString("base_url", "") ?: "").trim().trimEnd('/')
            val conn = URL("$base/tts/kokoro").openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.connectTimeout = 6000
                conn.readTimeout = 25_000
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                val token = cfg().getString("token", "") ?: ""
                if (token.isNotEmpty()) conn.setRequestProperty("X-PA-Token", token)
                val voice = cfg().getString("kokoro_voice", "af_heart") ?: "af_heart"
                val body = JSONObject().put("text", text).put("voice", if (voice.isEmpty()) "af_heart" else voice)
                conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
                if (conn.responseCode != 200) return null
                val bytes = conn.inputStream.use { it.readBytes() }
                if (bytes.size < 100) return null
                val ct = conn.contentType ?: ""
                return Pair(bytes, if (ct.contains("mp3") || ct.contains("mpeg")) "mp3" else "wav")
            } finally {
                conn.disconnect()
            }
        }
        val key = cfg().getString("openai_key", "") ?: ""
        val voice = cfg().getString("openai_voice", "nova") ?: "nova"
        for (model in listOf("gpt-4o-mini-tts", "tts-1")) {
            val conn = URL("https://api.openai.com/v1/audio/speech").openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.connectTimeout = 8000
                conn.readTimeout = 25_000
                conn.doOutput = true
                conn.setRequestProperty("Authorization", "Bearer $key")
                conn.setRequestProperty("Content-Type", "application/json")
                val body = JSONObject().put("model", model).put("voice", voice).put("input", text)
                conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
                val code = conn.responseCode
                if (code == 200) {
                    val bytes = conn.inputStream.use { it.readBytes() }
                    if (bytes.size > 100) return Pair(bytes, "mp3")
                    return null
                }
                if (code != 400 && code != 404) return null
            } finally {
                conn.disconnect()
            }
        }
        return null
    }

    private fun playAudio(bytes: ByteArray, ext: String, onDone: () -> Unit, onFail: () -> Unit) {
        var done = false
        fun finish() {
            if (done) return
            done = true
            speakFinish = null
            try { player?.release() } catch (_: Exception) {}
            player = null
            main.post { onDone() }
        }
        try {
            val f = File(cacheDir, "wake_tts.$ext")
            f.writeBytes(bytes)
            try { player?.release() } catch (_: Exception) {}
            val mp = MediaPlayer()
            player = mp
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(if (Build.VERSION.SDK_INT >= 26) AudioAttributes.USAGE_ASSISTANT else AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            mp.setDataSource(f.absolutePath)
            mp.setOnCompletionListener { finish() }
            mp.setOnErrorListener { _, _, _ ->
                if (!done) {
                    done = true
                    speakFinish = null
                    try { player?.release() } catch (_: Exception) {}
                    player = null
                    main.post { onFail() }
                }
                true
            }
            mp.prepare()
            speakFinish = { finish() }
            mp.start()
            main.postDelayed({ finish() }, 120_000L) // never get stuck
        } catch (_: Exception) {
            if (!done) {
                done = true
                speakFinish = null
                try { player?.release() } catch (_: Exception) {}
                player = null
                onFail()
            }
        }
    }

    private fun speakPhone(text: String, onDone: () -> Unit) {
        val engine = tts
        if (engine == null || !ttsReady) {
            main.postDelayed({ onDone() }, 200)
            return
        }
        val hasArabic = text.any { it in '\u0600'..'\u06FF' }
        try {
            engine.language = if (hasArabic) Locale("ar") else Locale.getDefault().let { if (it.language == "ar") Locale.US else it }
        } catch (_: Exception) {
        }
        val id = "wake-${System.nanoTime()}"
        var done = false
        fun finish() {
            if (done) return
            done = true
            speakFinish = null
            main.post { onDone() }
        }
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}
            override fun onDone(utteranceId: String?) { if (utteranceId == id) finish() }
            override fun onStop(utteranceId: String?, interrupted: Boolean) { if (utteranceId == id) finish() }
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) { if (utteranceId == id) finish() }
        })
        speakFinish = { finish() }
        // TextToSpeech takes at most ~4000 characters per call; answers are capped far below that.
        val rc = engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, id)
        if (rc != TextToSpeech.SUCCESS) finish()
        main.postDelayed({ finish() }, 120_000L) // never get stuck if TTS stays silent
    }

    /** "Stop talking": cuts the voice off and ends the current conversation (back to waiting for "Hi Personaa"). */
    private fun hush() {
        if (!busy) return
        sessionCancel = true
        try { player?.stop() } catch (_: Exception) {}
        try { tts?.stop() } catch (_: Exception) {}
        val f = speakFinish
        if (f != null) {
            f()
        } else {
            if (!fetching) {
                // Listening for a question: end the conversation now.
                sessionCancel = false
                stopRecognizer()
                endSession()
            }
            // Still fetching the answer: it is skipped when it arrives (see answer()).
        }
    }

    /** Short "stop / cancel / thanks / enough" phrases, English and Arabic, end the conversation instead of being sent as a question. */
    private fun isStopPhrase(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        val words = raw.lowercase(Locale.ROOT)
            .replace(Regex("[^\\p{L}\\p{N}\\s']"), " ")
            .split(Regex("\\s+"))
            .filter { it.isNotEmpty() }
        if (words.isEmpty() || words.size > 4) return false
        val joined = words.joinToString(" ")
        val phrases = listOf("that's all", "thats all", "that is all", "that's it", "thats it", "no thanks", "no thank you", "never mind", "nevermind", "لا شكرا", "لا شكراً", "هذا كل شي", "هذا كل شيء")
        if (phrases.any { joined == it || joined.startsWith("$it ") }) return true
        val stops = setOf("stop", "cancel", "enough", "quiet", "silence", "bye", "goodbye", "thanks", "thank", "done",
            "وقف", "توقف", "قف", "كفى", "كفاية", "يكفي", "خلاص", "شكرا", "شكراً", "إلغاء", "الغاء", "الغي", "ألغ", "اسكت", "سكوت", "باي")
        val fillers = setOf("it", "please", "now", "you", "talking", "listening", "much", "so", "much", "personaa", "persona",
            "بيرسونا", "لو", "سمحت", "جزيلا", "الآن", "الان", "يا")
        return words.first() in stops && words.drop(1).all { it in stops || it in fillers }
    }

    // ------------------------------------------------------------------ Eagle voice check (optional)

    private fun verifyThen(onPass: () -> Unit, onFail: () -> Unit) {
        val key = cfg().getString("pico_key", "") ?: ""
        val prof = cfg().getString("eagle_profile", "") ?: ""
        if (key.isEmpty() || prof.isEmpty()) {
            onFail()
            return
        }
        speak(t("Verifying your voice. Please say: it is me.", "أتحقق من صوتك. قل: أنا هو.")) {
            Thread {
                val ok = try { eagleMatches(key, Base64.decode(prof, Base64.NO_WRAP)) } catch (_: Throwable) { false }
                main.post { if (ok) onPass() else onFail() }
            }.start()
        }
    }

    private fun eagleMatches(key: String, profileBytes: ByteArray): Boolean {
        var eagle: Any? = null
        var rec: AudioRecord? = null
        try {
            val bCls = Class.forName("ai.picovoice.eagle.Eagle\$Builder")
            var b = bCls.getDeclaredConstructor().newInstance()
            b = bCls.getMethod("setAccessKey", String::class.java).invoke(b, key)
            val pCls = Class.forName("ai.picovoice.eagle.EagleProfile")
            val profile = pCls.getConstructor(ByteArray::class.java).newInstance(profileBytes)
            b = bCls.getMethod("setSpeakerProfile", pCls).invoke(b, profile)
            eagle = bCls.getMethod("build", Context::class.java).invoke(b, this)
            val eCls = eagle!!.javaClass
            val frame = (eCls.getMethod("getFrameLength").invoke(eagle) as Number).toInt()
            val process = eCls.getMethod("process", ShortArray::class.java)
            val bufSize = maxOf(AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), frame * 4)
            @Suppress("MissingPermission")
            rec = AudioRecord(MediaRecorder.AudioSource.MIC, 16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, bufSize)
            rec.startRecording()
            val buf = ShortArray(frame)
            val end = System.currentTimeMillis() + 3500
            var last = -1f
            while (System.currentTimeMillis() < end) {
                var read = 0
                while (read < frame) {
                    val n = rec.read(buf, read, frame - read)
                    if (n <= 0) return last >= 0.5f
                    read += n
                }
                val scores = process.invoke(eagle, buf) as? FloatArray
                if (scores != null && scores.isNotEmpty()) last = scores[0]
            }
            return last >= 0.5f
        } finally {
            try { rec?.stop() } catch (_: Exception) {}
            try { rec?.release() } catch (_: Exception) {}
            try { eagle?.javaClass?.getMethod("delete")?.invoke(eagle) } catch (_: Throwable) {}
        }
    }
}
