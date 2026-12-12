package com.atq_89.personaa

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat

/**
 * Finds the recordings that the phone's own call recorder (Samsung, Xiaomi, Huawei, Oppo...) saved, so the app can
 * send them to the PC for transcription. Android does not let apps record the other person's voice on a normal call;
 * this only reads files the phone itself already created.
 */
object CallRecordings {
    fun hasAccess(ctx: Context): Boolean {
        val p = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO else Manifest.permission.READ_EXTERNAL_STORAGE
        return ContextCompat.checkSelfPermission(ctx, p) == PackageManager.PERMISSION_GRANTED
    }

    /** New audio files whose folder or name looks like a call recording, added after [sinceSec] (and at least 20 s ago). */
    fun scan(ctx: Context, sinceSec: Long, limit: Int): List<Map<String, Any?>> {
        if (!hasAccess(ctx)) return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        val pathCol = if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.RELATIVE_PATH else MediaStore.Audio.Media.DATA
        val proj = arrayOf(
            MediaStore.Audio.Media._ID, MediaStore.Audio.Media.DISPLAY_NAME, MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.DURATION, MediaStore.Audio.Media.SIZE, MediaStore.Audio.Media.MIME_TYPE, pathCol
        )
        val newest = System.currentTimeMillis() / 1000 - 20
        val sel = "${MediaStore.Audio.Media.DATE_ADDED} > ? AND ${MediaStore.Audio.Media.DATE_ADDED} < ? AND " +
            "($pathCol LIKE ? OR ${MediaStore.Audio.Media.DISPLAY_NAME} LIKE ? OR ${MediaStore.Audio.Media.DISPLAY_NAME} LIKE ?)"
        val args = arrayOf(sinceSec.toString(), newest.toString(), "%call%", "%call%", "%مكالمة%")
        try {
            ctx.contentResolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, proj, sel, args, "${MediaStore.Audio.Media.DATE_ADDED} ASC"
            )?.use { c ->
                while (c.moveToNext() && out.size < limit) {
                    out.add(
                        mapOf(
                            "id" to c.getLong(0),
                            "name" to (c.getString(1) ?: ""),
                            "addedSec" to c.getLong(2),
                            "durationMs" to c.getLong(3),
                            "size" to c.getLong(4),
                            "mime" to (c.getString(5) ?: ""),
                            "path" to (c.getString(6) ?: "")
                        )
                    )
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    fun read(ctx: Context, id: Long): ByteArray? = try {
        val uri = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
        ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() }
    } catch (_: Throwable) {
        null
    }

    /** Opens the Phone app so the person can switch on automatic call recording there (no app can switch it on for them). */
    fun openPhoneApp(ctx: Context): Boolean {
        val pkgs = listOf("com.samsung.android.dialer", "com.google.android.dialer", "com.android.dialer")
        for (p in pkgs) {
            val i = ctx.packageManager.getLaunchIntentForPackage(p) ?: continue
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                ctx.startActivity(i)
                return true
            } catch (_: Throwable) {
            }
        }
        return try {
            ctx.startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: Throwable) {
            false
        }
    }
}
