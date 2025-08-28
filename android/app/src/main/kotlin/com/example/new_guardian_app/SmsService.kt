package com.example.new_guardian_app

import android.app.Activity
import android.content.pm.PackageManager
import android.telephony.SmsManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class SmsService(private val activity: Activity, private val flutterEngine: FlutterEngine) {
    private val channel = "the_guardian_app/sms"
    private val smsManager: SmsManager = SmsManager.getDefault()
    private val SMS_PERMISSION_REQUEST_CODE = 123

    init {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel).setMethodCallHandler { call, result ->
            when (call.method) {
                "sendSMS" -> {
                    val phoneNumber = call.argument<String>("phoneNumber")
                    val message = call.argument<String>("message")
                    if (phoneNumber != null && message != null) {
                        sendSMS(phoneNumber, message, result)
                    } else {
                        result.error("INVALID_ARGUMENTS", "Phone number or message is null", null)
                    }
                }
                "checkSmsPermission" -> {
                    checkSmsPermission(result)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun checkSmsPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(activity, android.Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
        } else {
            result.success(false)
        }
    }

    private fun sendSMS(phoneNumber: String, message: String, result: MethodChannel.Result) {
        try {
            // Check if we have SMS permission
            if (ContextCompat.checkSelfPermission(activity, android.Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
                result.error("PERMISSION_DENIED", "SMS permission not granted", null)
                return
            }

            // Remove any non-digit characters except +
            val cleanNumber = phoneNumber.replace("[^+0-9]".toRegex(), "")
            
            // Split long messages
            val parts = smsManager.divideMessage(message)
            
            smsManager.sendMultipartTextMessage(
                cleanNumber,
                null,
                parts,
                null,
                null
            )
            
            result.success("SMS sent successfully")
        } catch (e: Exception) {
            result.error("SMS_FAILED", "Failed to send SMS: ${e.message}", null)
        }
    }

    // Call this from your MainActivity to handle permission results
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode == SMS_PERMISSION_REQUEST_CODE) {
            return grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        }
        return false
    }
}