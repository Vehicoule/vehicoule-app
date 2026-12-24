package org.vehicoule.flutter

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.FileDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.sun.jna.Library
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.NativeLong
import com.sun.jna.Pointer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

// -- Artwork pipeline (pure, Android-free so unit tests can drive it) --

/** Longest output edge for OS artwork (MediaSession art, notification icon). */
internal const val MAX_ARTWORK_DIMENSION = 512

/**
 * Input cap for `artworkBytes` on play. Larger payloads are ignored so a
 * hostile or buggy sender cannot force huge decodes; playback continues
 * without artwork.
 */
internal const val MAX_ARTWORK_INPUT_BYTES = 8 * 1024 * 1024

/** Pixel budget for the intermediate decode, bounding transient memory. */
internal const val MAX_ARTWORK_DECODE_PIXELS: Long = 2048L * 2048L

internal fun artworkInputAccepted(byteCount: Int): Boolean =
    byteCount > 0 && byteCount <= MAX_ARTWORK_INPUT_BYTES

/** Pixels a decode with [sample] would allocate (ceil-divided per axis). */
internal fun artworkDecodedPixels(width: Int, height: Int, sample: Long): Long {
    val w = (width.toLong() + sample - 1L) / sample
    val h = (height.toLong() + sample - 1L) / sample
    return w * h
}

/**
 * Power-of-two `inSampleSize` for [BitmapFactory]: the largest sample that
 * still leaves both axes at or above [maxDimension] (decode quality), raised
 * further when needed to keep the decode within [maxPixels].
 */
internal fun artworkDecodeSampleSize(
    width: Int,
    height: Int,
    maxDimension: Int = MAX_ARTWORK_DIMENSION,
    maxPixels: Long = MAX_ARTWORK_DECODE_PIXELS,
): Int {
    if (width <= 0 || height <= 0 || maxDimension <= 0 || maxPixels <= 0L) return 1
    var sample = 1L
    while (width.toLong() / (sample * 2L) >= maxDimension.toLong() &&
        height.toLong() / (sample * 2L) >= maxDimension.toLong()
    ) {
        sample *= 2L
    }
    while (artworkDecodedPixels(width, height, sample) > maxPixels) {
        sample *= 2L
    }
    return sample.coerceAtMost(1L shl 30).toInt()
}

/**
 * Output dimensions scaled to fit within [maxDimension] on both axes,
 * preserving aspect ratio. Returns `0 to 0` for invalid input.
 */
internal fun artworkFitDimensions(
    width: Int,
    height: Int,
    maxDimension: Int = MAX_ARTWORK_DIMENSION,
): Pair<Int, Int> {
    if (width <= 0 || height <= 0 || maxDimension <= 0) return 0 to 0
    if (width <= maxDimension && height <= maxDimension) return width to height
    val scale = minOf(maxDimension.toDouble() / width, maxDimension.toDouble() / height)
    val outWidth = (width * scale).roundToInt().coerceIn(1, maxDimension)
    val outHeight = (height * scale).roundToInt().coerceIn(1, maxDimension)
    return outWidth to outHeight
}

/** What a `play` call must do with the current artwork state. */
internal enum class ArtworkUpdate { KEEP, CLEAR, DECODE }

/**
 * Decides how [newIdentity]'s `play` args affect artwork. A replaced track
 * always drops the previous track's art; an explicit, empty, oversized or
 * malformed `artworkBytes` clears instead of decoding; identical bytes for the
 * same track are kept to avoid redundant decodes on resume.
 */
internal fun decideArtworkUpdate(
    currentIdentity: String?,
    lastInput: ByteArray?,
    newIdentity: String,
    hasArtworkKey: Boolean,
    newBytes: ByteArray?,
): ArtworkUpdate {
    val replaced = newIdentity != currentIdentity
    if (!hasArtworkKey) return if (replaced) ArtworkUpdate.CLEAR else ArtworkUpdate.KEEP
    if (newBytes == null || !artworkInputAccepted(newBytes.size)) return ArtworkUpdate.CLEAR
    if (!replaced && lastInput != null && newBytes.contentEquals(lastInput)) {
        return ArtworkUpdate.KEEP
    }
    return ArtworkUpdate.DECODE
}

/**
 * Generation fence for asynchronous artwork decodes. A late decode result is
 * applied only while its token still matches the current generation and the
 * track identity that requested it; replacement, stop and release invalidate.
 */
internal class ArtworkLoadFence {
    private var generation = 0L
    private var identity: String? = null

    @Synchronized
    fun begin(identity: String): Long {
        generation += 1L
        this.identity = identity
        return generation
    }

    @Synchronized
    fun invalidate() {
        generation += 1L
        identity = null
    }

    @Synchronized
    fun isCurrent(token: Long, identity: String): Boolean =
        token == generation && this.identity == identity

    @Synchronized
    fun currentIdentity(): String? = identity
}

/**
 * Android platform-channel Media3 ExoPlayer & MediaSession bridge for Blood
 * Core (`org.vehicoule/blood_audio` and `org.vehicoule/blood_audio_events`).
 *
 * Security invariant: raw playback stream URLs are resolved exclusively inside
 * native Kotlin via JNA (`vcp_resolve_playback_url` in `libvehicoule_providers.so`)
 * and never cross back into Dart.
 */
class BloodAudioBridge(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = "org.vehicoule/blood_audio"
        const val EVENT_CHANNEL = "org.vehicoule/blood_audio_events"

        private const val SESSION_TAG = "vehicoule-blood-audio"
        private const val RESOLVE_INITIAL_CAPACITY = 8192L
        private const val RESOLVE_MAX_CAPACITY = 262_144L
        private const val DEFAULT_USER_AGENT = "Vehicoule/1.0 (Android; Media3)"
        private const val LOCAL_FILE_ERROR = "invalid_local_file"
        private const val LOCAL_PLAYBACK_ERROR = "local_playback_error"

        private const val STATE_STOPPED = PlaybackState.STATE_STOPPED
        private const val STATE_PAUSED = PlaybackState.STATE_PAUSED
        private const val STATE_PLAYING = PlaybackState.STATE_PLAYING
        private const val STATE_BUFFERING = PlaybackState.STATE_BUFFERING
        private const val STATE_ERROR = PlaybackState.STATE_ERROR
    }

    private interface VcpNative : Library {
        fun vcp_resolve_playback_url(
            handle: Long,
            pluginIdPtr: ByteArray,
            pluginIdLen: NativeLong,
            providerIdPtr: ByteArray,
            providerIdLen: NativeLong,
            outPtr: Pointer?,
            outLen: NativeLong,
        ): Long
    }

    private data class ResolvedStream(
        val url: String,
        val mime: String,
        val headers: Map<String, String>,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val loadGeneration = AtomicLong(0L)

    @Volatile
    private var vcpNative: VcpNative? = null
    @Volatile
    private var vcpLoadFailed = false

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    // All ExoPlayer & MediaSession access runs strictly on the main thread.
    private var player: ExoPlayer? = null
    private var mediaSession: MediaSession? = null
    private var resolveJob: Job? = null
    private var artworkJob: Job? = null

    private var currentTitle = ""
    private var currentArtist = ""
    private var currentDurationMs = 0L
    private var currentArtwork: Bitmap? = null
    private var artworkIdentity: String? = null
    private var lastArtworkInput: ByteArray? = null
    private val artworkFence = ArtworkLoadFence()
    private var currentPluginId: String? = null
    private var currentProviderId: String? = null
    private var currentProviderHandle: Long = 0L
    private var lastLoadedKey: String? = null
    private var lastError: String? = null
    private var currentGain = 1.0f
    private var desiredPlaying = false
    private var sessionActive = false
    private var serviceStarted = false
    private var released = false
    private var localPlayback = false

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            if (released) return
            val exo = player ?: return
            if (exo.duration > 0L && exo.duration != C.TIME_UNSET) {
                currentDurationMs = exo.duration
                updateMetadata()
            }
            updatePlaybackState()
            if (playbackState == Player.STATE_ENDED && desiredPlaying) {
                desiredPlaying = false
                updatePlaybackState()
                stopForegroundService()
                sendEvent(mapOf("action" to "ended"))
            }
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (released) return
            updatePlaybackState()
            if (isPlaying) {
                startForegroundService()
            } else if (!desiredPlaying) {
                stopForegroundService()
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            if (released) return
            lastError = if (localPlayback) {
                LOCAL_PLAYBACK_ERROR
            } else {
                error.errorCodeName + (error.message?.let { ": $it" } ?: "")
            }
            desiredPlaying = false
            updatePlaybackState()
            stopForegroundService()
            sendEvent(
                mapOf(
                    "action" to "pause",
                    "error" to (lastError ?: "playback_error"),
                ),
            )
        }
    }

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

    // -- Native VCP stream resolver (JNA, IO thread only) --

    private fun ensureVcpNative(): VcpNative? {
        vcpNative?.let { return it }
        if (vcpLoadFailed) return null
        return synchronized(this) {
            vcpNative?.let { return@synchronized it }
            if (vcpLoadFailed) return@synchronized null
            try {
                val loaded = Native.load("vehicoule_providers", VcpNative::class.java)
                vcpNative = loaded
                loaded
            } catch (_: Throwable) {
                vcpLoadFailed = true
                null
            }
        }
    }

    private fun resolveStreamUrl(
        handle: Long,
        pluginId: String,
        providerId: String,
    ): Result<ResolvedStream> {
        if (handle == 0L || pluginId.isBlank() || providerId.isBlank()) {
            return Result.failure(IllegalArgumentException("missing provider stream identity"))
        }
        val native = ensureVcpNative()
            ?: return Result.failure(IllegalStateException("libvehicoule_providers unavailable"))

        val pluginBytes = pluginId.toByteArray(StandardCharsets.UTF_8)
        val providerBytes = providerId.toByteArray(StandardCharsets.UTF_8)

        var capacity = RESOLVE_INITIAL_CAPACITY
        while (capacity <= RESOLVE_MAX_CAPACITY) {
            val out = Memory(capacity)
            val written = native.vcp_resolve_playback_url(
                handle,
                pluginBytes,
                NativeLong(pluginBytes.size.toLong()),
                providerBytes,
                NativeLong(providerBytes.size.toLong()),
                out,
                NativeLong(capacity),
            )
            if (written < 0L) {
                return Result.failure(IllegalStateException("vcp_resolve_playback_url failed ($written)"))
            }
            if (written == 0L) {
                return Result.failure(IllegalStateException("vcp_resolve_playback_url returned empty payload"))
            }
            if (written <= capacity) {
                val jsonBytes = out.getByteArray(0L, written.toInt())
                val obj = JSONObject(String(jsonBytes, StandardCharsets.UTF_8))
                val url = obj.optString("url", "")
                val mime = obj.optString("mime", "audio/mp4")
                if (url.isBlank()) {
                    return Result.failure(IllegalStateException("resolved stream URL was empty"))
                }
                val headersObj = obj.optJSONObject("headers")
                val headers = LinkedHashMap<String, String>()
                if (headersObj != null) {
                    val keys = headersObj.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        val value = headersObj.optString(key, "")
                        if (key.isNotBlank() && value.isNotEmpty()) {
                            headers[key] = value
                        }
                    }
                }
                return Result.success(ResolvedStream(url = url, mime = mime, headers = headers))
            }
            if (written > RESOLVE_MAX_CAPACITY) {
                return Result.failure(IllegalStateException("stream payload exceeded max size ($written)"))
            }
            capacity = written
        }
        return Result.failure(IllegalStateException("stream payload buffer probe exhausted"))
    }

    // -- ExoPlayer & MediaSession lifecycle (main thread only) --

    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        val attrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        val exo = ExoPlayer.Builder(appContext)
            .setAudioAttributes(attrs, /* handleAudioFocus = */ true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        exo.volume = currentGain
        exo.addListener(playerListener)
        player = exo
        return exo
    }

    private fun ensureMediaSession(): MediaSession {
        mediaSession?.let { return it }
        val session = MediaSession(appContext, SESSION_TAG).apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    sendEvent(mapOf("action" to "play"))
                }

                override fun onPause() {
                    sendEvent(mapOf("action" to "pause"))
                }

                override fun onSeekTo(pos: Long) {
                    sendEvent(mapOf("action" to "seek", "positionMs" to pos.coerceAtLeast(0L)))
                }

                override fun onSkipToNext() {
                    sendEvent(mapOf("action" to "skip_next"))
                }

                override fun onSkipToPrevious() {
                    sendEvent(mapOf("action" to "skip_previous"))
                }

                override fun onStop() {
                    sendEvent(mapOf("action" to "pause"))
                }
            })
        }
        mediaSession = session
        return session
    }

    private fun updateMetadata() {
        val session = mediaSession ?: return
        val builder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, currentArtist)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, currentDurationMs.coerceAtLeast(0L))
        currentArtwork?.let { artwork ->
            builder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artwork)
            builder.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, artwork)
        }
        session.setMetadata(builder.build())
    }

    private fun currentPlaybackStateCode(): Int {
        val exo = player ?: return when {
            lastError != null -> STATE_ERROR
            desiredPlaying -> STATE_BUFFERING
            sessionActive -> STATE_PAUSED
            else -> STATE_STOPPED
        }
        return when {
            lastError != null && !exo.isPlaying -> STATE_ERROR
            exo.playbackState == Player.STATE_BUFFERING && desiredPlaying -> STATE_BUFFERING
            exo.isPlaying -> STATE_PLAYING
            desiredPlaying -> STATE_BUFFERING
            sessionActive -> STATE_PAUSED
            else -> STATE_STOPPED
        }
    }

    private fun updatePlaybackState() {
        val session = mediaSession ?: return
        val stateCode = currentPlaybackStateCode()
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_STOP
        val pos = (player?.currentPosition ?: 0L).coerceAtLeast(0L)
        val speed = if (stateCode == STATE_PLAYING) 1.0f else 0.0f
        val stateBuilder = PlaybackState.Builder()
            .setActions(actions)
            .setState(stateCode, pos, speed)
        lastError?.let { msg ->
            if (stateCode == STATE_ERROR) {
                stateBuilder.setErrorMessage(msg)
            }
        }
        session.setPlaybackState(stateBuilder.build())
    }

    /**
     * Intent for [BloodAudioService]. Never carries the artwork bitmap: a
     * 512x512 ARGB bitmap alone fills the Binder transaction buffer, so the
     * service reads the in-process [BloodAudioService.sharedArtwork] holder.
     */
    private fun buildServiceIntent(action: String?): Intent? {
        val token = mediaSession?.sessionToken ?: return null
        return Intent(appContext, BloodAudioService::class.java).apply {
            if (action != null) setAction(action)
            putExtra(BloodAudioService.EXTRA_SESSION_TOKEN, token)
            putExtra(BloodAudioService.EXTRA_TITLE, currentTitle)
            putExtra(BloodAudioService.EXTRA_ARTIST, currentArtist)
        }
    }

    private fun startForegroundService() {
        if (serviceStarted || released) return
        val intent = buildServiceIntent(null) ?: return
        try {
            appContext.startForegroundService(intent)
            serviceStarted = true
        } catch (_: Throwable) {
            serviceStarted = false
        }
    }

    /** Rebuilds the foreground notification so it picks up artwork changes. */
    private fun refreshServiceNotification() {
        if (!serviceStarted || released) return
        val intent = buildServiceIntent(BloodAudioService.ACTION_REFRESH) ?: return
        try {
            appContext.startForegroundService(intent)
        } catch (_: Throwable) {
        }
    }

    private fun stopForegroundService() {
        if (!serviceStarted) return
        serviceStarted = false
        try {
            appContext.stopService(Intent(appContext, BloodAudioService::class.java))
        } catch (_: Throwable) {
        }
    }

    // -- Commands --

    private fun applyTrackMetadata(args: Map<*, *>?) {
        if (args == null) return
        (args["title"] as? String)?.let { currentTitle = it }
        (args["artist"] as? String)?.let { currentArtist = it }
        (args["durationMs"] as? Number)?.toLong()?.let {
            if (it >= 0L) currentDurationMs = it
        }
        if (args.containsKey("pluginId")) {
            currentPluginId = (args["pluginId"] as? String)?.takeIf { it.isNotBlank() }
        }
        if (args.containsKey("providerId")) {
            currentProviderId = (args["providerId"] as? String)?.takeIf { it.isNotBlank() }
        }
        if (args.containsKey("providerHandle")) {
            currentProviderHandle = (args["providerHandle"] as? Number)?.toLong() ?: 0L
        }
    }

    // -- Artwork (best-effort: failures here never interrupt playback) --

    /**
     * Handles the optional `artworkBytes` (Flutter `Uint8List` -> `ByteArray`)
     * on play. [identity] identifies the track the artwork belongs to.
     */
    private fun handleArtworkArgs(args: Map<*, *>?, identity: String) {
        try {
            val bytes = args?.get("artworkBytes") as? ByteArray
            val decision = decideArtworkUpdate(
                currentIdentity = artworkIdentity,
                lastInput = lastArtworkInput,
                newIdentity = identity,
                hasArtworkKey = args?.containsKey("artworkBytes") == true,
                newBytes = bytes,
            )
            when (decision) {
                ArtworkUpdate.KEEP -> Unit
                ArtworkUpdate.CLEAR -> {
                    artworkIdentity = identity
                    clearArtwork()
                }
                ArtworkUpdate.DECODE -> {
                    artworkIdentity = identity
                    startArtworkDecode(bytes ?: return, identity)
                }
            }
        } catch (_: Throwable) {
            // Artwork is best-effort; a bad payload must not break play.
        }
    }

    /**
     * Drops the current artwork immediately (replacement), then decodes the new
     * bytes off the UI thread. The result is applied only while the load fence
     * still matches, so stale async decodes never overwrite newer artwork.
     */
    private fun startArtworkDecode(bytes: ByteArray, identity: String) {
        artworkJob?.cancel()
        artworkJob = null
        val token = artworkFence.begin(identity)
        lastArtworkInput = bytes
        setArtwork(null)
        artworkJob = scope.launch {
            val bitmap = withContext(Dispatchers.Default) { decodeArtworkBitmap(bytes) }
            if (released || !artworkFence.isCurrent(token, identity)) {
                return@launch
            }
            setArtwork(bitmap)
        }
    }

    /** Clears artwork state and fences any in-flight decode (stop/release). */
    private fun clearArtwork() {
        artworkFence.invalidate()
        artworkJob?.cancel()
        artworkJob = null
        lastArtworkInput = null
        setArtwork(null)
    }

    /** Shares the bitmap in-process with the session metadata and the service. */
    private fun setArtwork(bitmap: Bitmap?) {
        val changed = currentArtwork !== bitmap || BloodAudioService.sharedArtwork !== bitmap
        currentArtwork = bitmap
        BloodAudioService.sharedArtwork = bitmap
        if (changed) {
            updateMetadata()
            refreshServiceNotification()
        }
    }

    /**
     * Decodes and downsamples to at most [MAX_ARTWORK_DIMENSION] per edge.
     * Runs off the UI thread; malformed, unsupported or oversized input
     * returns null instead of throwing so playback is never interrupted.
     */
    private fun decodeArtworkBitmap(bytes: ByteArray): Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            val width = bounds.outWidth
            val height = bounds.outHeight
            if (width <= 0 || height <= 0) {
                null
            } else {
                val options = BitmapFactory.Options().apply {
                    inSampleSize = artworkDecodeSampleSize(width, height)
                }
                val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                if (decoded == null) {
                    null
                } else {
                    val (targetWidth, targetHeight) = artworkFitDimensions(decoded.width, decoded.height)
                    if (decoded.width == targetWidth && decoded.height == targetHeight) {
                        decoded
                    } else {
                        val scaled = Bitmap.createScaledBitmap(decoded, targetWidth, targetHeight, true)
                        if (scaled !== decoded) decoded.recycle()
                        scaled
                    }
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun doPlay(args: Map<*, *>?): Map<String, Any?> {
        if (released) return statusMap()
        val localFileRequested = args?.containsKey("localFileId") == true
        val rawLocalFileId = args?.get("localFileId")
        localPlayback = localFileRequested
        applyTrackMetadata(args)
        if (localFileRequested) {
            currentPluginId = null
            currentProviderId = null
            currentProviderHandle = 0L
        }
        val requestedPos = (args?.get("positionMs") as? Number)?.toLong()?.coerceAtLeast(0L)
        val pluginId = currentPluginId
        val providerId = currentProviderId
        val providerHandle = currentProviderHandle
        val trackKey = if (pluginId != null && providerId != null && providerHandle != 0L) {
            "$providerHandle:$pluginId:$providerId"
        } else {
            null
        }
        val localTrackKey = canonicalBloodLocalFileId(rawLocalFileId)?.let { "local:$it" }
        handleArtworkArgs(
            args,
            if (localFileRequested) {
                localTrackKey ?: "local:invalid"
            } else {
                trackKey ?: "meta:$currentTitle\u0000$currentArtist\u0000$currentDurationMs"
            },
        )

        lastError = null
        desiredPlaying = true
        sessionActive = true

        val session = ensureMediaSession()
        session.isActive = true
        updateMetadata()

        val exo = ensurePlayer()

        if (localFileRequested) {
            return doPlayLocal(rawLocalFileId, requestedPos, exo)
        }

        // Same stream already prepared: resume cleanly without re-resolving.
        if (trackKey != null && trackKey == lastLoadedKey && exo.mediaItemCount > 0) {
            if (requestedPos != null) {
                exo.seekTo(requestedPos)
            }
            exo.playWhenReady = true
            exo.play()
            updatePlaybackState()
            startForegroundService()
            return statusMap()
        }

        // Cancel any previous pending stream resolution.
        resolveJob?.cancel()
        resolveJob = null
        val gen = loadGeneration.incrementAndGet()

        if (trackKey == null || pluginId == null || providerId == null) {
            desiredPlaying = false
            lastError = "No playable provider stream for this track"
            exo.stop()
            exo.clearMediaItems()
            lastLoadedKey = null
            updatePlaybackState()
            stopForegroundService()
            sendEvent(
                mapOf(
                    "action" to "pause",
                    "error" to (lastError ?: "no_playable_provider_stream"),
                ),
            )
            return statusMap()
        }

        // Stop previous audio immediately while resolving the new track.
        exo.pause()
        exo.stop()
        exo.clearMediaItems()
        lastLoadedKey = null
        updatePlaybackState()

        resolveJob = scope.launch {
            val resolved = withContext(Dispatchers.IO) {
                resolveStreamUrl(providerHandle, pluginId, providerId)
            }
            if (released || gen != loadGeneration.get() || !desiredPlaying) {
                return@launch
            }
            resolved.onSuccess { stream ->
                val dataSourceFactory = DefaultHttpDataSource.Factory()
                    .setUserAgent(DEFAULT_USER_AGENT)
                    .setAllowCrossProtocolRedirects(true)
                    .setConnectTimeoutMs(10_000)
                    .setReadTimeoutMs(15_000)
                if (stream.headers.isNotEmpty()) {
                    dataSourceFactory.setDefaultRequestProperties(stream.headers)
                }
                val mediaItem = MediaItem.Builder()
                    .setUri(stream.url)
                    .setMimeType(stream.mime)
                    .build()
                val mediaSource = DefaultMediaSourceFactory(dataSourceFactory)
                    .createMediaSource(mediaItem)

                val currentExo = ensurePlayer()
                currentExo.setMediaSource(mediaSource, requestedPos ?: 0L)
                currentExo.volume = currentGain
                currentExo.prepare()
                currentExo.playWhenReady = true
                lastLoadedKey = trackKey
                lastError = null
                updatePlaybackState()
                startForegroundService()
            }.onFailure { err ->
                desiredPlaying = false
                lastError = err.message ?: "stream_resolve_failed"
                updatePlaybackState()
                stopForegroundService()
                sendEvent(
                    mapOf(
                        "action" to "pause",
                        "error" to (lastError ?: "stream_resolve_failed"),
                    ),
                )
            }
        }
        return statusMap()
    }

    private fun failLocalPlay(exo: ExoPlayer, message: String): Map<String, Any?> {
        desiredPlaying = false
        lastError = message
        exo.playWhenReady = false
        exo.pause()
        exo.stop()
        exo.clearMediaItems()
        lastLoadedKey = null
        updatePlaybackState()
        stopForegroundService()
        sendEvent(mapOf("action" to "pause", "error" to message))
        return statusMap()
    }

    private fun doPlayLocal(
        rawId: Any?,
        requestedPos: Long?,
        exo: ExoPlayer,
    ): Map<String, Any?> {
        val id = canonicalBloodLocalFileId(rawId)
        resolveJob?.cancel()
        resolveJob = null
        val gen = loadGeneration.incrementAndGet()
        exo.pause()
        exo.stop()
        exo.clearMediaItems()
        lastLoadedKey = null
        if (id == null) return failLocalPlay(exo, LOCAL_FILE_ERROR)
        updatePlaybackState()

        resolveJob = scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    resolveBloodLocalAudioFile(appContext.noBackupFilesDir, id)
                }
                if (released || gen != loadGeneration.get() || !desiredPlaying) {
                    return@launch
                }
                if (file == null) {
                    failLocalPlay(ensurePlayer(), LOCAL_FILE_ERROR)
                    return@launch
                }
                val mediaItem = MediaItem.Builder()
                    .setUri(Uri.fromFile(file))
                    .build()
                val mediaSource = DefaultMediaSourceFactory(FileDataSource.Factory())
                    .createMediaSource(mediaItem)
                val currentExo = ensurePlayer()
                currentExo.setMediaSource(mediaSource, requestedPos ?: 0L)
                currentExo.volume = currentGain
                currentExo.prepare()
                currentExo.playWhenReady = true
                lastLoadedKey = "local:$id"
                lastError = null
                updatePlaybackState()
                startForegroundService()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Throwable) {
                if (released || gen != loadGeneration.get() || !desiredPlaying) {
                    return@launch
                }
                failLocalPlay(ensurePlayer(), LOCAL_PLAYBACK_ERROR)
            }
        }
        return statusMap()
    }

    private fun doPause(args: Map<*, *>?): Map<String, Any?> {
        desiredPlaying = false
        loadGeneration.incrementAndGet()
        resolveJob?.cancel()
        resolveJob = null
        val requestedPos = (args?.get("positionMs") as? Number)?.toLong()
        player?.let { exo ->
            exo.playWhenReady = false
            exo.pause()
            if (requestedPos != null && requestedPos >= 0L) {
                exo.seekTo(requestedPos)
            }
        }
        updatePlaybackState()
        stopForegroundService()
        return statusMap()
    }

    private fun doSeek(args: Map<*, *>?): Map<String, Any?> {
        val target = ((args?.get("positionMs") as? Number)?.toLong() ?: 0L).coerceAtLeast(0L)
        player?.let { exo ->
            val maxDur = if (exo.duration > 0L && exo.duration != C.TIME_UNSET) exo.duration else currentDurationMs
            val clamped = if (maxDur > 0L) target.coerceIn(0L, maxDur) else target
            exo.seekTo(clamped)
        }
        updatePlaybackState()
        return statusMap()
    }

    private fun doUpdateTrack(args: Map<*, *>?): Map<String, Any?> {
        applyTrackMetadata(args)
        sessionActive = true
        val session = ensureMediaSession()
        session.isActive = true
        updateMetadata()
        updatePlaybackState()
        return statusMap()
    }

    private fun doDuck(args: Map<*, *>?): Map<String, Any?> {
        currentGain = ((args?.get("gain") as? Number)?.toFloat() ?: 1.0f).coerceIn(0.0f, 1.0f)
        player?.volume = currentGain
        return statusMap()
    }

    private fun doStatus(): Map<String, Any?> = statusMap()

    private fun doStop(): Map<String, Any?> {
        desiredPlaying = false
        sessionActive = false
        lastLoadedKey = null
        lastError = null
        loadGeneration.incrementAndGet()
        resolveJob?.cancel()
        resolveJob = null
        player?.let { exo ->
            exo.playWhenReady = false
            exo.stop()
            exo.clearMediaItems()
        }
        updatePlaybackState()
        mediaSession?.isActive = false
        stopForegroundService()
        artworkIdentity = null
        clearArtwork()
        return statusMap()
    }

    private fun statusMap(): Map<String, Any?> {
        val exo = player
        val pos = (exo?.currentPosition ?: 0L).coerceAtLeast(0L)
        val dur = if (exo != null && exo.duration > 0L && exo.duration != C.TIME_UNSET) {
            exo.duration
        } else {
            currentDurationMs
        }
        val stateCode = currentPlaybackStateCode()
        val nowPlayingTitle = mediaSession?.controller?.metadata
            ?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: ""
        return mapOf(
            "playing" to (lastError == null && (exo?.isPlaying == true || desiredPlaying)),
            "sessionActive" to sessionActive,
            "playbackState" to stateCode,
            "playState" to (exo?.playbackState ?: Player.STATE_IDLE),
            "framesWritten" to 0L,
            "positionMs" to pos,
            "durationMs" to dur,
            "gain" to currentGain.toDouble(),
            "title" to currentTitle,
            "artist" to currentArtist,
            "nowPlayingTitle" to nowPlayingTitle,
            "mode" to "exoplayer",
            "engineError" to lastError,
            "foregroundActive" to BloodAudioService.foregroundActive,
        )
    }

    // -- Event delivery --

    private fun sendEvent(event: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post { sink.success(event) }
    }

    // -- Lifecycle --

    fun release() {
        if (released) return
        released = true
        loadGeneration.incrementAndGet()
        resolveJob?.cancel()
        resolveJob = null
        artworkIdentity = null
        clearArtwork()
        scope.cancel()
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null

        player?.let { exo ->
            exo.removeListener(playerListener)
            exo.release()
        }
        player = null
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
        stopForegroundService()
    }
}
