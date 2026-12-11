package com.atq_89.personaa

import android.content.Context
import android.os.Build
import android.telecom.Call
import android.telecom.CallScreeningService
import androidx.annotation.RequiresApi
import org.json.JSONArray
import org.json.JSONObject

@RequiresApi(Build.VERSION_CODES.Q)
class AssistantCallScreeningService : CallScreeningService() {
    companion object {
        private const val PREFS_NAME = "pa_call_queue"
        private const val KEY_QUEUE = "pending_calls"

        fun drainQueue(context: Context): String {
            val prefs = context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            val data = prefs.getString(KEY_QUEUE, "[]") ?: "[]"
            prefs.edit().putString(KEY_QUEUE, "[]").apply()
            return data
        }
    }

    override fun onScreenCall(callDetails: Call.Details) {
        val number = callDetails.handle?.schemeSpecificPart?.trim() ?: ""
        val incoming = callDetails.callDirection != Call.Details.DIRECTION_OUTGOING
        if (number.isNotEmpty() && incoming) {
            try {
                val prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
                val arr = try {
                    JSONArray(prefs.getString(KEY_QUEUE, "[]") ?: "[]")
                } catch (_: Exception) {
                    JSONArray()
                }
                val ts = System.currentTimeMillis()
                val item = JSONObject().apply {
                    put("caller_number", number)
                    put("call_sid", "screened_${number.hashCode()}_$ts")
                }
                arr.put(item)
                val keep = if (arr.length() > 200) {
                    val k = JSONArray()
                    for (i in (arr.length() - 200) until arr.length()) k.put(arr.get(i))
                    k
                } else {
                    arr
                }
                prefs.edit().putString(KEY_QUEUE, keep.toString()).apply()
            } catch (_: Exception) {
            }
        }

        val response = CallResponse.Builder()
            .setDisallowCall(false)
            .setRejectCall(false)
            .setSilenceCall(false)
            .setSkipCallLog(false)
            .setSkipNotification(false)
            .build()
        respondToCall(callDetails, response)
    }
}
