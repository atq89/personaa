package com.atq_89.personaa

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.io.RandomAccessFile

/**
 * Records the microphone to a 16 kHz mono WAV in the app's cache while the person is on a speaker-phone call or in a
 * conversation. Started only by a button in the app (so the notification and the person's intent are always visible).
 */
class ConversationRecorderService : Service() {
    private var thread: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            finish()
            return START_NOT_STICKY
        }
        if (recording) return START_NOT_STICKY
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Conversation recording", NotificationManager.IMPORTANCE_LOW))
        }
        val stop = PendingIntent.getService(
            this, 1, Intent(this, ConversationRecorderService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n: Notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Personaa is recording")
            .setContentText("Tap Stop when the conversation is over")
            .setOngoing(true)
            .addAction(0, "Stop", stop)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= 30) startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            else startForeground(NOTIF_ID, n)
        } catch (_: Throwable) {
            stopSelf()
            return START_NOT_STICKY
        }
        val file = File(cacheDir, "convrec_${System.currentTimeMillis()}.wav")
        lastPath = file.absolutePath
        startedAt = System.currentTimeMillis()
        recording = true
        WakeWordService.pauseListening(true)
        thread = Thread { capture(file) }.also { it.start() }
        return START_NOT_STICKY
    }

    private fun capture(file: File) {
        var rec: AudioRecord? = null
        var raf: RandomAccessFile? = null
        var bytes = 0L
        try {
            val rate = 16000
            val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            @Suppress("MissingPermission")
            rec = AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, rate))
            if (rec.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("mic busy")
            raf = RandomAccessFile(file, "rw")
            raf.write(ByteArray(44)) // WAV header, filled in at the end
            rec.startRecording()
            val buf = ByteArray(rate / 5 * 2)
            while (recording) {
                val n = rec.read(buf, 0, buf.size)
                if (n > 0) {
                    raf.write(buf, 0, n)
                    bytes += n
                }
            }
        } catch (_: Throwable) {
            error = true
        } finally {
            try { rec?.stop() } catch (_: Throwable) {}
            try { rec?.release() } catch (_: Throwable) {}
            try {
                raf?.let {
                    it.seek(0)
                    it.write(wavHeader(bytes, 16000))
                    it.close()
                }
            } catch (_: Throwable) {}
            seconds = bytes / (16000 * 2)
        }
    }

    private fun wavHeader(dataBytes: Long, rate: Int): ByteArray {
        val total = dataBytes + 36
        val byteRate = rate * 2
        fun le32(v: Long) = byteArrayOf(v.toByte(), (v shr 8).toByte(), (v shr 16).toByte(), (v shr 24).toByte())
        fun le16(v: Int) = byteArrayOf(v.toByte(), (v shr 8).toByte())
        return "RIFF".toByteArray() + le32(total) + "WAVEfmt ".toByteArray() + le32(16) + le16(1) + le16(1) +
            le32(rate.toLong()) + le32(byteRate.toLong()) + le16(2) + le16(16) + "data".toByteArray() + le32(dataBytes)
    }

    private fun finish() {
        recording = false
        try { thread?.join(3000) } catch (_: InterruptedException) {}
        WakeWordService.pauseListening(false)
        stopForeground(true)
        stopSelf()
    }

    override fun onDestroy() {
        if (recording) finish()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "pa_rec"
        private const val NOTIF_ID = 8802
        private const val ACTION_STOP = "com.atq_89.personaa.STOP_REC"
        @Volatile var recording = false
        @Volatile var startedAt = 0L
        @Volatile var lastPath = ""
        @Volatile var seconds = 0L
        @Volatile var error = false

        fun start(ctx: Context): Boolean {
            if (recording) return true
            error = false
            return try {
                ContextCompat.startForegroundService(ctx, Intent(ctx, ConversationRecorderService::class.java))
                true
            } catch (_: Throwable) {
                false
            }
        }

        /** Stops and returns (file path, seconds), or null when nothing was recorded. */
        fun stop(ctx: Context): Pair<String, Long>? {
            if (!recording) return null
            val path = lastPath
            val began = startedAt
            ctx.startService(Intent(ctx, ConversationRecorderService::class.java).setAction(ACTION_STOP))
            for (i in 0 until 40) {
                if (!recording) break
                Thread.sleep(100)
            }
            val f = File(path)
            if (error || !f.exists() || f.length() < 2000) return null
            return Pair(path, maxOf(seconds, (System.currentTimeMillis() - began) / 1000 - 1))
        }
    }
}
