package com.spendora.spendora

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.provider.Telephony
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val SMS_CHANNEL = "com.spendora/sms"
    private val SHARE_CHANNEL = "com.spendora/share"
    private val SECURITY_CHANNEL = "com.spendora/security"
    private val SMS_PERMISSION_REQUEST_CODE = 1001

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingSharedText: String? = null
    private var isSecureModeEnabled = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // SMS Method Channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SMS_CHANNEL)
            .setMethodCallHandler { call, result ->
                handleSmsMethodCall(call, result)
            }

        // Share Intent Method Channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                handleShareMethodCall(call, result)
            }

        // Security Method Channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURITY_CHANNEL)
            .setMethodCallHandler { call, result ->
                handleSecurityMethodCall(call, result)
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleShareIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShareIntent(intent)
    }

    private fun handleShareIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_SEND && intent.type == "text/plain") {
            pendingSharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
        }
    }

    private fun handleSmsMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "checkPermission" -> {
                result.success(checkSmsPermissionStatus())
            }
            "requestPermission" -> {
                requestSmsPermission(result)
            }
            "shouldShowRationale" -> {
                result.success(shouldShowSmsRationale())
            }
            "openAppSettings" -> {
                openAppSettings()
                result.success(true)
            }
            "readMessages" -> {
                if (!hasSmsPermission()) {
                    result.error("PERMISSION_DENIED", "SMS permission not granted", null)
                    return
                }
                val query = parseSmsQuery(call)
                val messages = readSmsMessages(query)
                result.success(messages)
            }
            "countMessages" -> {
                if (!hasSmsPermission()) {
                    result.error("PERMISSION_DENIED", "SMS permission not granted", null)
                    return
                }
                val query = parseSmsQuery(call)
                val count = countSmsMessages(query)
                result.success(count)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleShareMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getInitialText" -> {
                val text = pendingSharedText
                pendingSharedText = null
                result.success(text)
            }
            "clearPendingText" -> {
                pendingSharedText = null
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleSecurityMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "enableSecureMode" -> {
                enableSecureMode()
                result.success(true)
            }
            "disableSecureMode" -> {
                disableSecureMode()
                result.success(true)
            }
            "isSecureModeEnabled" -> {
                result.success(isSecureModeEnabled)
            }
            else -> result.notImplemented()
        }
    }

    private fun enableSecureMode() {
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        isSecureModeEnabled = true
    }

    private fun disableSecureMode() {
        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        isSecureModeEnabled = false
    }

    private fun hasSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_SMS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun checkSmsPermissionStatus(): String {
        return when {
            hasSmsPermission() -> "granted"
            shouldShowSmsRationale() -> "denied"
            else -> {
                // First time asking or permanently denied
                val prefs = getSharedPreferences("spendora_prefs", MODE_PRIVATE)
                val previouslyDenied = prefs.getBoolean("sms_permission_denied", false)
                if (previouslyDenied) "permanentlyDenied" else "denied"
            }
        }
    }

    private fun shouldShowSmsRationale(): Boolean {
        return ActivityCompat.shouldShowRequestPermissionRationale(
            this,
            Manifest.permission.READ_SMS
        )
    }

    private fun requestSmsPermission(result: MethodChannel.Result) {
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.READ_SMS),
            SMS_PERMISSION_REQUEST_CODE
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)

        if (requestCode == SMS_PERMISSION_REQUEST_CODE) {
            val result = pendingPermissionResult
            pendingPermissionResult = null

            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                result?.success("granted")
            } else {
                // Mark that we've been denied at least once
                getSharedPreferences("spendora_prefs", MODE_PRIVATE)
                    .edit()
                    .putBoolean("sms_permission_denied", true)
                    .apply()

                result?.success(if (shouldShowSmsRationale()) "denied" else "permanentlyDenied")
            }
        }
    }

    private fun openAppSettings() {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", packageName, null)
        }
        startActivity(intent)
    }

    private data class SmsQuery(
        val senders: List<String>,
        val afterMillis: Long?,
        val beforeMillis: Long?,
        val limit: Int,
        val offset: Int,
        val unreadOnly: Boolean
    )

    @Suppress("UNCHECKED_CAST")
    private fun parseSmsQuery(call: MethodCall): SmsQuery {
        return SmsQuery(
            senders = (call.argument<List<String>>("senders") ?: emptyList()),
            afterMillis = call.argument<Long>("afterMillis"),
            beforeMillis = call.argument<Long>("beforeMillis"),
            limit = call.argument<Int>("limit") ?: 100,
            offset = call.argument<Int>("offset") ?: 0,
            unreadOnly = call.argument<Boolean>("unreadOnly") ?: false
        )
    }

    private fun readSmsMessages(query: SmsQuery): List<Map<String, Any?>> {
        val messages = mutableListOf<Map<String, Any?>>()

        val selection = buildSelection(query)
        val selectionArgs = buildSelectionArgs(query)

        val cursor = contentResolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.READ,
                Telephony.Sms.SUBSCRIPTION_ID
            ),
            selection,
            selectionArgs,
            "${Telephony.Sms.DATE} DESC LIMIT ${query.limit} OFFSET ${query.offset}"
        )

        cursor?.use {
            while (it.moveToNext()) {
                val id = it.getInt(it.getColumnIndexOrThrow(Telephony.Sms._ID))
                val address = it.getString(it.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)) ?: ""
                val body = it.getString(it.getColumnIndexOrThrow(Telephony.Sms.BODY)) ?: ""
                val date = it.getLong(it.getColumnIndexOrThrow(Telephony.Sms.DATE))
                val read = it.getInt(it.getColumnIndexOrThrow(Telephony.Sms.READ)) == 1
                val subscriptionId = try {
                    it.getInt(it.getColumnIndexOrThrow(Telephony.Sms.SUBSCRIPTION_ID))
                } catch (e: Exception) {
                    null
                }

                messages.add(
                    mapOf(
                        "id" to id,
                        "address" to address,
                        "body" to body,
                        "dateReceived" to date,
                        "isRead" to read,
                        "simSlot" to subscriptionId
                    )
                )
            }
        }

        return messages
    }

    private fun countSmsMessages(query: SmsQuery): Int {
        val selection = buildSelection(query)
        val selectionArgs = buildSelectionArgs(query)

        val cursor = contentResolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf("COUNT(*) as count"),
            selection,
            selectionArgs,
            null
        )

        return cursor?.use {
            if (it.moveToFirst()) it.getInt(0) else 0
        } ?: 0
    }

    private fun buildSelection(query: SmsQuery): String? {
        val conditions = mutableListOf<String>()

        if (query.senders.isNotEmpty()) {
            val senderPlaceholders = query.senders.joinToString(",") { "?" }
            conditions.add("${Telephony.Sms.ADDRESS} IN ($senderPlaceholders)")
        }

        if (query.afterMillis != null) {
            conditions.add("${Telephony.Sms.DATE} > ?")
        }

        if (query.beforeMillis != null) {
            conditions.add("${Telephony.Sms.DATE} < ?")
        }

        if (query.unreadOnly) {
            conditions.add("${Telephony.Sms.READ} = 0")
        }

        return if (conditions.isEmpty()) null else conditions.joinToString(" AND ")
    }

    private fun buildSelectionArgs(query: SmsQuery): Array<String>? {
        val args = mutableListOf<String>()

        args.addAll(query.senders)

        if (query.afterMillis != null) {
            args.add(query.afterMillis.toString())
        }

        if (query.beforeMillis != null) {
            args.add(query.beforeMillis.toString())
        }

        return if (args.isEmpty()) null else args.toTypedArray()
    }
}
