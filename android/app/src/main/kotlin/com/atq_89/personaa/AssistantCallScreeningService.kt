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
        if (number.isNotEmpty()) {
            val prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            val arr = JSONArray(prefs.getString(KEY_QUEUE, "[]") ?: "[]")
            val ts = System.currentTimeMillis()
            val item = JSONObject().apply {
                put("caller_number", number)
                put("call_sid", "screened_${number.hashCode()}_$ts")
            }
            arr.put(item)
            prefs.edit().putString(KEY_QUEUE, arr.toString()).apply()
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
