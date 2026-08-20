package com.spendora.spendora_sms

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.provider.Telephony
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry

/**
 * Reads the Android SMS inbox for Spendora.
 *
 * ## Why this is a plugin and not `MainActivity`
 *
 * This handler used to live in `MainActivity.configureFlutterEngine`, which
 * runs for the activity's FlutterEngine and for nothing else. Spendora's hourly
 * sweep runs in WorkManager's own headless engine, populated solely by
 * `GeneratedPluginRegistrant` -- so on that engine the channel did not exist,
 * `checkPermission` threw `MissingPluginException`, `SmsPermissionService`
 * mapped that to `unknown`, `SmsInboxReader.isEnabled` read `unknown` as "not
 * granted", and the sweep reported a clean run over an empty inbox. Byte for
 * byte the same as a user who never granted READ_SMS, forever, with no error
 * anywhere to find. A plugin's [onAttachedToEngine] runs on *every* engine, so
 * moving the handler here is the whole fix.
 *
 * `DartPluginRegistrant.ensureInitialized()` does not help: it registers the
 * Dart halves of federated plugins, not channels an app declares by hand.
 *
 * ## The Context/Activity split
 *
 * Four of the six methods need only a [Context] and are therefore answerable in
 * the background isolate -- `checkPermission`, `readMessages`, `countMessages`
 * and `openAppSettings`. Two genuinely need an [Activity]: `requestPermission`
 * (the system dialog is hosted by one) and `shouldShowRationale`. With no
 * activity attached those two report a `NO_ACTIVITY` platform error, which the
 * Dart side already reads as "not granted" and "no rationale" respectively --
 * see the note at each call site. Nothing new was invented for them, because
 * the background isolate has no user to ask and no screen to ask on.
 *
 * ## The wire protocol is frozen
 *
 * The channel name, method names, argument keys and return shapes are exactly
 * what `MainActivity` served, because `SmsPermissionService` and
 * `SmsInboxReader` were deliberately left untouched by this move. A silent
 * change to the query or to the returned map would corrupt ingestion in a way
 * no Dart test can see.
 */
class SpendoraSmsPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodCallHandler,
    PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    /** Non-null only while an activity is attached -- never during a sweep. */
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null

    /**
     * The reply owed to an in-flight `requestPermission`, held until Android
     * calls back. A second request overwrites it rather than completing it,
     * matching the activity implementation this replaced: dropping the earlier
     * reply leaves one Dart future hanging, whereas answering it twice would
     * kill the engine with "reply already submitted".
     */
    private var pendingPermissionResult: Result? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    // -----------------------------------------------------------------------
    // ActivityAware
    // -----------------------------------------------------------------------

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    private fun detachActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    // -----------------------------------------------------------------------
    // Method dispatch
    // -----------------------------------------------------------------------

    override fun onMethodCall(
        call: MethodCall,
        result: Result
    ) {
        when (call.method) {
            "checkPermission" -> {
                result.success(checkSmsPermissionStatus())
            }
            "requestPermission" -> {
                val host = activity
                if (host == null) {
                    // Dart turns this PlatformException into
                    // SmsPermissionStatus.denied, which is the honest answer:
                    // no permission was obtained. Reporting "not implemented"
                    // instead would yield `unknown` and so reinstate exactly
                    // the ambiguity this change exists to remove.
                    result.error(
                        NO_ACTIVITY,
                        "Cannot request READ_SMS with no activity attached",
                        null
                    )
                    return
                }
                requestSmsPermission(host, result)
            }
            "shouldShowRationale" -> {
                val host = activity
                if (host == null) {
                    // Dart turns this into `false`. Correct and not merely
                    // convenient: a rationale is a screen, and there is no
                    // screen here. Sent as an error rather than a plain `false`
                    // so that "Android says no rationale is needed" stays
                    // distinguishable from "we were in no position to ask".
                    result.error(
                        NO_ACTIVITY,
                        "Cannot query the READ_SMS rationale with no activity attached",
                        null
                    )
                    return
                }
                result.success(shouldShowSmsRationale(host))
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

    // -----------------------------------------------------------------------
    // Permission
    // -----------------------------------------------------------------------

    private fun hasSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_SMS
        ) == PackageManager.PERMISSION_GRANTED
    }

    /**
     * The one call the hourly sweep exists to make.
     *
     * `checkSelfPermission` takes a [Context], so "granted" -- the only answer
     * the sweep acts on -- is fully answerable with no activity. The rationale
     * branch is not, and off the activity it is simply skipped: the two answers
     * left, `denied` and `permanentlyDenied`, both mean "not granted", and
     * nothing in the background ever tells them apart.
     */
    private fun checkSmsPermissionStatus(): String {
        val host = activity
        return when {
            hasSmsPermission() -> "granted"
            host != null && shouldShowSmsRationale(host) -> "denied"
            else -> {
                // First time asking or permanently denied
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val previouslyDenied = prefs.getBoolean(PREF_DENIED, false)
                if (previouslyDenied) "permanentlyDenied" else "denied"
            }
        }
    }

    private fun shouldShowSmsRationale(host: Activity): Boolean {
        return ActivityCompat.shouldShowRequestPermissionRationale(
            host,
            Manifest.permission.READ_SMS
        )
    }

    private fun requestSmsPermission(
        host: Activity,
        result: Result
    ) {
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            host,
            arrayOf(Manifest.permission.READ_SMS),
            SMS_PERMISSION_REQUEST_CODE
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != SMS_PERMISSION_REQUEST_CODE) return false

        val result = pendingPermissionResult
        pendingPermissionResult = null

        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            result?.success("granted")
        } else {
            // Mark that we've been denied at least once
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(PREF_DENIED, true)
                .apply()

            val host = activity
            val stillAskable = host != null && shouldShowSmsRationale(host)
            result?.success(if (stillAskable) "denied" else "permanentlyDenied")
        }
        return true
    }

    /**
     * Android refuses `startActivity` from a non-activity context without
     * [Intent.FLAG_ACTIVITY_NEW_TASK], so the flag is added only on that path.
     * From the activity the intent is launched exactly as it was before, in the
     * app's own task, because a stray NEW_TASK there would strand the settings
     * screen outside the back stack the user came from.
     */
    private fun openAppSettings() {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", context.packageName, null)
        }
        val host = activity
        if (host != null) {
            host.startActivity(intent)
        } else {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        }
    }

    // -----------------------------------------------------------------------
    // Inbox reads -- Context only, and the reason a sweep has anything to do
    // -----------------------------------------------------------------------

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

        val cursor = context.contentResolver.query(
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

        val cursor = context.contentResolver.query(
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

    private companion object {
        /**
         * Frozen. `SmsPermissionService` and `SmsInboxReader` hardcode it, and
         * so does the reachability probe in `scan_task.dart`.
         */
        const val CHANNEL = "com.spendora/sms"

        /** Error code for the two methods that cannot answer without a screen. */
        const val NO_ACTIVITY = "NO_ACTIVITY"

        /**
         * The activity wrote "have we been denied before" here, and that answer
         * is what separates `denied` from `permanentlyDenied`. Keeping the same
         * file and key means an install upgrading into this build does not
         * forget what it already knew about the user.
         */
        const val PREFS_NAME = "spendora_prefs"
        const val PREF_DENIED = "sms_permission_denied"

        const val SMS_PERMISSION_REQUEST_CODE = 1001
    }
}
