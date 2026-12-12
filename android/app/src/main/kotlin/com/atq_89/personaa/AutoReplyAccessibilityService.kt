package com.atq_89.personaa

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.util.Locale

/**
 * Opens a WhatsApp chat with the reply prefilled and presses Send, so missed-call replies
 * go out without touching the phone. Only acts when [MissedCallAutoReply] asks it to.
 */
class AutoReplyAccessibilityService : AccessibilityService() {
    enum class Outcome { SENT, NO_WHATSAPP, FAILED }

    companion object {
        @Volatile
        var instance: AutoReplyAccessibilityService? = null

        private const val TASK_TIMEOUT_MS = 25_000L
        private val SEND_LABELS = setOf("send", "إرسال", "ارسال")
        private val OK_LABELS = setOf("ok", "موافق", "حسنا", "حسناً")
        private val INVALID_HINTS = listOf(
            "invalid", "isn't on whatsapp", "not on whatsapp", "not registered",
            "غير صالح", "غير صحيح", "ليس على واتساب", "غير مسجل"
        )
    }

    private class Task(val number: String, val text: String, val onDone: (Outcome) -> Unit) {
        var startedAt = 0L
        var clicked = false
    }

    private val main = Handler(Looper.getMainLooper())
    private val queue = ArrayList<Task>()
    private var current: Task? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        MissedCallAutoReply.ensureWatching(applicationContext)
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Driven by polling in poll(); events are not needed.
    }

    override fun onInterrupt() {}

    /** Queues a WhatsApp reply. [onDone] runs on the main thread. */
    fun sendWhatsApp(number: String, text: String, onDone: (Outcome) -> Unit) {
        main.post {
            queue.add(Task(number, text, onDone))
            if (current == null) startNext()
        }
    }

    private fun startNext() {
        if (queue.isEmpty()) return
        val t = queue.removeAt(0)
        current = t
        t.startedAt = System.currentTimeMillis()
        val pkg = MissedCallAutoReply.whatsappPackage(applicationContext)
        if (pkg == null) {
            finish(t, Outcome.NO_WHATSAPP)
            return
        }
        try {
            val e164 = MissedCallAutoReply.toE164(applicationContext, t.number)
            val uri = Uri.parse("https://wa.me/" + e164 + "?text=" + Uri.encode(t.text))
            val intent = Intent(Intent.ACTION_VIEW, uri)
            intent.setPackage(pkg)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            startActivity(intent)
        } catch (_: Exception) {
            finish(t, Outcome.FAILED)
            return
        }
        main.postDelayed({ poll(t) }, 1800)
    }

    private fun poll(t: Task) {
        if (current !== t) return
        if (System.currentTimeMillis() - t.startedAt > TASK_TIMEOUT_MS) {
            finish(t, Outcome.FAILED)
            return
        }
        val outcome = inspect(t)
        if (outcome != null) {
            finish(t, outcome)
        } else {
            main.postDelayed({ poll(t) }, 800)
        }
    }

    private fun inspect(t: Task): Outcome? {
        if (t.clicked) return null
        val root = rootInActiveWindow ?: return null
        val send = findSendButton(root)
        if (send != null) {
            if (send.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                t.clicked = true
                main.postDelayed({ finish(t, Outcome.SENT) }, 1500)
            }
            return null
        }
        if (hasInvalidNumberDialog(root)) {
            val ok = find(root, 0) { n ->
                n.isClickable && (n.text?.toString()?.trim()?.lowercase(Locale.ROOT) in OK_LABELS)
            }
            ok?.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            return Outcome.NO_WHATSAPP
        }
        return null
    }

    private fun findSendButton(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        for (id in arrayOf("com.whatsapp:id/send", "com.whatsapp.w4b:id/send")) {
            val nodes = root.findAccessibilityNodeInfosByViewId(id)
            if (nodes != null) {
                for (n in nodes) if (n.isVisibleToUser) return n
            }
        }
        return find(root, 0) { n ->
            n.isClickable && (n.contentDescription?.toString()?.trim()?.lowercase(Locale.ROOT) in SEND_LABELS)
        }
    }

    private fun hasInvalidNumberDialog(root: AccessibilityNodeInfo): Boolean {
        return find(root, 0) { n ->
            val s = n.text?.toString()?.lowercase(Locale.ROOT)
            s != null && INVALID_HINTS.any { s.contains(it) }
        } != null
    }

    private fun find(
        node: AccessibilityNodeInfo?,
        depth: Int,
        match: (AccessibilityNodeInfo) -> Boolean
    ): AccessibilityNodeInfo? {
        if (node == null || depth > 25) return null
        if (match(node)) return node
        for (i in 0 until node.childCount) {
            val found = find(node.getChild(i), depth + 1, match)
            if (found != null) return found
        }
        return null
    }

    private fun finish(t: Task, outcome: Outcome) {
        if (current !== t) return
        current = null
        // Leave the chat (or the dialog) so the phone goes back to what the user was doing.
        if (outcome != Outcome.FAILED) performGlobalAction(GLOBAL_ACTION_BACK)
        try {
            t.onDone(outcome)
        } catch (_: Exception) {
        }
        main.postDelayed({ startNext() }, 1500)
    }
}
