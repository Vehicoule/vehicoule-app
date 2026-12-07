package org.vehicoule.playback

import android.app.PendingIntent
import android.content.Intent
import android.os.Process
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ForwardingSimpleBasePlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.Executors
import org.vehicoule.MainActivity
import org.vehicoule.VehicouleApplication
import org.vehicoule.ffi.VehicouleHostInterface

/** Owns playback independently of the test activity and exposes Android's system controls. */
@UnstableApi
class VehicoulePlaybackService : MediaSessionService() {
    private lateinit var host: VehicouleHostInterface
    private lateinit var player: ExoPlayer
    private lateinit var bridge: Media3PlayerBridge
    private var session: MediaSession? = null
    private val transport = MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor())

    override fun onCreate() {
        super.onCreate()
        try {
            host = (application as VehicouleApplication).host
        } catch (error: Exception) {
            Log.e(TAG, "Could not open the native playback host", error)
            stopSelf()
            return
        } catch (error: LinkageError) {
            Log.e(TAG, "Could not load the native playback host", error)
            stopSelf()
            return
        }
        player = ExoPlayer.Builder(this)
            .setAudioAttributes(AudioAttributes.DEFAULT, true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        bridge = Media3PlayerBridge(host, player)
        host.attachPlayerBridge(bridge)
        val activity = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        session = MediaSession.Builder(this, SessionPlayer(player))
            .setCallback(SessionCallback())
            .setSessionActivity(activity)
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        session.takeIf { canControl(controllerInfo) }

    override fun onDestroy() {
        session?.release()
        transport.shutdownNow()
        if (::bridge.isInitialized) {
            bridge.close()
            host.detachPlayerBridge()
            runCatching { host.playbackStop() }
                .onFailure { Log.w(TAG, "Could not stop the native coordinator", it) }
        }
        if (::player.isInitialized) player.release()
        super.onDestroy()
    }

    private inner class SessionPlayer(player: Player) : ForwardingSimpleBasePlayer(player) {
        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> =
            transport.submit {
                if (playWhenReady) host.playbackPlay() else host.playbackPause()
            }

        override fun handleStop(): ListenableFuture<*> = transport.submit { host.playbackStop() }

        override fun handleSeek(
            mediaItemIndex: Int,
            positionMs: Long,
            seekCommand: Int,
        ): ListenableFuture<*> = transport.submit {
            val position = if (positionMs == C.TIME_UNSET) 0L else positionMs
            host.playbackSeek(position.coerceAtLeast(0).toULong())
        }
    }

    private class SessionCallback : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            if (!canControl(controller)) return MediaSession.ConnectionResult.reject()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session, controller)
                .setAvailablePlayerCommands(
                    Player.Commands.Builder().addAll(
                        Player.COMMAND_PLAY_PAUSE,
                        Player.COMMAND_STOP,
                        Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
                        Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
                        Player.COMMAND_GET_TIMELINE,
                        Player.COMMAND_GET_METADATA,
                        Player.COMMAND_GET_TRACKS,
                    ).build(),
                ).build()
        }
    }

    private companion object {
        const val TAG = "VehicoulePlayback"

        fun canControl(controller: MediaSession.ControllerInfo): Boolean =
            controller.uid == Process.myUid() || controller.isTrusted
    }
}
