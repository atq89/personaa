package com.atq_89.personaa

import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.ToneGenerator
import java.io.File
import java.io.RandomAccessFile
import kotlin.math.sqrt

/**
 * Records ONE spoken command as a 16 kHz mono WAV (stops by itself after the speaker goes quiet) so the
 * PC's Whisper engine can transcribe it. Returns the file path, "" when nobody spoke, or null on failure.
 */
object PcRecorder {
    private const val RATE = 16000

    fun record(dir: File, maxMs: Int, silenceMs: Int): String? {
        val minBuf = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) return null
        val frame = RATE / 50 // 20 ms
        val rec = AudioRecord(
            MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, frame * 8)
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            return null
        }
        val out = File(dir, "pc_cmd_${System.currentTimeMillis()}.wav")
        val pcm = java.io.ByteArrayOutputStream()
        val buf = ShortArray(frame)
        var floor = 0.0
        var calib = 0
        var heard = false
        var quietFrames = 0
        var frames = 0
        val maxFrames = maxMs / 20
        val quietNeeded = silenceMs / 20
        val noSpeechFrames = 6000 / 20 // give up if nobody speaks for 6 s
        beep()
        try {
            rec.startRecording()
            while (frames < maxFrames) {
                val n = rec.read(buf, 0, frame)
                if (n <= 0) break
                frames++
                var sum = 0.0
                for (i in 0 until n) sum += buf[i].toDouble() * buf[i].toDouble()
                val rms = sqrt(sum / n)
                val bytes = ByteArray(n * 2)
                for (i in 0 until n) {
                    bytes[i * 2] = (buf[i].toInt() and 0xFF).toByte()
                    bytes[i * 2 + 1] = ((buf[i].toInt() shr 8) and 0xFF).toByte()
                }
                pcm.write(bytes)
                if (calib < 12) { // first ~240 ms: learn the room noise
                    floor = (floor * calib + rms) / (calib + 1)
                    calib++
                    continue
                }
                val threshold = maxOf(floor * 3.0, 600.0)
                if (rms > threshold) {
                    heard = true
                    quietFrames = 0
                } else if (heard) {
                    quietFrames++
                    if (quietFrames >= quietNeeded) break
                } else if (frames >= noSpeechFrames) {
                    break
                }
            }
        } finally {
            try { rec.stop() } catch (_: Throwable) {}
            rec.release()
        }
        beep()
        if (!heard) return ""
        val data = pcm.toByteArray()
        RandomAccessFile(out, "rw").use { f ->
            f.setLength(0)
            f.writeBytes("RIFF"); f.write(le32(36 + data.size)); f.writeBytes("WAVEfmt ")
            f.write(le32(16)); f.write(le16(1)); f.write(le16(1)); f.write(le32(RATE)); f.write(le32(RATE * 2))
            f.write(le16(2)); f.write(le16(16)); f.writeBytes("data"); f.write(le32(data.size)); f.write(data)
        }
        return out.absolutePath
    }

    private fun le16(v: Int) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte())
    private fun le32(v: Int) = byteArrayOf(
        (v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte(), ((v shr 16) and 0xFF).toByte(), ((v shr 24) and 0xFF).toByte()
    )

    private fun beep() {
        try {
            val t = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 70)
            t.startTone(ToneGenerator.TONE_PROP_BEEP, 120)
            Thread.sleep(160)
            t.release()
        } catch (_: Throwable) {}
    }
}
