package org.vehicoule.playback

import android.content.pm.ApplicationInfo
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
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import java.util.concurrent.CancellationException
import org.vehicoule.VehicouleApplication
import org.vehicoule.ffi.VehicouleHostInterface

/** Owns playback independently of the test activity and exposes Android's system controls. */
@UnstableApi
class VehicoulePlaybackService : MediaSessionService() {
    private val app get() = application as VehicouleApplication
    private val ready = SettableFuture.create<VehicouleHostInterface>()
    private lateinit var player: ExoPlayer
    private var bridge: Media3PlayerBridge? = null
    private var session: MediaSession? = null
    @Volatile private var destroyed = false

    override fun onCreate() {
        super.onCreate()
        player = ExoPlayer.Builder(this)
            .setAudioAttributes(AudioAttributes.DEFAULT, true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        session = MediaSession.Builder(this, SessionPlayer(player))
            .setCallback(SessionCallback())
            .build()
        val openHost = app.playbackExecutor.submit<VehicouleHostInterface> { app.host }
        openHost.addListener({
            if (session != null) {
                val host = try {
                    openHost.get()
                } catch (error: Exception) {
                    Log.e(TAG, "Could not open the native playback host", error)
                    ready.setException(error)
                    stopSelf()
                    return@addListener
                }
                bridge = Media3PlayerBridge(host, player).also { host.attachPlayerBridge(it) }
                app.playbackGeneration = Any()
                ready.set(host)
            }
        }, mainExecutor)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        session.takeIf { canControl(controllerInfo) }

    override fun onDestroy() {
        destroyed = true
        app.playbackGeneration = null
        val currentSession = session
        session = null
        currentSession?.release()
        val currentBridge = bridge
        if (currentBridge != null) {
            currentBridge.close()
            val host = ready.get()
            host.detachPlayerBridge()
            // Close reports the final playhead. Suspend after queued transport commands and
            // before a new service can attach its bridge.
            app.playbackExecutor.execute {
                runCatching { host.playbackSuspend() }
                    .onSuccess {
                        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                            Log.d(TAG, "Playback checkpoint committed")
                        }
                    }
                    .onFailure { Log.w(TAG, "Could not suspend native playback", it) }
            }
        } else {
            ready.cancel(false)
        }
        player.release()
        super.onDestroy()
    }

    private inner class SessionPlayer(player: Player) : ForwardingSimpleBasePlayer(player) {
        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> =
            command { if (playWhenReady) playbackPlay() else playbackPause() }

        override fun handleStop(): ListenableFuture<*> = command { playbackStop() }

        override fun handleSeek(
            mediaItemIndex: Int,
            positionMs: Long,
            seekCommand: Int,
        ): ListenableFuture<*> {
            val loadId = this@VehicoulePlaybackService.player.currentMediaItem?.mediaId?.toULongOrNull()
                ?: return Futures.immediateVoidFuture()
            val position = if (positionMs == C.TIME_UNSET) 0L else positionMs
            return command { playbackSeekForLoad(loadId, position.coerceAtLeast(0).toULong()) }
        }

        private fun command(action: VehicouleHostInterface.() -> Unit): ListenableFuture<*> =
            Futures.transform(
                Futures.nonCancellationPropagating(ready),
                { host ->
                    if (destroyed) throw CancellationException("Playback service closed")
                    host.action()
                },
                app.playbackExecutor,
            )
    }

    private inner class SessionCallback : MediaSession.Callback {
        override fun onConnectAsync(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): ListenableFuture<MediaSession.ConnectionResult> {
            if (!canControl(controller)) {
                return Futures.immediateFuture(MediaSession.ConnectionResult.reject())
            }
            return Futures.transform(Futures.nonCancellationPropagating(ready), {
                MediaSession.ConnectionResult.AcceptedResultBuilder(session, controller)
                    .setAvailablePlayerCommands(
                        Player.Commands.Builder().addAll(
                            Player.COMMAND_PLAY_PAUSE,
                            Player.COMMAND_STOP,
                            Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
                            Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
                            Player.COMMAND_GET_TIMELINE,
                            Player.COMMAND_GET_METADATA,
                        ).build(),
                    ).build()
            }, mainExecutor)
        }
    }

    private companion object {
        const val TAG = "VehicoulePlayback"

        fun canControl(controller: MediaSession.ControllerInfo): Boolean =
            controller.uid == Process.myUid() || controller.isTrusted
    }
}
