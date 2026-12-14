package com.atq_89.personaa

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * WhatsApp voice messages: finds the audio files WhatsApp saved on the phone so the app can send them to the PC for
 * transcription, and works out who sent each one by matching it to the "🎤 Voice message" notification that arrived
 * at the same moment (the file name has no sender). Only files WhatsApp already stored are read.
 *
 * Two ways to see the files: the phone's media library (needs the audio permission, nothing else), and a folder the
 * person picks once (Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Voice Notes) for phones that hide them from it.
 */
object VoiceNotes {
    private const val PREFS = "pa_voicenotes"
    private const val K_TREE = "tree_uri"
    private const val K_PLACEHOLDERS = "placeholders"
    private const val K_ASSIGNED = "assigned"
    private const val K_STATUS = "status"
    private const val K_SENT = "sent_keys"
    private val claimed = HashSet<String>()
    private val EXT = setOf("opus", "ogg", "oga", "m4a", "aac", "mp3", "amr", "wav", "3gp")

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // ---------------------------------------------------------------- who sent it (from the notification)
    private val placeholderRx = Regex("🎤|🎧|voice message|رسالة صوتية|رساله صوتيه|\\bptt\\b|^audio\\b", RegexOption.IGNORE_CASE)

    fun isPlaceholder(text: String): Boolean = text.length < 60 && placeholderRx.containsMatchIn(text)

    /** "(0:12)" in the notification text → 12 seconds, or -1. */
    private fun durationOf(text: String): Int {
        val m = Regex("(\\d{1,2}):(\\d{2})").find(text) ?: return -1
        return m.groupValues[1].toInt() * 60 + m.groupValues[2].toInt()
    }

    fun notePlaceholder(ctx: Context, name: String, address: String, text: String, whenMs: Long) {
        if (!isPlaceholder(text)) return
        try {
            val p = prefs(ctx)
            val arr = JSONArray(p.getString(K_PLACEHOLDERS, "[]") ?: "[]")
            val keep = JSONArray()
            val cutoff = System.currentTimeMillis() - 6 * 3600_000L
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                if (o.optLong("ts") > cutoff) keep.put(o)
            }
            keep.put(JSONObject().put("ts", whenMs).put("name", name).put("addr", address).put("dur", durationOf(text)).put("used", false))
            val out = if (keep.length() > 40) JSONArray().also { a -> for (i in keep.length() - 40 until keep.length()) a.put(keep.get(i)) } else keep
            p.edit().putString(K_PLACEHOLDERS, out.toString()).apply()
        } catch (_: Throwable) {
        }
    }

    /** Remembers which contact a file belongs to the first time it is seen, so a failed upload keeps its sender. */
    private fun senderFor(ctx: Context, key: String, fileMs: Long, fileDurMs: Long): Pair<String, String> {
        val p = prefs(ctx)
        try {
            val assigned = JSONObject(p.getString(K_ASSIGNED, "{}") ?: "{}")
            assigned.optJSONObject(key)?.let { return Pair(it.optString("name"), it.optString("addr")) }
            val arr = JSONArray(p.getString(K_PLACEHOLDERS, "[]") ?: "[]")
            var best = -1
            var bestScore = Long.MAX_VALUE
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                if (o.optBoolean("used")) continue
                val dt = Math.abs(o.optLong("ts") - fileMs)
                if (dt > 180_000L) continue
                var score = dt
                val d = o.optInt("dur", -1)
                if (d >= 0 && fileDurMs > 0 && Math.abs(d - fileDurMs / 1000) > 3) score += 120_000L
                if (score < bestScore) {
                    bestScore = score
                    best = i
                }
            }
            if (best >= 0) {
                val o = arr.getJSONObject(best)
                o.put("used", true)
                p.edit().putString(K_PLACEHOLDERS, arr.toString()).apply()
                assigned.put(key, JSONObject().put("name", o.optString("name")).put("addr", o.optString("addr")))
                // keep the map small
                val names = assigned.keys().asSequence().toList()
                if (names.size > 300) for (k in names.take(names.size - 300)) assigned.remove(k)
                p.edit().putString(K_ASSIGNED, assigned.toString()).apply()
                return Pair(o.optString("name"), o.optString("addr"))
            }
        } catch (_: Throwable) {
        }
        return Pair("", "")
    }

    // ---------------------------------------------------------------- read it right away (does not wait for the next sync)
    /** What the last voice message did ("uploaded, transcribing…", "no audio file found…"), shown in Settings. */
    fun status(ctx: Context): String = prefs(ctx).getString(K_STATUS, "") ?: ""

    private fun setStatus(ctx: Context, s: String) {
        val t = SimpleDateFormat("HH:mm", Locale.US).format(Date())
        prefs(ctx).edit().putString(K_STATUS, "$t  $s").apply()
    }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8")

    private fun http(url: String, method: String, token: String, body: ByteArray?, readTimeoutMs: Int): Pair<Int, String> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = method
            c.connectTimeout = 15_000
            c.readTimeout = readTimeoutMs
            c.setRequestProperty("X-PA-Token", token)
            if (body != null) {
                c.doOutput = true
                c.setRequestProperty("Content-Type", "application/octet-stream")
                c.setFixedLengthStreamingMode(body.size)
                c.outputStream.use { it.write(body) }
            }
            val code = c.responseCode
            val stream = if (code in 200..299) c.inputStream else c.errorStream
            return Pair(code, stream?.use { it.readBytes().toString(Charsets.UTF_8) } ?: "")
        } finally {
            c.disconnect()
        }
    }

    /**
     * A WhatsApp voice message just arrived (notification). Find its audio file, send it to the PC, wait for the text and
     * hand that text to the caller dialogue, which answers or notes the request. The Inbox row is replaced by the PC.
     */
    fun onPlaceholder(ctx: Context, sbn: StatusBarNotification, title: String, address: String, text: String) {
        if (!isPlaceholder(text)) return
        notePlaceholder(ctx, title, address, text, sbn.postTime)
        val cfg = ctx.getSharedPreferences("pa_dialogue", Context.MODE_PRIVATE)
        val base = (cfg.getString("base_url", "") ?: "").trim().trimEnd('/')
        val token = cfg.getString("token", "") ?: ""
        if (base.isEmpty()) {
            setStatus(ctx, "Voice message from $title: the PC server is not connected, so it cannot be read (PC mode only).")
            return
        }
        java.lang.Thread {
            try {
                pipeline(ctx, sbn, title, address, base, token)
            } catch (e: Throwable) {
                setStatus(ctx, "Voice message from $title: failed (${e.javaClass.simpleName}: ${e.message ?: ""})")
            }
        }.start()
    }

    private fun pipeline(ctx: Context, sbn: StatusBarNotification, title: String, address: String, base: String, token: String) {
        setStatus(ctx, "Voice message from $title: looking for the audio file…")
        val sinceSec = sbn.postTime / 1000 - 240
        val deadline = System.currentTimeMillis() + 150_000L
        val sent = (prefs(ctx).getString(K_SENT, "") ?: "").split("\n").toHashSet()
        var file: Map<String, Any?>? = null
        while (file == null && System.currentTimeMillis() < deadline) {
            for (f in scan(ctx, sinceSec, 12)) {
                val key = "vn:${f["name"]}:${f["size"]}"
                if ((f["sender"] as? String) != title || key in sent) continue
                synchronized(claimed) { if (claimed.add(key)) file = f }
                if (file != null) break
            }
            if (file == null) java.lang.Thread.sleep(5_000)
        }
        val f = file
        if (f == null) {
            setStatus(
                ctx,
                "Voice message from $title: no audio file found. Settings > Call transcripts: allow audio access and choose the " +
                    "WhatsApp Voice Notes folder (WhatsApp must download the voice message)."
            )
            return
        }
        val key = "vn:${f["name"]}:${f["size"]}"
        val bytes = read(ctx, f["ref"] as String)
        if (bytes == null || bytes.isEmpty()) {
            setStatus(ctx, "Voice message from $title: found ${f["name"]} but could not read it.")
            return
        }
        setStatus(ctx, "Voice message from $title: sending ${bytes.size / 1024} KB to the PC…")
        val started = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).format(Date(((f["addedSec"] as Long) * 1000)))
        val q = "source=voice_note&key=${enc(key)}&name=${enc(f["name"] as String)}&started=${enc(started)}" +
            "&caller_name=${enc(title)}&caller_number=${enc(address)}"
        val up = http("$base/call-archive/upload?$q", "POST", token, bytes, 120_000)
        if (up.first == 403) {
            setStatus(ctx, "Voice message from $title: Call transcripts are switched off (Settings > Call transcripts).")
            return
        }
        if (up.first != 200) {
            setStatus(ctx, "Voice message from $title: the PC refused the upload (code ${up.first}).")
            synchronized(claimed) { claimed.remove(key) }
            return
        }
        val id = JSONObject(up.second).optString("id")
        prefs(ctx).edit().putString(K_SENT, (sent + key).toList().takeLast(200).joinToString("\n")).apply()
        setStatus(ctx, "Voice message from $title: sent, being transcribed on the PC…")
        val until = System.currentTimeMillis() + 6 * 60_000L
        var rec = JSONObject()
        while (System.currentTimeMillis() < until) {
            val r = http("$base/call-archive/$id", "GET", token, null, 30_000)
            if (r.first == 200) {
                rec = JSONObject(r.second)
                val st = rec.optString("status")
                if (st == "done" || st == "error") break
            }
            java.lang.Thread.sleep(4_000)
        }
        when (rec.optString("status")) {
            "done" -> {
                val words = rec.optString("text").trim()
                if (words.isEmpty()) {
                    setStatus(ctx, "Voice message from $title: nothing could be heard in it.")
                } else {
                    setStatus(ctx, "Voice message from $title: read it. \"${words.take(60)}\"")
                    Dialogue.onIncoming(ctx, sbn, "whatsapp", title, address, words, "voicenote:$id")
                }
            }
            "error" -> setStatus(ctx, "Voice message from $title: the PC could not transcribe it: ${rec.optString("error").take(120)}")
            else -> setStatus(ctx, "Voice message from $title: still being transcribed; the text will appear in the Inbox when ready.")
        }
    }

    // ---------------------------------------------------------------- the folder the person picks (optional)
    fun treeUri(ctx: Context): Uri? = prefs(ctx).getString(K_TREE, null)?.let { Uri.parse(it) }
    fun hasTree(ctx: Context): Boolean = treeUri(ctx) != null

    fun saveTree(ctx: Context, uri: Uri) {
        try {
            ctx.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: Throwable) {
        }
        prefs(ctx).edit().putString(K_TREE, uri.toString()).apply()
    }

    fun pickFolderIntent(): Intent {
        val i = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        if (Build.VERSION.SDK_INT >= 26) {
            i.putExtra(
                DocumentsContract.EXTRA_INITIAL_URI,
                Uri.parse("content://com.android.externalstorage.documents/document/primary%3AAndroid%2Fmedia%2Fcom.whatsapp%2FWhatsApp%2FMedia%2FWhatsApp%20Voice%20Notes")
            )
        }
        return i
    }

    // ---------------------------------------------------------------- finding the files
    /** New voice-note files added after [sinceSec]. Each: key, name, addedSec, durationMs, size, sender, number. */
    fun scan(ctx: Context, sinceSec: Long, limit: Int): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val seen = HashSet<String>()
        fun add(ref: String, name: String, addedSec: Long, durMs: Long, size: Long) {
            val id = "$name:$size"
            if (!seen.add(id) || out.size >= limit) return
            val who = senderFor(ctx, id, addedSec * 1000, durMs)
            out.add(
                mapOf(
                    "ref" to ref, "name" to name, "addedSec" to addedSec, "durationMs" to durMs, "size" to size,
                    "sender" to who.first, "number" to who.second
                )
            )
        }
        scanMediaStore(ctx, sinceSec, ::add)
        scanTree(ctx, sinceSec, ::add)
        out.sortBy { (it["addedSec"] as Long) }
        return out
    }

    private fun scanMediaStore(ctx: Context, sinceSec: Long, add: (String, String, Long, Long, Long) -> Unit) {
        if (!CallRecordings.hasAccess(ctx)) return
        val pathCol = if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.RELATIVE_PATH else MediaStore.Audio.Media.DATA
        val proj = arrayOf(
            MediaStore.Audio.Media._ID, MediaStore.Audio.Media.DISPLAY_NAME, MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.DURATION, MediaStore.Audio.Media.SIZE
        )
        val newest = System.currentTimeMillis() / 1000 - 8
        try {
            ctx.contentResolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, proj,
                "${MediaStore.Audio.Media.DATE_ADDED} > ? AND ${MediaStore.Audio.Media.DATE_ADDED} < ? AND $pathCol LIKE ?",
                arrayOf(sinceSec.toString(), newest.toString(), "%WhatsApp%Voice Notes%"),
                "${MediaStore.Audio.Media.DATE_ADDED} ASC"
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    add("ms:$id", c.getString(1) ?: "voice.opus", c.getLong(2), c.getLong(3), c.getLong(4))
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun scanTree(ctx: Context, sinceSec: Long, add: (String, String, Long, Long, Long) -> Unit) {
        val tree = treeUri(ctx) ?: return
        try {
            val root = DocumentsContract.getTreeDocumentId(tree)
            walk(ctx, tree, root, 0, false, sinceSec * 1000, add)
        } catch (_: Throwable) {
        }
    }

    private fun walk(
        ctx: Context, tree: Uri, docId: String, depth: Int, inVoice: Boolean, sinceMs: Long,
        add: (String, String, Long, Long, Long) -> Unit
    ) {
        if (depth > 5) return
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE
        )
        val dirs = ArrayList<Triple<String, String, Long>>()
        ctx.contentResolver.query(children, cols, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0) ?: continue
                val name = c.getString(1) ?: ""
                val mime = c.getString(2) ?: ""
                val mod = c.getLong(3)
                val size = c.getLong(4)
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    dirs.add(Triple(id, name, mod))
                } else if (inVoice && mod > sinceMs && size > 0 && name.substringAfterLast('.', "").lowercase() in EXT) {
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                    add("saf:$uri", name, mod / 1000, 0L, size)
                }
            }
        }
        for ((id, name, mod) in dirs) {
            val voice = inVoice || name.contains("voice", true) || name.contains("ptt", true)
            // above the voice folder only walk the way down to it; inside it only folders touched since the last scan
            if (!voice && depth >= 3) continue
            if (inVoice && mod < sinceMs - 60_000L) continue
            walk(ctx, tree, id, depth + 1, voice, sinceMs, add)
        }
    }

    fun read(ctx: Context, ref: String): ByteArray? = try {
        val uri = when {
            ref.startsWith("ms:") -> ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, ref.substring(3).toLong())
            ref.startsWith("saf:") -> Uri.parse(ref.substring(4))
            else -> null
        }
        if (uri == null) null else ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() }
    } catch (_: Throwable) {
        null
    }
}
