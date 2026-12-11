package app.hamaca.hamaca

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.firebase.FirebaseApp

/**
 * The Android half of push (RE528): the notification channel, the payload keys the Dart tap
 * handler reads, and the foreground notification. Background pushes never come through here —
 * the system draws those from the FCM `notification` block and the manifest defaults.
 */
object PushNotifications {
    /**
     * The one Android spelling of the channel the server posts on
     * (`Hamaca.Push.android_notification()["channel_id"]`, pinned by
     * test/hamaca/push/android_resources_test.exs).
     */
    const val CHANNEL_ID = "needs_you"

    /** The FCM `data` keys a tap hands to Dart; FCM's own `google.*` extras are ignored. */
    private val PAYLOAD_KEYS = listOf("card_ref", "board_slug", "kind")

    /** Creates the "Needs you" channel. Idempotent: re-creating an existing channel is a no-op. */
    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(CHANNEL_ID, "Needs you", NotificationManager.IMPORTANCE_HIGH)
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    /** False when there is no `google-services.json`, so no FirebaseApp and no FCM token. */
    fun firebaseReady(context: Context): Boolean = FirebaseApp.getApps(context).isNotEmpty()

    /** The tap payload carried by a launch/new intent, or null when it isn't from a push. */
    fun payload(intent: Intent?): Map<String, String>? = payload { key -> intent?.getStringExtra(key) }

    /** The tap payload of an FCM message's `data`, or null when it names no card. */
    fun payload(data: Map<String, String>): Map<String, String>? = payload { key -> data[key] }

    private fun payload(get: (String) -> String?): Map<String, String>? {
        if (get("card_ref") == null) return null
        return PAYLOAD_KEYS.mapNotNull { key -> get(key)?.let { key to it } }.toMap()
    }

    /** Whether a notification posted now would be shown. */
    fun canNotify(context: Context): Boolean {
        val granted =
            Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        return granted && NotificationManagerCompat.from(context).areNotificationsEnabled()
    }

    /**
     * Shows a push that arrived while the app was in the foreground, drawn like the system draws
     * a background one: the white silhouette tinted brand blue, the server's title and body
     * unchanged, and a tap that opens MainActivity with the payload as extras.
     */
    fun show(context: Context, title: String?, body: String?, payload: Map<String, String>) {
        if (!canNotify(context)) return
        ensureChannel(context)

        val cardRef = payload.getValue("card_ref")
        val intent =
            Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                payload.forEach { (key, value) -> putExtra(key, value) }
            }
        // One PendingIntent and one notification per card, so pushes for different cards
        // neither overwrite each other's extras nor collapse; a newer one for the same card
        // replaces the old.
        val requestCode = cardRef.hashCode()
        val tap =
            PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )

        val notification =
            NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_hamaca)
                .setColor(ContextCompat.getColor(context, R.color.hamaca_blue))
                .setContentTitle(title)
                .setContentText(body)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setAutoCancel(true)
                .setContentIntent(tap)
                .build()

        try {
            NotificationManagerCompat.from(context).notify(requestCode, notification)
        } catch (e: SecurityException) {
            // The permission was revoked between canNotify and notify; push is best-effort.
        }
    }
}
