package com.spendora.spendora

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Host activity, and home to the two channels that genuinely cannot leave it.
 *
 * `configureFlutterEngine` runs for this activity's FlutterEngine and for no
 * other, which makes it the wrong place for anything a background isolate needs
 * — see `packages/spendora_sms`, where the SMS channel now lives after that
 * lesson. What is left here is activity-bound by nature: the share channel
 * answers from the intent that started *this* activity, and the security
 * channel sets a flag on *this* window. Neither means anything without one.
 */
class MainActivity : FlutterActivity() {
    private val SHARE_CHANNEL = "com.spendora/share"
    private val SECURITY_CHANNEL = "com.spendora/security"

    private var pendingSharedText: String? = null
    private var isSecureModeEnabled = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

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
}
