package org.vehicoule.flutter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.session.MediaSession
import android.os.Build
import android.os.IBinder

/**
 * Lightweight mediaPlayback foreground service anchoring [BloodAudioBridge]
 * while the activity is backgrounded in Blood Core mode.
 *
 * Pure Android SDK with zero extra dependencies; never started in the default
 * Rust/Pigeon host mode.
 */
class BloodAudioService : Service() {

    companion object {
        const val CHANNEL_ID = "vehicoule_blood_playback"
        const val NOTIFICATION_ID = 7301
        const val EXTRA_SESSION_TOKEN = "vehicoule.blood.session_token"
        const val EXTRA_TITLE = "vehicoule.blood.title"
        const val EXTRA_ARTIST = "vehicoule.blood.artist"
        const val ACTION_STOP = "vehicoule.blood.action.STOP"

        @Volatile
        var foregroundActive: Boolean = false
            private set
    }

    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        manager?.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Vehicoule playback",
                NotificationManager.IMPORTANCE_LOW,
            )
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            foregroundActive = false
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (_: Exception) {
            }
            stopSelf()
            return START_NOT_STICKY
        }

        val token = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(EXTRA_SESSION_TOKEN, MediaSession.Token::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(EXTRA_SESSION_TOKEN)
        }
        val title = intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: "Vehicoule"
        val artist = intent.getStringExtra(EXTRA_ARTIST) ?: ""
        val notification = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(artist)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setStyle(Notification.MediaStyle().setMediaSession(token))
            .setOngoing(true)
            .build()

        // Guard against Android 14-17 background/notification restrictions so
        // foreground promotion failures never crash in-process audio playback.
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            foregroundActive = true
        } catch (_: Exception) {
            foregroundActive = false
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        foregroundActive = false
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
