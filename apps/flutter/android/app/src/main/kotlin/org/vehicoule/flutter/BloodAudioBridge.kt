package org.vehicoule.flutter

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.PI
import kotlin.math.sin

/**
 * Android platform-channel audio output & MediaSession bridge for Blood Core
 * (`org.vehicoule/blood_audio` and `org.vehicoule/blood_audio_events`).
 *
 * Lazily initializes [AudioTrack] and [MediaSession] only when `play` or
 * `updateTrack` is called, keeping zero runtime overhead in default
 * Rust/Pigeon mode.
 */
class BloodAudioBridge(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    AudioManager.OnAudioFocusChangeListener {

    companion object {
        const val METHOD_CHANNEL = "org.vehicoule/blood_audio"
        const val EVENT_CHANNEL = "org.vehicoule/blood_audio_events"

        private const val SAMPLE_RATE = 44100
        private const val CHANNEL_CONFIG = AudioFormat.CHANNEL_OUT_STEREO
        private const val AUDIO_FORMAT = AudioFormat.ENCODING_PCM_16BIT
        private const val SINE_FREQ = 440.0
        private const val SINE_AMPLITUDE = 0.08
        private const val CHUNK_FRAMES = 2048
        private const val SESSION_TAG = "vehicoule-blood-audio"

        private const val STATE_STOPPED = PlaybackState.STATE_STOPPED
        private const val STATE_PAUSED = PlaybackState.STATE_PAUSED
        private const val STATE_PLAYING = PlaybackState.STATE_PLAYING
    }

    private val audioManager: AudioManager by lazy {
        appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    // AudioTrack state (guarded by stateLock).
    private var audioTrack: AudioTrack? = null
    private var streamThread: Thread? = null
    @Volatile
    private var streamRunning = false
    private var playing = false
    private var framesWritten = 0L
    private var positionMs = 0L
    private var seekBaseMs = 0L
    private var seekBaseFrames = 0L
    private var durationMs = 0L
    private var title = ""
    private var artist = ""
    @Volatile
    private var gain = 1.0f

    // MediaSession state (guarded by stateLock).
    private var mediaSession: MediaSession? = null
    private var sessionActive = false

    // Audio focus & foreground service state.
    private var focusRequest: AudioFocusRequest? = null
    private var pausedByTransientFocusLoss = false
    @Volatile
    private var serviceStarted = false

    fun attach(messenger: BinaryMessenger) {
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    // -- EventChannel.StreamHandler --

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    // -- MethodChannel.MethodCallHandler --

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "supportDir" -> result.success(appContext.noBackupFilesDir.absolutePath)
                "play" -> result.success(doPlay(call.arguments as? Map<*, *>))
                "pause" -> result.success(doPause(call.arguments as? Map<*, *>))
                "seek" -> result.success(doSeek(call.arguments as? Map<*, *>))
                "updateTrack" -> result.success(doUpdateTrack(call.arguments as? Map<*, *>))
                "duck" -> result.success(doDuck(call.arguments as? Map<*, *>))
                "status" -> result.success(doStatus())
                "stop" -> result.success(doStop())
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            result.error("blood_audio", error.message, null)
        }
    }

    // -- Audio focus --

    override fun onAudioFocusChange(focusChange: Int) {
        mainHandler.post {
            when (focusChange) {
                AudioManager.AUDIOFOCUS_LOSS -> {
                    synchronized(stateLock) {
                        pausedByTransientFocusLoss = false
                        gain = 0.0f
                    }
                    applyGain()
                    doPauseInternal()
                    stopForegroundService()
                    sendEvent(mapOf("action" to "pause"))
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                    val wasPlaying = synchronized(stateLock) {
                        val active = playing
                        pausedByTransientFocusLoss = active
                        gain = 0.0f
                        active
                    }
                    applyGain()
                    if (wasPlaying) {
                        doPauseInternal()
                        stopForegroundService()
                        sendEvent(mapOf("action" to "pause"))
                    }
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    synchronized(stateLock) { gain = 0.2f }
                    applyGain()
                }
                AudioManager.AUDIOFOCUS_GAIN -> {
                    val shouldResume = synchronized(stateLock) {
                        gain = 1.0f
                        val resume = pausedByTransientFocusLoss
                        pausedByTransientFocusLoss = false
                        resume
                    }
                    applyGain()
                    if (shouldResume) {
                        doPlayInternal()
                        sendEvent(mapOf("action" to "play"))
                    }
                }
            }
        }
    }

    private fun requestFocus(): Boolean {
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setOnAudioFocusChangeListener(this, mainHandler)
            .build()
        val granted = audioManager.requestAudioFocus(request) ==
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        synchronized(stateLock) {
            focusRequest = request
        }
        return granted
    }

    private fun abandonFocus() {
        val request = synchronized(stateLock) {
            val existing = focusRequest
            focusRequest = null
            pausedByTransientFocusLoss = false
            existing
        }
        if (request != null) {
            try {
                audioManager.abandonAudioFocusRequest(request)
            } catch (_: Exception) {
            }
        }
    }

    // -- Foreground service --

    private fun startForegroundService() {
        val (token, currentTitle, currentArtist) = synchronized(stateLock) {
            val session = mediaSession ?: return
            Triple(session.sessionToken, title, artist)
        }
        val intent = Intent(appContext, BloodAudioService::class.java).apply {
            putExtra(BloodAudioService.EXTRA_SESSION_TOKEN, token)
            putExtra(BloodAudioService.EXTRA_TITLE, currentTitle)
            putExtra(BloodAudioService.EXTRA_ARTIST, currentArtist)
        }
        try {
            appContext.startForegroundService(intent)
            serviceStarted = true
        } catch (_: Exception) {
            // Background start restrictions: playback continues in-process.
        }
    }

    private fun stopForegroundService() {
        if (!serviceStarted && !BloodAudioService.foregroundActive) return
        serviceStarted = false
        try {
            appContext.stopService(Intent(appContext, BloodAudioService::class.java))
        } catch (_: Exception) {
        }
    }

    // -- AudioTrack --

    private fun ensureAudioTrackLocked() {
        if (audioTrack != null) return
        val bufferSize = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            CHANNEL_CONFIG,
            AUDIO_FORMAT,
        ).coerceAtLeast(CHUNK_FRAMES * 4)
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(SAMPLE_RATE)
            .setChannelMask(CHANNEL_CONFIG)
            .setEncoding(AUDIO_FORMAT)
            .build()
        audioTrack = AudioTrack.Builder()
            .setAudioAttributes(attributes)
            .setAudioFormat(format)
            .setBufferSizeInBytes(bufferSize)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
            .also { it.setVolume(gain) }
    }

    private fun startStreamThreadLocked() {
        if (streamRunning) return
        val track = audioTrack ?: return
        streamRunning = true
        streamThread = Thread({
            val chunk = ShortArray(CHUNK_FRAMES * 2)
            var phase = 0.0
            val amplitude = (Short.MAX_VALUE * SINE_AMPLITUDE).toInt()
            val step = 2.0 * PI * SINE_FREQ / SAMPLE_RATE
            while (streamRunning) {
                val isPlaying = synchronized(stateLock) { playing }
                if (!isPlaying) {
                    try {
                        Thread.sleep(5)
                    } catch (_: InterruptedException) {
                    }
                    continue
                }
                val currentGain = gain
                for (i in 0 until CHUNK_FRAMES) {
                    val sample = (sin(phase) * amplitude * currentGain).toInt().toShort()
                    chunk[i * 2] = sample
                    chunk[i * 2 + 1] = sample
                    phase += step
                    if (phase > 2.0 * PI) phase -= 2.0 * PI
                }
                val written = try {
                    track.write(chunk, 0, chunk.size)
                } catch (_: IllegalStateException) {
                    break
                }
                if (written > 0) {
                    var reachedEnd = false
                    synchronized(stateLock) {
                        framesWritten += written / 2
                        val elapsedMs = seekBaseMs +
                            (framesWritten - seekBaseFrames) * 1000 / SAMPLE_RATE
                        if (durationMs > 0 && elapsedMs >= durationMs) {
                            positionMs = durationMs
                            playing = false
                            reachedEnd = true
                        } else {
                            positionMs = elapsedMs
                        }
                    }
                    if (reachedEnd) {
                        mainHandler.post {
                            synchronized(stateLock) {
                                try {
                                    audioTrack?.pause()
                                } catch (_: IllegalStateException) {
                                }
                                updatePlaybackStateLocked()
                            }
                            stopForegroundService()
                            sendEvent(mapOf("action" to "ended"))
                        }
                    }
                }
            }
        }, "vehicoule-blood-audio")
        streamThread?.start()
    }

    private fun stopStreamThread() {
        streamRunning = false
        val thread = synchronized(stateLock) {
            val t = streamThread
            streamThread = null
            t
        }
        thread?.let {
            it.interrupt()
            try {
                it.join(500)
            } catch (_: InterruptedException) {
            }
        }
    }

    private fun applyGain() {
        val track = synchronized(stateLock) { audioTrack }
        try {
            track?.setVolume(gain)
        } catch (_: IllegalStateException) {
        }
    }

    // -- MediaSession --

    private fun ensureMediaSessionLocked() {
        if (mediaSession != null) return
        val session = MediaSession(appContext, SESSION_TAG)
        session.setCallback(
            object : MediaSession.Callback() {
                override fun onPlay() {
                    mainHandler.post {
                        doPlayInternal()
                        sendEvent(mapOf("action" to "play"))
                    }
                }

                override fun onPause() {
                    mainHandler.post {
                        doPauseInternal()
                        stopForegroundService()
                        sendEvent(mapOf("action" to "pause"))
                    }
                }

                override fun onSeekTo(pos: Long) {
                    mainHandler.post {
                        val clamped = doSeekInternal(pos)
                        sendEvent(mapOf("action" to "seek", "positionMs" to clamped))
                    }
                }

                override fun onSkipToNext() {
                    mainHandler.post {
                        sendEvent(mapOf("action" to "skip_next"))
                    }
                }

                override fun onSkipToPrevious() {
                    mainHandler.post {
                        sendEvent(mapOf("action" to "skip_previous"))
                    }
                }
            },
            mainHandler,
        )
        mediaSession = session
    }

    private fun updateMetadataLocked() {
        val session = mediaSession ?: return
        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
            .build()
        session.setMetadata(metadata)
    }

    private fun updatePlaybackStateLocked() {
        val session = mediaSession ?: return
        val state = when {
            playing -> STATE_PLAYING
            sessionActive -> STATE_PAUSED
            else -> STATE_STOPPED
        }
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS
        val playbackState = PlaybackState.Builder()
            .setActions(actions)
            .setState(state, positionMs, if (playing) 1.0f else 0.0f)
            .build()
        session.setPlaybackState(playbackState)
    }

    // -- Internal transport controls --

    private fun doPlayInternal() {
        requestFocus()
        synchronized(stateLock) {
            if (playing) return
            ensureAudioTrackLocked()
            ensureMediaSessionLocked()
            playing = true
            sessionActive = true
            mediaSession?.isActive = true
            audioTrack?.play()
            startStreamThreadLocked()
            updateMetadataLocked()
            updatePlaybackStateLocked()
        }
        startForegroundService()
    }

    private fun doPauseInternal() {
        synchronized(stateLock) {
            if (!playing) return
            playing = false
            try {
                audioTrack?.pause()
            } catch (_: IllegalStateException) {
            }
            updatePlaybackStateLocked()
        }
    }

    private fun doSeekInternal(pos: Long): Long {
        synchronized(stateLock) {
            val clamped = clampPositionLocked(pos)
            positionMs = clamped
            seekBaseMs = clamped
            seekBaseFrames = framesWritten
            updatePlaybackStateLocked()
            return clamped
        }
    }

    private fun clampPositionLocked(pos: Long): Long {
        val nonNegative = pos.coerceAtLeast(0L)
        return if (durationMs > 0L) nonNegative.coerceAtMost(durationMs) else nonNegative
    }

    // -- Method implementations --

    private fun doPlay(args: Map<*, *>?): Map<String, Any?> {
        synchronized(stateLock) {
            (args?.get("title") as? String)?.let { title = it }
            (args?.get("artist") as? String)?.let { artist = it }
            (args?.get("durationMs") as? Number)?.toLong()?.let { durationMs = it.coerceAtLeast(0L) }
            (args?.get("positionMs") as? Number)?.toLong()?.let {
                positionMs = clampPositionLocked(it)
                seekBaseMs = positionMs
                seekBaseFrames = framesWritten
            }
            pausedByTransientFocusLoss = false
            gain = 1.0f
        }
        requestFocus()
        synchronized(stateLock) {
            ensureAudioTrackLocked()
            ensureMediaSessionLocked()
            updateMetadataLocked()
            playing = true
            sessionActive = true
            mediaSession?.isActive = true
            audioTrack?.setVolume(gain)
            audioTrack?.play()
            startStreamThreadLocked()
            updatePlaybackStateLocked()
        }
        startForegroundService()
        return statusMap()
    }

    private fun doPause(args: Map<*, *>?): Map<String, Any?> {
        val pos = (args?.get("positionMs") as? Number)?.toLong()
        synchronized(stateLock) {
            if (pos != null) {
                positionMs = clampPositionLocked(pos)
                seekBaseMs = positionMs
                seekBaseFrames = framesWritten
            }
            playing = false
            pausedByTransientFocusLoss = false
            try {
                audioTrack?.pause()
            } catch (_: IllegalStateException) {
            }
            updatePlaybackStateLocked()
        }
        stopForegroundService()
        return statusMap()
    }

    private fun doSeek(args: Map<*, *>?): Map<String, Any?> {
        val pos = (args?.get("positionMs") as? Number)?.toLong() ?: 0L
        val clamped = doSeekInternal(pos)
        return mapOf("positionMs" to clamped)
    }

    private fun doUpdateTrack(args: Map<*, *>?): Map<String, Any?> {
        val isPlaying: Boolean
        synchronized(stateLock) {
            (args?.get("title") as? String)?.let { title = it }
            (args?.get("artist") as? String)?.let { artist = it }
            (args?.get("durationMs") as? Number)?.toLong()?.let { durationMs = it.coerceAtLeast(0L) }
            val nextPos = (args?.get("positionMs") as? Number)?.toLong() ?: 0L
            positionMs = clampPositionLocked(nextPos)
            seekBaseMs = positionMs
            seekBaseFrames = framesWritten
            ensureMediaSessionLocked()
            sessionActive = true
            mediaSession?.isActive = true
            updateMetadataLocked()
            updatePlaybackStateLocked()
            isPlaying = playing
        }
        if (isPlaying) startForegroundService()
        return statusMap()
    }

    private fun doDuck(args: Map<*, *>?): Map<String, Any?> {
        val nextGain = ((args?.get("gain") as? Number)?.toFloat() ?: 1.0f).coerceIn(0.0f, 1.0f)
        synchronized(stateLock) {
            gain = nextGain
        }
        applyGain()
        return statusMap()
    }

    private fun doStatus(): Map<String, Any?> = statusMap()

    private fun doStop(): Map<String, Any?> {
        synchronized(stateLock) {
            playing = false
            sessionActive = false
            positionMs = 0L
            seekBaseMs = 0L
            seekBaseFrames = framesWritten
            pausedByTransientFocusLoss = false
        }
        stopStreamThread()
        synchronized(stateLock) {
            audioTrack?.let { track ->
                try {
                    track.stop()
                } catch (_: Throwable) {
                }
                try {
                    track.release()
                } catch (_: Throwable) {
                }
            }
            audioTrack = null
            updatePlaybackStateLocked()
            mediaSession?.let { session ->
                try {
                    session.isActive = false
                } catch (_: Throwable) {
                }
            }
        }
        stopForegroundService()
        abandonFocus()
        return statusMap()
    }

    private fun statusMap(): Map<String, Any?> {
        synchronized(stateLock) {
            val track = audioTrack
            val playbackState = when {
                playing -> STATE_PLAYING
                sessionActive -> STATE_PAUSED
                else -> STATE_STOPPED
            }
            val nowPlayingTitle = mediaSession?.controller?.metadata
                ?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: ""
            return mapOf(
                "playing" to playing,
                "sessionActive" to sessionActive,
                "playbackState" to playbackState,
                "playState" to (track?.playState ?: AudioTrack.PLAYSTATE_STOPPED),
                "framesWritten" to framesWritten,
                "positionMs" to positionMs,
                "durationMs" to durationMs,
                "gain" to gain.toDouble(),
                "title" to title,
                "artist" to artist,
                "nowPlayingTitle" to nowPlayingTitle,
                "mode" to "tone",
                "foregroundActive" to BloodAudioService.foregroundActive,
            )
        }
    }

    // -- Event delivery --

    private fun sendEvent(event: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post { sink.success(event) }
    }

    // -- Lifecycle --

    fun release() {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null

        synchronized(stateLock) {
            playing = false
            sessionActive = false
        }
        stopStreamThread()
        synchronized(stateLock) {
            audioTrack?.let { track ->
                try {
                    track.stop()
                } catch (_: Throwable) {
                }
                try {
                    track.release()
                } catch (_: Throwable) {
                }
            }
            audioTrack = null
            mediaSession?.let { session ->
                try {
                    session.isActive = false
                } catch (_: Throwable) {
                }
                try {
                    session.release()
                } catch (_: Throwable) {
                }
            }
            mediaSession = null
        }
        stopForegroundService()
        abandonFocus()
    }
}
