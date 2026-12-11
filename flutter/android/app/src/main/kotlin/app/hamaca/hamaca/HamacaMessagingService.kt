package app.hamaca.hamaca

import android.util.Log
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Receives FCM messages while the app is in the foreground (RE528). The system does not show
 * those, so this draws them; background and killed-app pushes are drawn by the system and never
 * reach here.
 */
class HamacaMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        val payload = PushNotifications.payload(message.data) ?: return
        val notification = message.notification ?: return
        PushNotifications.show(this, notification.title, notification.body, payload)
    }

    /**
     * Only logged: Dart's `registerIfAuthorized()` re-registers the current token every time the
     * session becomes signed in, which includes every launch that restores one.
     */
    override fun onNewToken(token: String) {
        Log.i("HamacaPush", "FCM token refreshed; registered on next sign-in")
    }
}
