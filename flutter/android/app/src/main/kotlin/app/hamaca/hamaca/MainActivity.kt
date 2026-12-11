package app.hamaca.hamaca

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the Flutter app and the Android side of the `relay/push` channel (RE528): the same
 * channel name and methods as ios/Runner/AppDelegate.swift, backed by native FCM.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null

    /** The push the app was cold-started from; handed to Dart once, then cleared. */
    private var launchNotification: Map<String, String>? = null

    /** The `requestPermissionAndToken` call waiting on the POST_NOTIFICATIONS dialog. */
    private var pendingPermission: MethodChannel.Result? = null

    private val prefs by lazy { getSharedPreferences(PREFS, Context.MODE_PRIVATE) }

    override fun onCreate(savedInstanceState: Bundle?) {
        // A relaunch from Recents replays the original intent; it is not a fresh tap.
        val fromHistory = (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (savedInstanceState == null && !fromHistory) {
            launchNotification = PushNotifications.payload(intent)
        }
        super.onCreate(savedInstanceState)
        PushNotifications.ensureChannel(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "relay/push").apply {
                setMethodCallHandler(::onMethodCall)
            }
    }

    /** A tap while the app is running: `launchMode="singleTop"` delivers it here. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        PushNotifications.payload(intent)?.let { channel?.invokeMethod("onNotificationTap", it) }
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestPermissionAndToken" -> requestPermissionAndToken(result)
            "tokenIfAuthorized" ->
                if (authorizationStatus() == AUTHORIZED) fetchToken(result) else result.success(null)
            "authorizationStatus" -> result.success(authorizationStatus())
            "initialNotification" -> {
                result.success(launchNotification)
                launchNotification = null
            }
            "primingDeferredAt" ->
                result.success(
                    if (prefs.contains(PRIMING_DEFERRED_AT)) prefs.getLong(PRIMING_DEFERRED_AT, 0) else null,
                )
            "setPrimingDeferredAt" -> {
                val epochMs = (call.argument<Any>("epochMs") as? Number)?.toLong()
                if (epochMs == null) {
                    result.error("bad_args", "epochMs is required", null)
                } else {
                    prefs.edit().putLong(PRIMING_DEFERRED_AT, epochMs).apply()
                    result.success(null)
                }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * `"authorized"` when notifications would show; `"notDetermined"` on API 33+ while the
     * runtime permission has never been asked for; `"denied"` otherwise. Below 33 the permission
     * is implicit, so only the user's app-level notification switch matters.
     */
    private fun authorizationStatus(): String =
        when {
            PushNotifications.canNotify(this) -> AUTHORIZED
            needsRuntimePermission() && !prefs.getBoolean(PERMISSION_REQUESTED, false) -> NOT_DETERMINED
            else -> DENIED
        }

    private fun needsRuntimePermission(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED

    private fun requestPermissionAndToken(result: MethodChannel.Result) {
        if (!needsRuntimePermission()) {
            if (PushNotifications.canNotify(this)) fetchToken(result) else result.success(null)
            return
        }
        if (pendingPermission != null) {
            result.error("in_progress", "a permission request is already showing", null)
            return
        }
        pendingPermission = result
        prefs.edit().putBoolean(PERMISSION_REQUESTED, true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST_CODE) return
        // Take the pending result before completing it: a channel Result may complete only once.
        val result = pendingPermission ?: return
        pendingPermission = null
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (granted && PushNotifications.canNotify(this)) fetchToken(result) else result.success(null)
    }

    /** The FCM registration token, or null without Firebase (no google-services.json). */
    private fun fetchToken(result: MethodChannel.Result) {
        if (!PushNotifications.firebaseReady(this)) {
            result.success(null)
            return
        }
        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
            result.success(if (task.isSuccessful) task.result else null)
        }
    }

    private companion object {
        const val PREFS = "relay.push"

        /** Mirrors the iOS UserDefaults key of the same name. */
        const val PRIMING_DEFERRED_AT = "relay.push.primingDeferredAt"
        const val PERMISSION_REQUESTED = "relay.push.permissionRequested"
        const val PERMISSION_REQUEST_CODE = 528

        const val AUTHORIZED = "authorized"
        const val DENIED = "denied"
        const val NOT_DETERMINED = "notDetermined"
    }
}
