package org.vehicoule.flutter

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiAccentSeed
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiLocalFolder
import org.vehicoule.ffi.FfiLyrics
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiListeningEntry
import org.vehicoule.ffi.FfiMusicOverview
import org.vehicoule.ffi.FfiMusicPage
import org.vehicoule.ffi.FfiMusicPlaylist
import org.vehicoule.ffi.FfiMusicPlaylistPage
import org.vehicoule.ffi.FfiAppLanguage
import org.vehicoule.ffi.FfiAppSettings
import org.vehicoule.ffi.FfiAppTheme
import org.vehicoule.ffi.FfiCatalogCheckResult
import org.vehicoule.ffi.FfiCatalogEntry
import org.vehicoule.ffi.FfiOfflineAction
import org.vehicoule.ffi.FfiOfflineEntry
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayerError
import org.vehicoule.ffi.FfiPlayerSnapshot
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiPlaylistAction
import org.vehicoule.ffi.FfiPlaylistEdit
import org.vehicoule.ffi.FfiPlaylistResult
import org.vehicoule.ffi.FfiPluginActionResult
import org.vehicoule.ffi.FfiPluginCatalogState
import org.vehicoule.ffi.FfiPluginInfo
import org.vehicoule.ffi.FfiQueueEntry
import org.vehicoule.ffi.FfiQueueSnapshot
import org.vehicoule.ffi.FfiRepeatMode
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.VehicouleHostInterface
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.CoroutineContext

class PlaybackSessionTest {
    @OptIn(ExperimentalCoroutinesApi::class)
    private inline fun withMainDispatcher(dispatcher: CoroutineDispatcher, block: () -> Unit) {
        Dispatchers.setMain(dispatcher)
        try {
            block()
        } finally {
            Dispatchers.resetMain()
        }
    }

    @Test
    fun chartBoundariesUseLocalCalendarAndTheSameAnchor() {
        val end = java.time.ZonedDateTime.parse("2024-08-31T12:00:00+02:00[Europe/Paris]")
        val (previous, current, until) = ListeningView.MONTHS6.windows(end)
        assertEquals(end.minusMonths(12).toInstant().toEpochMilli(), previous)
        assertEquals(end.minusMonths(6).toInstant().toEpochMilli(), current)
        assertEquals(end.toInstant().toEpochMilli(), until)
        assertEquals(end.minusYears(2).toInstant().toEpochMilli(), ListeningView.YEAR.windows(end).first)
        assertEquals(end.minusDays(30).toInstant().toEpochMilli(), ListeningView.DAYS30.windows(end).second)
    }

    @Test
    fun appSettingsReadWriteAndErrorMappingRespectBridgeAttachment() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher)
                val saved = mutableListOf<FfiAppSettings>()
                runtime.appSettingsHandler = {
                    FfiAppSettings(FfiAppTheme.ZINC, FfiAppLanguage.FR)
                }
                runtime.setAppSettingsHandler = { next ->
                    saved += next
                    next
                }
                val owner = FakeLifecycleOwner()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle)

                // Detached bridge rejects reads and writes cleanly.
                assertEquals(PlaybackProblem.DISCONNECTED, bridge.appSettings()?.problem)
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    bridge.updateAppSettings(AppSettings(AppThemeMode.GRAPHITE, AppLanguageMode.EN))?.problem,
                )

                // Attached bridge reads and writes through runtime.executor without requiring an active playback session.
                val messenger = FakeBinaryMessenger()
                bridge.attach(messenger)
                try {
                    val loaded = messenger.appSettings()
                    assertNull(loaded?.problem)
                    assertEquals(AppThemeMode.ZINC, loaded?.settings?.theme)
                    assertEquals(AppLanguageMode.FR, loaded?.settings?.language)

                    val written = messenger.updateAppSettings(
                        AppSettings(AppThemeMode.GRAPHITE, AppLanguageMode.EN),
                    )
                    assertNull(written?.problem)
                    assertEquals(AppThemeMode.GRAPHITE, written?.settings?.theme)
                    assertEquals(AppLanguageMode.EN, written?.settings?.language)
                    assertEquals(
                        listOf(FfiAppSettings(FfiAppTheme.GRAPHITE, FfiAppLanguage.EN)),
                        saved,
                    )

                    runtime.setAppSettingsHandler = { throw FfiException.Storage("disk full") }
                    val storageFailure = messenger.updateAppSettings(
                        AppSettings(AppThemeMode.SYSTEM, AppLanguageMode.SYSTEM),
                    )
                    assertNull(storageFailure?.settings)
                    assertEquals(PlaybackProblem.STORAGE, storageFailure?.problem)

                    runtime.appSettingsHandler = { throw IllegalStateException("closed") }
                    val closedFailure = messenger.appSettings()
                    assertNull(closedFailure?.settings)
                    assertEquals(PlaybackProblem.DISCONNECTED, closedFailure?.problem)
                } finally {
                    bridge.detach(messenger)
                }

                assertEquals(PlaybackProblem.DISCONNECTED, bridge.appSettings()?.problem)
            }
        }
    }

    @Test
    fun appSettingsReturnsDisconnectedWhenDetachedMidFlight() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedExecutor = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, executor = gatedExecutor)
                runtime.appSettingsHandler = {
                    FfiAppSettings(FfiAppTheme.GRAPHITE, FfiAppLanguage.FR)
                }
                val owner = FakeLifecycleOwner()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle)
                val messenger = FakeBinaryMessenger()
                bridge.attach(messenger)
                try {
                    gatedExecutor.pauseNext()
                    val pendingRead = async { messenger.appSettings() }
                    gatedExecutor.awaitPaused()

                    bridge.detach(messenger)
                    gatedExecutor.release()

                    val result = pendingRead.await()
                    assertNull(result?.settings)
                    assertEquals(PlaybackProblem.DISCONNECTED, result?.problem)
                } finally {
                    gatedExecutor.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun pluginBridgeRoundTripsStateActionsErrorMappingAndDisconnectWhenDetached() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher)
                val installedPlugin = FfiPluginInfo(
                    id = "music.test",
                    name = "Test Music",
                    version = "1.0.0",
                    contractVersion = "1.0.0",
                    universes = listOf("music"),
                    capabilities = listOf("search", "artwork"),
                    enabled = true,
                    active = true,
                    updateAvailableVersion = "1.1.0",
                )
                val baseState = FfiPluginCatalogState(
                    firstRunComplete = false,
                    catalogUrl = null,
                    defaultCatalogUrl = "https://plugins.vehicoule.org/catalog/index.json",
                    plugins = listOf(installedPlugin),
                    pendingUpdateCount = 1u,
                )
                val catalogEntry = FfiCatalogEntry(
                    id = "music.test",
                    name = "Test Music",
                    version = "1.1.0",
                    contractVersion = "1.0.0",
                    universes = listOf("music"),
                    capabilities = listOf("search", "artwork"),
                    installedVersion = "1.0.0",
                    updateAvailable = true,
                )
                runtime.pluginStateHandler = { baseState }
                runtime.completeFirstRunHandler = { installAll ->
                    baseState.copy(firstRunComplete = true, pendingUpdateCount = if (installAll) 0u else 1u)
                }
                runtime.setCatalogSourceHandler = { url -> baseState.copy(catalogUrl = url) }
                runtime.checkCatalogUpdatesHandler = {
                    FfiCatalogCheckResult(listOf(catalogEntry), baseState)
                }
                runtime.installCatalogPluginHandler = { id ->
                    FfiPluginActionResult(installedPlugin.copy(id = id), baseState)
                }
                runtime.updatePluginHandler = { id ->
                    val updated = installedPlugin.copy(
                        id = id,
                        version = "1.1.0",
                        updateAvailableVersion = null,
                    )
                    FfiPluginActionResult(updated, baseState.copy(plugins = listOf(updated), pendingUpdateCount = 0u))
                }
                runtime.dismissPluginUpdateHandler = { _ ->
                    baseState.copy(
                        plugins = listOf(installedPlugin.copy(updateAvailableVersion = null)),
                        pendingUpdateCount = 0u,
                    )
                }
                runtime.setPluginEnabledHandler = { id, enabled ->
                    val toggled = installedPlugin.copy(id = id, enabled = enabled, active = enabled)
                    FfiPluginActionResult(toggled, baseState.copy(plugins = listOf(toggled)))
                }
                runtime.uninstallPluginHandler = { _ ->
                    baseState.copy(plugins = emptyList(), pendingUpdateCount = 0u)
                }

                val bridge = PluginBridge(runtime)
                val messenger = FakeBinaryMessenger()

                // Detached calls fail closed with DISCONNECTED.
                assertEquals(PluginProblem.DISCONNECTED, bridge.pluginState().problem)
                assertEquals(PluginProblem.DISCONNECTED, bridge.checkCatalogUpdates().problem)
                assertEquals(PluginProblem.DISCONNECTED, bridge.installPlugin("music.test").problem)

                bridge.attach(messenger)
                try {
                    val state = messenger.pluginState()
                    assertNull(state.problem)
                    assertEquals(false, state.state?.firstRunComplete)
                    assertEquals(1L, state.state?.pendingUpdateCount)
                    assertEquals("music.test", state.state?.plugins?.single()?.id)
                    assertEquals("1.1.0", state.state?.plugins?.single()?.updateAvailableVersion)

                    val firstRun = messenger.completeFirstRun(installAll = true)
                    assertNull(firstRun.problem)
                    assertEquals(true, firstRun.state?.firstRunComplete)
                    assertEquals(0L, firstRun.state?.pendingUpdateCount)

                    val source = messenger.setCatalogSource("https://mirror.example.org/index.json")
                    assertNull(source.problem)
                    assertEquals("https://mirror.example.org/index.json", source.state?.catalogUrl)

                    val check = messenger.checkCatalogUpdates()
                    assertNull(check.problem)
                    assertEquals("1.1.0", check.entries?.single()?.version)
                    assertEquals(true, check.entries?.single()?.updateAvailable)

                    val installed = messenger.installPlugin("music.extra")
                    assertNull(installed.problem)
                    assertEquals("music.extra", installed.plugin?.id)

                    val updated = messenger.updatePlugin("music.test")
                    assertNull(updated.problem)
                    assertEquals("1.1.0", updated.plugin?.version)
                    assertNull(updated.plugin?.updateAvailableVersion)

                    val dismissed = messenger.dismissPluginUpdate("music.test")
                    assertNull(dismissed.problem)
                    assertEquals(0L, dismissed.state?.pendingUpdateCount)

                    val disabled = messenger.setPluginEnabled("music.test", false)
                    assertNull(disabled.problem)
                    assertEquals(false, disabled.plugin?.enabled)
                    assertEquals(false, disabled.plugin?.active)

                    val uninstalled = messenger.uninstallPlugin("music.test")
                    assertNull(uninstalled.problem)
                    assertTrue(uninstalled.state?.plugins?.isEmpty() == true)

                    // Error mapping across representative FfiException variants and closed host.
                    runtime.checkCatalogUpdatesHandler = { throw FfiException.Offline("offline") }
                    assertEquals(PluginProblem.OFFLINE, messenger.checkCatalogUpdates().problem)

                    runtime.checkCatalogUpdatesHandler = { throw FfiException.UpstreamTimeout("timeout") }
                    assertEquals(PluginProblem.TIMEOUT, messenger.checkCatalogUpdates().problem)

                    runtime.setCatalogSourceHandler = { throw FfiException.InvalidArgument("bad url") }
                    assertEquals(PluginProblem.INVALID_SOURCE, messenger.setCatalogSource("http://x").problem)

                    runtime.installCatalogPluginHandler = { throw FfiException.BadSignature("bad sig") }
                    assertEquals(PluginProblem.VERIFICATION_FAILED, messenger.installPlugin("music.test").problem)

                    runtime.updatePluginHandler = { throw FfiException.NotFound("missing") }
                    assertEquals(PluginProblem.NOT_FOUND, messenger.updatePlugin("missing").problem)

                    runtime.pluginStateHandler = { throw FfiException.Storage("disk") }
                    assertEquals(PluginProblem.STORAGE, messenger.pluginState().problem)

                    runtime.pluginStateHandler = { throw IllegalStateException("closed") }
                    assertEquals(PluginProblem.DISCONNECTED, messenger.pluginState().problem)
                } finally {
                    bridge.detach(messenger)
                }

                assertEquals(PluginProblem.DISCONNECTED, bridge.pluginState().problem)
            }
        }
    }

    @Test
    fun pluginBridgeRunsNetworkCallsOnIoAndReturnsDisconnectedWhenDetachedMidFlight() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedIo = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, io = gatedIo)
                runtime.checkCatalogUpdatesHandler = {
                    FfiCatalogCheckResult(
                        entries = emptyList(),
                        state = FfiPluginCatalogState(
                            firstRunComplete = true,
                            catalogUrl = null,
                            defaultCatalogUrl = "https://plugins.vehicoule.org/catalog/index.json",
                            plugins = emptyList(),
                            pendingUpdateCount = 0u,
                        ),
                    )
                }
                val bridge = PluginBridge(runtime)
                val messenger = FakeBinaryMessenger()
                bridge.attach(messenger)
                try {
                    gatedIo.pauseNext()
                    val pendingCheck = async { messenger.checkCatalogUpdates() }
                    gatedIo.awaitPaused()

                    bridge.detach(messenger)
                    gatedIo.release()

                    val result = pendingCheck.await()
                    assertNull(result.entries)
                    assertNull(result.state)
                    assertEquals(PluginProblem.DISCONNECTED, result.problem)
                } finally {
                    gatedIo.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun observeEmitsChoicesSelectionLoadSeekablePlayheadAndDisconnectsWhenCleared() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val tickWaiting = Channel<Unit>(Channel.UNLIMITED)
            val tickGate = Channel<Unit>(Channel.RENDEZVOUS)
            val session = PlaybackSession(
                runtime,
                this,
                events::trySend,
                tick = {
                    tickWaiting.trySend(Unit)
                    tickGate.receive()
                },
            )

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                val initial = events.receive() as Player
                assertEquals(listOf("a", "b"), initial.choices?.map { it.id })
                assertEquals("a", initial.track?.id)
                assertNull(initial.loadId)
                assertFalse(initial.selected)
                assertFalse(initial.playing)
                assertFalse(initial.seekable)
                assertNull(initial.problem)
                assertTrue(runtime.connections.tryReceive().isFailure)

                // Selecting a playing track emits Player(choices = null), connects, and starts sampling.
                runtime.playhead = FfiPlayheadSnapshot(6uL, 999uL, 60_000uL, 0uL, true, 0)
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("b"),
                    loadId = 7uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)

                val selected = events.receive() as Player
                assertNull(selected.choices)
                assertEquals("b", selected.track?.id)
                assertEquals(7L, selected.loadId)
                assertTrue(selected.selected)
                assertTrue(selected.playing)
                assertTrue(selected.seekable)

                val conn = runtime.connections.receive()
                val token = Any()
                runtime.playbackGeneration = token
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // Stale playhead load 6uL was filtered out; next tick emits matching load 7uL with fallback duration.
                tickWaiting.receive()
                runtime.playhead = FfiPlayheadSnapshot(7uL, 12_000uL, 0uL, 0uL, true, 0)
                tickGate.send(Unit)
                assertEquals(Position(7L, 12_000L, 60_000L, true), events.receive())
                tickWaiting.receive()

                // Library notification updates track metadata and choices without cancelling the active tick.
                runtime.items["b"] = runtime.items.getValue("b").copy(liked = true)
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                val updatedLibrary = events.receive() as Player
                assertEquals(listOf(false, true), updatedLibrary.choices?.map { it.liked })
                assertEquals(true, updatedLibrary.track?.liked)
                assertTrue(events.tryReceive().isFailure)

                // Load, seekable, error, and paused playhead transitions.
                runtime.playhead = FfiPlayheadSnapshot(8uL, 20_000uL, 60_000uL, 0uL, false, 0)
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("b"),
                    loadId = 8uL,
                    state = FfiPlaybackState.PAUSED,
                    toggleWillPause = false,
                    seekable = false,
                    lastError = FfiPlayerError.Offline,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)

                val paused = events.receive() as Player
                assertEquals(8L, paused.loadId)
                assertFalse(paused.playing)
                assertFalse(paused.seekable)
                assertEquals(PlaybackProblem.OFFLINE, paused.problem)
                assertEquals(Position(8L, 20_000L, 60_000L, false), events.receive())

                runtime.playhead = FfiPlayheadSnapshot(8uL, 25_000uL, 60_000uL, 0uL, false, 0)
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PAUSED_PLAYHEAD, 1uL)
                assertEquals(Position(8L, 25_000L, 60_000L, false), events.receive())

                // Clearing selection disconnects Media3 and falls back to the first preview track.
                runtime.snapshot = snapshotOf()
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 3uL)
                assertEquals(Connection(false), events.receive())
                val cleared = events.receive() as Player
                assertEquals("a", cleared.track?.id)
                assertFalse(cleared.selected)
                assertNull(cleared.loadId)
                assertFalse(cleared.seekable)
                conn.cancelled.await()
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun previewReadsEachIdOnceAndKeepsMissingItemsAndDeltasDistinct() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            val ids = List(10) { "track-$it" }
            runtime.preview = ids
            ids.forEach { runtime.items[it] = mediaItem(it, liked = it == ids.last()) }
            val restored = mediaItem(ids.last())
            runtime.snapshot = snapshotOf(currentItem = restored, state = FfiPlaybackState.PAUSED)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend)
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                val initial = events.receive() as Player
                assertEquals(ids, initial.choices?.map { it.id })
                assertEquals(true, initial.track?.liked)
                assertEquals(initial.choices?.last(), initial.track)
                assertEquals(ids.size, runtime.itemReads.size)
                assertEquals(ids.toSet(), runtime.itemReads.toSet())
                assertTrue(events.receive() is Position)

                runtime.itemReads.clear()
                runtime.items.clear()
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                val cleared = events.receive() as Player
                assertEquals(emptyList<Track>(), cleared.choices)
                assertEquals(restored.id, cleared.track?.id)
                assertEquals(false, cleared.track?.liked)
                assertEquals(ids.size, runtime.itemReads.size)

                runtime.itemReads.clear()
                runtime.snapshot = snapshotOf(currentItem = mediaItem("outside"), state = FfiPlaybackState.PAUSED)
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                val delta = events.receive() as Player
                assertNull(delta.choices)
                assertEquals("outside", delta.track?.id)
                assertEquals(listOf("outside"), runtime.itemReads)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun firstStartConnectsLazilyValidatesPreviewAndCancelsOnFailureOrTimeout() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(
                runtime,
                this,
                events::trySend,
                tick = { awaitCancellation() },
                connectTimeoutMs = 50,
            )

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                // Unlisted track connects, fails preview validation without hitting host, and tears down connection.
                val unknownStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "unknown", null, null, false, false))
                }
                val conn1 = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn1.connect()
                assertEquals(Connection(true), events.receive())
                assertEquals(PlaybackProblem.UNAVAILABLE, unknownStart.await())
                assertEquals(Connection(false), events.receive())
                conn1.cancelled.await()
                assertTrue(runtime.setQueueCalls.isEmpty())

                // Connecting with null generation emits Connection(false); timeout cancels the hung connection.
                val timedOutStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false))
                }
                val conn2 = runtime.connections.receive()
                runtime.playbackGeneration = null
                conn2.connect()
                assertEquals(Connection(false), events.receive())
                assertEquals(PlaybackProblem.DISCONNECTED, timedOutStart.await())
                conn2.cancelled.await()
                assertTrue(runtime.setQueueCalls.isEmpty())

                // Valid first START awaits non-null generation and sets the queue on the host.
                val okStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "b", null, null, false, false))
                }
                val conn3 = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn3.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(okStart.await())
                assertEquals(listOf(SetQueueCall(listOf("b"), 0uL, null, null)), runtime.setQueueCalls)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun firstStartTimesOutAndDisconnectsWhileTheExecutorIsBlocked() = runBlocking {
        withTimeout(5_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val executor = Dispatchers.IO.limitedParallelism(1)
            val runtime = FakePlaybackRuntime(dispatcher, executor = executor)
            val session = PlaybackSession(runtime, this, {}, connectTimeoutMs = 50)
            val gate = BlockingGate()
            val blocked = launch(executor) { gate.block() }
            try {
                gate.entered.await()
                val reply = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false))
                }
                val attempt = runtime.connections.receive()
                withTimeout(1_000) {
                    assertEquals(PlaybackProblem.DISCONNECTED, reply.await())
                    attempt.cancelled.await()
                }
                // A late Media3 callback cannot resurrect the expired attempt.
                runtime.playbackGeneration = Any()
                attempt.connect()
            } finally {
                gate.release()
                blocked.join()
            }
            withContext(executor) { assertTrue(runtime.setQueueCalls.isEmpty()) }
        }
    }

    @Test
    fun commandsEnforceSelectionLoadToggleAndSeekableAgainstHostSnapshot() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 7uL,
                state = FfiPlaybackState.PLAYING,
                toggleWillPause = true,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(7uL, 1_000uL, 60_000uL, 0uL, true, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)
                assertTrue(events.receive() is Position)
                val conn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // START checks selection + load and forwards expected values to host.
                assertNull(session.send(PlaybackCommand(PlaybackAction.START, "b", "a", 7L, true, false)))
                assertEquals(listOf(SetQueueCall(listOf("b"), 0uL, "a", 7uL)), runtime.setQueueCalls)
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.START, "b", "a", 8L, true, false)),
                )
                assertEquals(1, runtime.setQueueCalls.size)

                // TOGGLE checks selection, load, and toggleWillPause, and propagates host false as UNAVAILABLE.
                assertNull(session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 7L, true, false)))
                assertEquals(listOf(ToggleCall("a", 7uL, true)), runtime.toggleCalls)
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 7L, false, false)),
                )
                assertEquals(1, runtime.toggleCalls.size)
                runtime.toggleHandler = { _, _, _ -> false }
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 7L, true, false)),
                )
                assertEquals(2, runtime.toggleCalls.size)

                // SEEK succeeds when seekable=true, rejects negative positions, and rechecks host seekable=false.
                assertNull(session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 7L, true, false, 15_000L)))
                assertEquals(listOf(SeekCall("a", 7uL, 15_000uL)), runtime.seekCalls)
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 7L, true, false, -1L)),
                )
                runtime.snapshot = runtime.snapshot.copy(seekable = false)
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 7L, true, false, 15_000L)),
                )
                assertEquals(1, runtime.seekCalls.size)

                // Restored suspended selection (loadId == null) still allows seek when seekable == true.
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("a"),
                    loadId = null,
                    state = FfiPlaybackState.PAUSED,
                    toggleWillPause = false,
                    seekable = true,
                )
                assertNull(session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", null, false, false, 5_000L)))
                assertEquals(SeekCall("a", null, 5_000uL), runtime.seekCalls.last())
                runtime.seekHandler = { _, _, _ -> false }
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", null, false, false, 5_000L)),
                )
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun olderLikesAllowPlaybackRemovalAndUndoWithoutRecentImports() = runBlocking {
        withTimeout(3_000) {
            val runtime = FakePlaybackRuntime(coroutineContext[ContinuationInterceptor] as CoroutineDispatcher)
            runtime.preview = listOf("a")
            runtime.items["a"] = mediaItem("a").copy(liked = true)
            val id = "older"
            runtime.items[id] = mediaItem(id).copy(liked = true)
            val session = PlaybackSession(runtime, this, {})
            val observer = launch { session.observe() }
            try {
                val start = async { session.send(PlaybackCommand(PlaybackAction.START, id, null, null, false, true, fromLikedTracks = true)) }
                runtime.playbackGeneration = Any()
                runtime.connections.receive().connect()
                assertNull(start.await())
                assertEquals(listOf(id), runtime.setQueueCalls.single().mediaIds)
                val remove = PlaybackCommand(PlaybackAction.FAVORITE, id, null, null, false, true, fromLikedTracks = true)
                assertNull(session.send(remove))
                assertEquals(PlaybackProblem.UNAVAILABLE, session.send(remove.copy(mediaId = "a", liked = false)))
                // A separate removal in the player must not consume the Library undo.
                assertNull(session.send(remove.copy(mediaId = "a", fromLikedTracks = null)))
                assertEquals(PlaybackProblem.UNAVAILABLE, session.send(remove.copy(liked = false, fromLikedTracks = null)))
                assertNull(session.send(remove.copy(liked = false)))
                assertEquals(listOf(false, false, true), runtime.likeCalls.map { it.liked })
                val heard = remove.copy(fromLikedTracks = null, fromListening = true)
                assertEquals(PlaybackProblem.UNAVAILABLE, session.send(heard))
                runtime.heardIds = setOf(id)
                assertNull(session.send(heard))
                assertEquals(PlaybackProblem.UNAVAILABLE, session.send(heard))
                assertNull(session.send(heard.copy(action = PlaybackAction.START, liked = false)))
                assertEquals(listOf(id), runtime.setQueueCalls.last().mediaIds)
                assertNull(session.send(heard.copy(liked = false)))
                assertEquals(listOf(false, true), runtime.likeCalls.takeLast(2).map { it.liked })
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun firstImportBecomesPlayableAndLikeableWithoutPreviewIds() = runBlocking {
        withTimeout(3_000) {
            val runtime = FakePlaybackRuntime(coroutineContext[ContinuationInterceptor] as CoroutineDispatcher)
            runtime.preview = emptyList()
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend)
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertNull((events.receive() as Player).track)
                val id = "import"
                runtime.items[id] = mediaItem(id)
                runtime.imported = listOf(id)
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                val player = events.receive() as Player
                assertEquals(id, player.track?.id)
                assertEquals(true, player.choices?.single()?.imported)
                val reads = runtime.importReads
                assertNull(session.send(PlaybackCommand(PlaybackAction.FAVORITE, id, null, null, false, false)))
                assertTrue(runtime.likeCalls.single().liked)
                val start = async { session.send(PlaybackCommand(PlaybackAction.START, id, null, null, false, true)) }
                runtime.playbackGeneration = Any()
                runtime.connections.receive().connect()
                assertNull(start.await())
                assertEquals(listOf(id), runtime.setQueueCalls.single().mediaIds)
                assertEquals(reads, runtime.importReads)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun favoriteWorksDisconnectedWhenUnselectedAndRequiresConnectionWhenSelected() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.items["restored"] = mediaItem("restored")
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                // Unselected FAVORITE bypasses Media3 connection and toggles liked idempotently.
                assertNull(session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false)))
                assertEquals(1, runtime.likeCalls.size)
                assertEquals("a", runtime.likeCalls.single().mediaId)
                assertTrue(runtime.likeCalls.single().liked)
                assertTrue(runtime.connections.tryReceive().isFailure)

                // Duplicate tap with stale liked=false is a no-op once item.liked is already true.
                assertNull(session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false)))
                assertEquals(1, runtime.likeCalls.size)

                // Unselected FAVORITE rejects non-preview or missing items.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "restored", null, null, false, false)),
                )
                runtime.items.remove("b")
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "b", null, null, false, false)),
                )

                // Selected non-preview restored track requires connection before FAVORITE succeeds.
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("restored"),
                    loadId = null,
                    state = FfiPlaybackState.PAUSED,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertTrue(events.receive() is Player)
                val conn = runtime.connections.receive()

                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "restored", "restored", null, false, false)),
                )
                assertEquals(1, runtime.likeCalls.size)

                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())

                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "restored", "restored", null, false, false)),
                )
                assertEquals(2, runtime.likeCalls.size)
                assertEquals("restored", runtime.likeCalls.last().mediaId)
                assertTrue(runtime.likeCalls.last().liked)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun hostExceptionsPlayerErrorsAndObservationFailureMapToTypedProblems() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 3uL,
                state = FfiPlaybackState.PAUSED,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(3uL, 0uL, 60_000uL, 0uL, false, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)

            val observer = launch {
                observePlayback(events::trySend) { forward ->
                    val session = PlaybackSession(runtime, this, forward, tick = { awaitCancellation() })
                    // Exercise dispatch exception mapping inside the active session.
                    val sessionJob = launch { session.observe() }
                    try {
                        assertEquals(Connection(false), events.receive())
                        assertTrue(events.receive() is Player)
                        assertTrue(events.receive() is Position)
                        val conn = runtime.connections.receive()
                        runtime.playbackGeneration = Any()
                        conn.connect()
                        assertEquals(Connection(true), events.receive())

                        val expectedExceptions = listOf(
                            FfiException.Storage("disk") to PlaybackProblem.STORAGE,
                            FfiException.Offline("net") to PlaybackProblem.OFFLINE,
                            FfiException.NotFound("missing") to PlaybackProblem.UNAVAILABLE,
                            FfiException.Plugin("boom") to PlaybackProblem.FAILED,
                        )
                        for ((error, expected) in expectedExceptions) {
                            runtime.toggleHandler = { _, _, _ -> throw error }
                            assertEquals(
                                expected,
                                session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 3L, false, false)),
                            )
                        }

                        val expectedPlayerErrors = listOf(
                            FfiPlayerError.Storage to PlaybackProblem.STORAGE,
                            FfiPlayerError.Offline to PlaybackProblem.OFFLINE,
                            FfiPlayerError.Revoked to PlaybackProblem.UNAVAILABLE,
                            FfiPlayerError.HttpStatus(503u) to PlaybackProblem.FAILED,
                        )
                        for ((index, entry) in expectedPlayerErrors.withIndex()) {
                            val (error, expected) = entry
                            runtime.snapshot = runtime.snapshot.copy(lastError = error)
                            runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, (index + 1).toULong())
                            val player = events.receive() as Player
                            assertEquals(expected, player.problem)
                        }

                        // Trigger an observation failure; observePlayback must disconnect and emit STORAGE.
                        runtime.playerSnapshotHook = { throw FfiException.Storage("corrupt") }
                        runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 99uL)
                        sessionJob.join()
                    } catch (error: Throwable) {
                        sessionJob.cancelAndJoin()
                        throw error
                    }
                }
            }

            observer.join()
            assertEquals(Connection(false), events.receive())
            assertEquals(
                Player(
                    choices = emptyList(),
                    playing = false,
                    selected = false,
                    problem = PlaybackProblem.STORAGE,
                    seekable = false,
                ),
                events.receive(),
            )
            assertTrue(events.tryReceive().isFailure)
        }
    }

    @Test
    fun disconnectAndGenerationChangesFenceQueuedCommandsWithoutReplay() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val gatedExecutor = GatedDispatcher(dispatcher)
            val runtime = FakePlaybackRuntime(dispatcher, executor = gatedExecutor)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 4uL,
                state = FfiPlaybackState.PAUSED,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(4uL, 0uL, 60_000uL, 0uL, false, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)
                assertTrue(events.receive() is Position)
                val conn = runtime.connections.receive()
                val token1 = Any()
                runtime.playbackGeneration = token1
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // Unexpected disconnect rejects selected commands immediately instead of waiting for reconnect.
                conn.disconnect()
                assertEquals(Connection(false), events.receive())
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 4L, false, false)),
                )
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 4L, false, false, 1_000L)),
                )
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.START, "b", "a", 4L, false, false)),
                )
                assertTrue(runtime.toggleCalls.isEmpty())
                assertTrue(runtime.seekCalls.isEmpty())
                assertTrue(runtime.setQueueCalls.isEmpty())

                // Reconnect on token2 restores command delivery.
                val token2 = Any()
                runtime.playbackGeneration = token2
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // Media3 can replace just the controller while the service and load stay alive.
                val seek = PlaybackCommand(PlaybackAction.SEEK, "a", "a", 4L, false, false, 1_000L)
                gatedExecutor.pauseNext()
                val queuedSeek = async { session.send(seek) }
                gatedExecutor.awaitPaused()
                conn.disconnect()
                assertEquals(Connection(false), events.receive())
                conn.connect()
                assertEquals(Connection(true), events.receive())
                gatedExecutor.release()
                assertEquals(PlaybackProblem.DISCONNECTED, queuedSeek.await())
                assertTrue(runtime.seekCalls.isEmpty())
                assertNull(session.send(seek))
                assertEquals(listOf(SeekCall("a", 4uL, 1_000uL)), runtime.seekCalls)

                // Pause the next executor dispatch, rotate playbackGeneration to token3, then release.
                gatedExecutor.pauseNext()
                val queuedToggle = async {
                    session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 4L, false, false))
                }
                gatedExecutor.awaitPaused()
                val token3 = Any()
                runtime.playbackGeneration = token3
                // Service teardown may precede the disconnect callback.
                gatedExecutor.release()
                assertEquals(PlaybackProblem.DISCONNECTED, queuedToggle.await())
                assertTrue(runtime.toggleCalls.isEmpty())
                conn.disconnect()
                assertEquals(Connection(false), events.receive())
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // A fresh command on token3 succeeds.
                assertNull(session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 4L, false, false)))
                assertEquals(1, runtime.toggleCalls.size)
            } finally {
                gatedExecutor.release()
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun staleLeaseFastFailsWithoutQueueingOntoExecutor() = runBlocking {
        withTimeout(5_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val backingExecutor = Dispatchers.IO.limitedParallelism(1)
            val countingExecutor = CountingDispatcher(backingExecutor)
            val runtime = FakePlaybackRuntime(dispatcher, executor = countingExecutor)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 4uL,
                state = FfiPlaybackState.PAUSED,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(4uL, 0uL, 60_000uL, 0uL, false, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })

            val observer = launch { session.observe() }
            val gate = BlockingGate()
            var blocked: kotlinx.coroutines.Job? = null
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)
                assertTrue(events.receive() is Position)
                val conn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // Block the backing executor so any attempt to hop onto runtime.executor would stall.
                blocked = launch(backingExecutor) { gate.block() }
                gate.entered.await()
                val dispatchesBefore = countingExecutor.dispatches

                // Supersede playbackGeneration while currentLease is still held by the same controller.
                runtime.playbackGeneration = Any()
                withTimeout(1_000) {
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 4L, false, false)),
                    )
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 4L, false, false, 1_000L)),
                    )
                }
                assertEquals(dispatchesBefore, countingExecutor.dispatches)
            } finally {
                gate.release()
                blocked?.join()
                observer.cancelAndJoin()
            }
            assertTrue(runtime.toggleCalls.isEmpty())
            assertTrue(runtime.seekCalls.isEmpty())
        }
    }

    @Test
    fun postSnapshotDisconnectReturnsDisconnectedInsteadOfUnavailable() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 4uL,
                state = FfiPlaybackState.PAUSED,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(4uL, 0uL, 60_000uL, 0uL, false, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })

            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)
                assertTrue(events.receive() is Position)
                val conn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())

                // Disconnect occurs during host.playerSnapshot() while returning a mismatched snapshot.
                runtime.playerSnapshotHook = {
                    conn.disconnect()
                    snapshotOf()
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 4L, false, false)),
                )
                assertEquals(Connection(false), events.receive())
                assertTrue(runtime.toggleCalls.isEmpty())

                // Reconnect, then rotate playbackGeneration during host.playerSnapshot() with a mismatched snapshot.
                runtime.playerSnapshotHook = null
                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())

                runtime.playerSnapshotHook = {
                    runtime.playbackGeneration = Any()
                    snapshotOf(
                        currentItem = runtime.items.getValue("b"),
                        loadId = 9uL,
                        state = FfiPlaybackState.PLAYING,
                        toggleWillPause = true,
                        seekable = false,
                    )
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 4L, false, false, 1_000L)),
                )
                assertTrue(runtime.seekCalls.isEmpty())
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun staleFirstStartCannotTearDownANewerStartOnTheSameRetryJob() = runBlocking {
        withTimeout(3_000) {
            for (alreadyReconnected in listOf(true, false)) {
                val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
                val executor = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, executor = executor)
                val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
                val session = PlaybackSession(runtime, this, events::trySend)
                val observer = launch { session.observe() }
                try {
                    assertEquals(Connection(false), events.receive())
                    assertTrue(events.receive() is Player)
                    executor.pauseNext()
                    val first = async {
                        session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false))
                    }
                    val attempt = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    attempt.connect()
                    assertEquals(Connection(true), events.receive())
                    executor.awaitPaused()
                    attempt.disconnect()
                    assertEquals(Connection(false), events.receive())
                    if (alreadyReconnected) {
                        attempt.connect()
                        assertEquals(Connection(true), events.receive())
                    }

                    // Enter send before releasing the old command, even when waiting for a lease.
                    executor.pauseNext()
                    val newer = async(start = CoroutineStart.UNDISPATCHED) {
                        session.send(PlaybackCommand(PlaybackAction.START, "b", null, null, false, false))
                    }
                    if (alreadyReconnected) executor.awaitPaused()
                    executor.releaseNext()
                    assertEquals(PlaybackProblem.DISCONNECTED, first.await())
                    assertTrue(events.tryReceive().isFailure)
                    assertFalse(attempt.cancelled.isCompleted)
                    if (!alreadyReconnected) {
                        attempt.connect()
                        assertEquals(Connection(true), events.receive())
                        executor.awaitPaused()
                    }
                    executor.releaseNext()
                    assertNull(newer.await())
                    assertEquals(listOf(SetQueueCall(listOf("b"), 0uL, null, null)), runtime.setQueueCalls)
                } finally {
                    executor.release()
                    observer.cancelAndJoin()
                }
            }
        }
    }

    @Test
    fun delayedDisconnectFromCancelledConnectionCannotClobberReplacement() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val ticks = Channel<Unit>(Channel.RENDEZVOUS)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { ticks.receive() })

            val observer = launch { session.observe() }
            var conn1: ConnectionAttempt? = null
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                // First START connects on attempt 1, then fails host admission and cancels attempt 1.
                runtime.setQueueHandler = { _, _, _, _ -> false }
                val firstStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false))
                }
                conn1 = runtime.connections.receive()
                conn1.delayDisconnect = true
                val token1 = Any()
                runtime.playbackGeneration = token1
                conn1.connect()
                assertEquals(Connection(true), events.receive())
                assertEquals(PlaybackProblem.UNAVAILABLE, firstStart.await())
                conn1.cancelled.await()
                assertEquals(Connection(false), events.tryReceive().getOrNull())

                // Immediately start again while conn1's onDisconnected cleanup is still in flight.
                runtime.setQueueHandler = { mediaIds, _, _, _ ->
                    val item = runtime.items.getValue(mediaIds.single())
                    runtime.snapshot = snapshotOf(
                        currentItem = item,
                        loadId = 1uL,
                        state = FfiPlaybackState.PAUSED,
                        seekable = true,
                    )
                    runtime.playhead = FfiPlayheadSnapshot(1uL, 0uL, 60_000uL, 0uL, false, 0)
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                    true
                }
                val secondStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false))
                }
                val conn2 = runtime.connections.receive()
                // Attempt 2 must wait for its own connection rather than reusing token1.
                assertTrue(secondStart.isActive)

                val token2 = Any()
                runtime.playbackGeneration = token2
                conn2.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(secondStart.await())
                assertTrue(events.receive() is Player)
                assertTrue(events.receive() is Position)

                // Now conn1's delayed onDisconnected finally runs; it must not drop conn2.
                conn1.releaseDisconnect()
                conn1.finished.await()
                assertTrue(events.tryReceive().isFailure)

                // Commands on conn2 must still succeed.
                val problem = session.send(
                    PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 1L, false, false),
                )
                assertNull(problem)
                assertEquals(1, runtime.toggleCalls.size)
            } finally {
                conn1?.releaseDisconnect()
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun relistenTearsDownPreviousSessionWithoutStaleEventsAndRestoresNewSession() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.snapshot = snapshotOf(
                currentItem = runtime.items.getValue("a"),
                loadId = 3uL,
                state = FfiPlaybackState.PAUSED,
                seekable = true,
            )
            runtime.playhead = FfiPlayheadSnapshot(3uL, 4_000uL, 60_000uL, 0uL, false, 0)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val sessions = Channel<PlaybackSession>(Channel.UNLIMITED)

            val listener1 = launch {
                observePlayback(events::trySend) { forward ->
                    val session = PlaybackSession(runtime, this, forward, tick = { awaitCancellation() })
                    sessions.send(session)
                    session.observe()
                }
            }
            var conn1: ConnectionAttempt? = null
            var listener2 = launch {}
            listener2.join()
            try {
                val session1 = sessions.receive()
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)
                assertEquals(Position(3L, 4_000L, 60_000L, false), events.receive())
                conn1 = runtime.connections.receive()
                conn1.delayDisconnect = true
                val token1 = Any()
                runtime.playbackGeneration = token1
                conn1.connect()
                assertEquals(Connection(true), events.receive())

                // Relisten cancels listener1 while conn1 cleanup is delayed, then starts listener2.
                listener1.cancel()
                conn1.cancelled.await()
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session1.send(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 3L, false, false)),
                )

                listener2 = launch {
                    observePlayback(events::trySend) { forward ->
                        val session = PlaybackSession(runtime, this, forward, tick = { awaitCancellation() })
                        sessions.send(session)
                        session.observe()
                    }
                }
                val session2 = sessions.receive()
                assertEquals(Connection(false), events.receive())
                val restored = events.receive() as Player
                assertEquals("a", restored.track?.id)
                assertEquals(3L, restored.loadId)
                assertTrue(restored.selected)
                assertTrue(restored.seekable)
                assertEquals(Position(3L, 4_000L, 60_000L, false), events.receive())

                val conn2 = runtime.connections.receive()
                val token2 = Any()
                runtime.playbackGeneration = token2
                conn2.connect()
                assertEquals(Connection(true), events.receive())

                // Releasing conn1's delayed disconnect must not emit stale events over listener2.
                conn1.releaseDisconnect()
                listener1.join()
                assertTrue(events.tryReceive().isFailure)

                assertNull(session2.send(PlaybackCommand(PlaybackAction.SEEK, "a", "a", 3L, false, false, 9_000L)))
                assertEquals(listOf(SeekCall("a", 3uL, 9_000uL)), runtime.seekCalls)
                assertTrue(runtime.toggleCalls.isEmpty())
            } finally {
                conn1?.releaseDisconnect()
                listener1.cancelAndJoin()
                listener2.cancelAndJoin()
            }
        }
    }

    @Test
    fun pigeonBinaryChannelsRoundTripEventsCommandsAndHostForwarding() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher)
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })

                bridge.attach(messenger)
                try {
                    assertTrue(SEND_CHANNEL in messenger.handlers)
                    assertTrue(EVENTS_CHANNEL in messenger.handlers)

                    // Before EventChannel listen, PlaybackApi.send over binary channel returns DISCONNECTED.
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false)),
                    )
                    assertTrue(runtime.setQueueCalls.isEmpty())

                    // Real EventChannel listen wires PlaybackEventsStreamHandler -> PlaybackSession -> binary events.
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    val initial = messenger.events.receive() as Player
                    assertEquals(listOf("a", "b"), initial.choices?.map { it.id })
                    assertEquals("a", initial.track?.id)
                    assertFalse(initial.selected)

                    // Unselected FAVORITE roundtrips through PlaybackApi.setUp binary channel to VehicouleHostInterface.
                    assertNull(
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false)),
                    )
                    assertEquals(1, runtime.likeCalls.size)
                    assertEquals("a", runtime.likeCalls.single().mediaId)
                    assertTrue(runtime.likeCalls.single().liked)

                    // First START connects lazily, streams Connection(true) over EventChannel, and forwards to host.
                    val startReply = async {
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.START, "b", null, null, false, false))
                    }
                    val conn = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    assertNull(startReply.await())
                    assertEquals(listOf(SetQueueCall(listOf("b"), 0uL, null, null)), runtime.setQueueCalls)

                    // Host snapshot + playhead updates stream binary Player and Position events.
                    runtime.snapshot = snapshotOf(
                        currentItem = runtime.items.getValue("b"),
                        loadId = 7uL,
                        state = FfiPlaybackState.PLAYING,
                        toggleWillPause = true,
                        seekable = true,
                    )
                    runtime.playhead = FfiPlayheadSnapshot(7uL, 12_000uL, 60_000uL, 0uL, true, 0)
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                    val selected = messenger.events.receive() as Player
                    assertEquals("b", selected.track?.id)
                    assertEquals(7L, selected.loadId)
                    assertTrue(selected.selected)
                    assertTrue(selected.playing)
                    assertTrue(selected.seekable)
                    assertEquals(Position(7L, 12_000L, 60_000L, true), messenger.events.receive())

                    // TOGGLE, SEEK, and FfiException -> PlaybackProblem replies roundtrip through binary codec.
                    assertNull(
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.TOGGLE, "b", "b", 7L, true, false)),
                    )
                    assertEquals(listOf(ToggleCall("b", 7uL, true)), runtime.toggleCalls)

                    assertNull(
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.SEEK, "b", "b", 7L, true, false, 15_000L)),
                    )
                    assertEquals(listOf(SeekCall("b", 7uL, 15_000uL)), runtime.seekCalls)

                    runtime.seekHandler = { _, _, _ -> throw FfiException.Offline("net") }
                    assertEquals(
                        PlaybackProblem.OFFLINE,
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.SEEK, "b", "b", 7L, true, false, 20_000L)),
                    )

                    bridge.detach(messenger)
                    conn.cancelled.await()
                    assertTrue(messenger.handlers.isEmpty())
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun pigeonEventChannelLifecycleStopRestartCancelAndRelisten() = runBlocking {
        withTimeout(5_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, executor = Dispatchers.IO.limitedParallelism(1))
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("a"),
                    loadId = 5uL,
                    state = FfiPlaybackState.PAUSED,
                    seekable = true,
                )
                runtime.playhead = FfiPlayheadSnapshot(5uL, 4_000uL, 60_000uL, 0uL, false, 0)
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })

                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertTrue(messenger.events.receive() is Player)
                    assertEquals(Position(5L, 4_000L, 60_000L, false), messenger.events.receive())
                    val conn1 = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn1.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    // The generated command coroutine outlives the session, even inside a host getter.
                    val gate = BlockingGate()
                    runtime.playerSnapshotHook = {
                        gate.block()
                        runtime.snapshot
                    }
                    val pending = async {
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 5L, false, false))
                    }
                    try {
                        gate.entered.await()
                        owner.registry.currentState = Lifecycle.State.CREATED
                        conn1.cancelled.await()
                    } finally {
                        gate.release()
                    }
                    assertEquals(PlaybackProblem.DISCONNECTED, pending.await())
                    runtime.playerSnapshotHook = null
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 5L, false, false)),
                    )
                    assertTrue(runtime.toggleCalls.isEmpty())

                    // Restarting the activity restores observation and command delivery.
                    owner.registry.currentState = Lifecycle.State.STARTED
                    assertEquals(Connection(false), messenger.events.receive())
                    assertTrue(messenger.events.receive() is Player)
                    assertEquals(Position(5L, 4_000L, 60_000L, false), messenger.events.receive())
                    val conn2 = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn2.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    assertNull(
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 5L, false, false)),
                    )
                    assertEquals(1, runtime.toggleCalls.size)

                    // Relisten replaces the active subscription cleanly; cancel tears it down.
                    messenger.invokeEventChannel("listen")
                    conn2.cancelled.await()
                    assertEquals(Connection(false), messenger.events.receive())
                    assertTrue(messenger.events.receive() is Player)
                    assertEquals(Position(5L, 4_000L, 60_000L, false), messenger.events.receive())
                    val conn3 = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn3.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    messenger.invokeEventChannel("cancel")
                    conn3.cancelled.await()
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        messenger.sendCommand(PlaybackCommand(PlaybackAction.TOGGLE, "a", "a", 5L, false, false)),
                    )
                    assertEquals(1, runtime.toggleCalls.size)
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun libraryReadsExpireOnInvalidationAndReattachmentWhilePlaybackContinues() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val item = mediaItem("saved", liked = true)
                runtime.preview = emptyList()
                runtime.items[item.id] = item
                runtime.snapshot = snapshotOf(
                    currentItem = item, loadId = 7uL, state = FfiPlaybackState.PLAYING, toggleWillPause = true,
                )
                runtime.playhead = FfiPlayheadSnapshot(7uL, 4_000uL, 60_000uL, 0uL, true, 0)
                runtime.playbackGeneration = Any()
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val invalidated = BlockingGate()
                val detached = BlockingGate()
                suspend fun listen(position: Long, revision: Long): ConnectionAttempt {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    val player = messenger.events.receive() as Player
                    assertEquals(revision, player.libraryRevision)
                    assertEquals(7L, player.loadId)
                    assertEquals(item.id, player.track?.id)
                    assertTrue(player.playing)
                    assertEquals(Position(7L, position, 60_000L, true), messenger.events.receive())
                    val connection = runtime.connections.receive()
                    connection.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    return connection
                }
                bridge.attach(messenger)
                try {
                    val first = listen(4_000L, 0L)
                    val page = FfiMusicPage(
                        listOf(item),
                        FfiMusicOverview(
                            savedTracks = 2,
                            likedTracks = 1,
                            hasHistory = true,
                            hasAlbums = true,
                            hasArtists = false,
                        ),
                    )
                    runtime.readMusic = { offset, limit ->
                        assertEquals(0u, offset)
                        assertEquals(4u, limit)
                        invalidated.block()
                        page
                    }
                    val stale = async { messenger.musicPage(0) }
                    invalidated.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    invalidated.release()
                    assertNull(stale.await())
                    assertNull(messenger.musicPage(0))
                    assertFalse(first.cancelled.isCompleted)
                    runtime.readMusic = { _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.musicPage(1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.musicPage(1, -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.musicPage(1, 0, 101)?.problem)
                    runtime.readMusic = { _, _ -> detached.block(); page }
                    val old = async { messenger.musicPage(1) }
                    detached.entered.await()
                    messenger.invokeEventChannel("cancel")
                    first.cancelled.await()
                    runtime.playhead = runtime.playhead.copy(positionMs = 8_000uL)
                    runtime.readMusic = { _, _ -> page }
                    listen(8_000L, 1L)
                    detached.release()
                    assertNull(old.await())
                    val fresh = requireNotNull(messenger.musicPage(1))
                    assertEquals(MusicOverview(2, 1, true, true, false), fresh.overview)
                    assertEquals(item.id, fresh.tracks.single().id)
                    assertNull(messenger.history(0))
                    val history = requireNotNull(messenger.history(1))
                    assertEquals(listOf(42L, 41L), history.tracks.map { it.listening?.occurrence })
                    assertTrue(history.tracks.all { it.id == item.id && it.liked })
                    assertTrue(runtime.toggleCalls.isEmpty())
                    assertTrue(runtime.setQueueCalls.isEmpty())
                } finally {
                    invalidated.release()
                    detached.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun directoryAndDetailPagesMapMetadataValidateDestinationsAndExpireOnInvalidationOrDetach() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val album = destinationItem("alb-1", artist = false, title = "Discovery", artists = listOf("Band"), liked = true)
                val artist = destinationItem("art-1", artist = true, title = "Band", artists = emptyList(), liked = false)
                val discTwoTrack = mediaItem("trk-2", liked = false).copy(
                    title = "Part Two",
                    artists = listOf("Band"),
                    discNumber = 2u,
                    trackNumber = 3u,
                )
                runtime.destinations[album.id] = album
                runtime.destinations[artist.id] = artist
                runtime.readDirectory = { artists, favoritesOnly, _, _ ->
                    if (artists) {
                        if (favoritesOnly) emptyList() else listOf(artist)
                    } else {
                        listOf(album)
                    }
                }
                var detailReads = 0
                runtime.readDetail = { parentId, _, _ ->
                    detailReads++
                    assertEquals(album.id, parentId)
                    listOf(discTwoTrack)
                }
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val dirGate = BlockingGate()
                val detailGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen (no active session): reads return null and mutations return DISCONNECTED.
                    assertNull(messenger.directoryPage(0))
                    assertNull(messenger.detailPage(0, album.id))
                    assertEquals(PlaybackProblem.DISCONNECTED, messenger.favoriteDestination(0, album.id, true))

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    val albums = requireNotNull(messenger.directoryPage(0, artists = false, favoritesOnly = false))
                    assertEquals(
                        listOf(MusicDestination("alb-1", "Discovery", false, true, "Band", null)),
                        albums.items,
                    )
                    val artistsPage = requireNotNull(messenger.directoryPage(0, artists = true, favoritesOnly = false))
                    assertEquals(
                        listOf(MusicDestination("art-1", "Band", true, false, null, null)),
                        artistsPage.items,
                    )
                    val favArtists = requireNotNull(messenger.directoryPage(0, artists = true, favoritesOnly = true))
                    assertTrue(favArtists.items.isEmpty())

                    val detail = requireNotNull(messenger.detailPage(0, album.id))
                    val track = detail.tracks.single()
                    assertEquals("trk-2", track.id)
                    assertEquals(2L, track.discNumber)
                    assertEquals(3L, track.trackNumber)
                    assertEquals(album.id, track.parentId)

                    // Unvalidated or blank destinations fail without calling musicDetail.
                    val readsBefore = detailReads
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.detailPage(0, "unknown")?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.detailPage(0, "   ")?.problem)
                    assertEquals(readsBefore, detailReads)

                    // Bounds validation and FfiException mapping.
                    assertEquals(PlaybackProblem.FAILED, messenger.directoryPage(0, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.directoryPage(0, limit = 101)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.detailPage(0, album.id, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.detailPage(0, album.id, limit = 0)?.problem)
                    runtime.readDirectory = { _, _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.directoryPage(0)?.problem)

                    // In-flight directory and detail reads expire when Library revision advances.
                    runtime.readDirectory = { _, _, _, _ -> dirGate.block(); listOf(album) }
                    runtime.readDetail = { _, _, _ -> detailGate.block(); listOf(discTwoTrack) }
                    val staleDir = async { messenger.directoryPage(0) }
                    val staleDetail = async { messenger.detailPage(0, album.id) }
                    dirGate.entered.await()
                    detailGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    dirGate.release()
                    detailGate.release()
                    assertNull(staleDir.await())
                    assertNull(staleDetail.await())
                    assertNull(messenger.directoryPage(0))
                    assertNull(messenger.detailPage(0, album.id))

                    // Detach during an in-flight detail read expires the old call while relisten serves fresh reads.
                    runtime.readDetail = { _, _, _ -> detachGate.block(); listOf(discTwoTrack) }
                    val oldDetail = async { messenger.detailPage(1, album.id) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    runtime.readDetail = { _, _, _ -> listOf(discTwoTrack) }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    detachGate.release()
                    assertNull(oldDetail.await())
                    assertEquals("trk-2", messenger.detailPage(1, album.id)?.tracks?.single()?.id)
                } finally {
                    dirGate.release()
                    detailGate.release()
                    detachGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun favoriteDestinationValidatesLocalDestinationAppliesDesiredValueAndFencesRevisionsAndTeardown() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, executor = Dispatchers.IO.limitedParallelism(1))
                val album = destinationItem("alb-1", artist = false, title = "Discovery", liked = false)
                runtime.destinations[album.id] = album
                runtime.setLikedHandler = { id, liked, _ ->
                    runtime.destinations[id]?.let { runtime.destinations[id] = it.copy(liked = liked) }
                    runtime.items[id]?.let { runtime.items[id] = it.copy(liked = liked) }
                }
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val revGate = BlockingGate()
                val stopGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Stale revision, blank ID, and unknown destinations are rejected without calling setLiked.
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.favoriteDestination(99, album.id, true))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.favoriteDestination(0, " ", true))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.favoriteDestination(0, "missing", true))
                    assertTrue(runtime.likeCalls.isEmpty())

                    // Desired value true writes once; duplicate true is an idempotent no-op; false clears it.
                    assertNull(messenger.favoriteDestination(0, album.id, true))
                    assertEquals(1, runtime.likeCalls.size)
                    assertEquals(album.id, runtime.likeCalls.single().mediaId)
                    assertTrue(runtime.likeCalls.single().liked)
                    assertNull(messenger.favoriteDestination(0, album.id, true))
                    assertEquals(1, runtime.likeCalls.size)
                    assertNull(messenger.favoriteDestination(0, album.id, false))
                    assertEquals(2, runtime.likeCalls.size)
                    assertFalse(runtime.likeCalls.last().liked)

                    // Revision bump while musicDestination is in flight rejects mutation cleanly.
                    runtime.readDestination = { id ->
                        revGate.block()
                        runtime.destinations[id]
                    }
                    val staleFav = async { messenger.favoriteDestination(0, album.id, true) }
                    revGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    revGate.release()
                    assertEquals(PlaybackProblem.UNAVAILABLE, staleFav.await())
                    assertEquals(2, runtime.likeCalls.size)

                    // Activity stop while musicDestination is in flight returns DISCONNECTED without mutating.
                    runtime.readDestination = { id ->
                        stopGate.block()
                        runtime.destinations[id]
                    }
                    val stoppedFav = async { messenger.favoriteDestination(1, album.id, true) }
                    stopGate.entered.await()
                    owner.registry.currentState = Lifecycle.State.CREATED
                    stopGate.release()
                    assertEquals(PlaybackProblem.DISCONNECTED, stoppedFav.await())
                    assertEquals(2, runtime.likeCalls.size)

                    // Restarting restores favoriteDestination and propagates FfiException.
                    runtime.readDestination = { id -> runtime.destinations[id] }
                    owner.registry.currentState = Lifecycle.State.STARTED
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    runtime.setLikedHandler = { _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.favoriteDestination(1, album.id, true))
                } finally {
                    revGate.release()
                    stopGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun parentValidatedTrackCommandsAllowAlbumAndArtistMembersWithoutBreakingLikedUndo() = runBlocking {
        withTimeout(5_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.preview = listOf("a")
            val likedTrack = mediaItem("liked-old", liked = true)
            val albumTrack = mediaItem("trk-9", liked = false)
            runtime.items[likedTrack.id] = likedTrack
            runtime.items[albumTrack.id] = albumTrack
            runtime.memberships.add("alb-1" to albumTrack.id)
            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                // Without valid membership, an older unliked track cannot start or be favorited.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, albumTrack.id, null, null, false, false)),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(
                        PlaybackCommand(
                            PlaybackAction.FAVORITE,
                            albumTrack.id,
                            null,
                            null,
                            false,
                            false,
                            parentId = "alb-other",
                        ),
                    ),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(
                        PlaybackCommand(
                            PlaybackAction.FAVORITE,
                            albumTrack.id,
                            null,
                            null,
                            false,
                            false,
                            parentId = " ",
                        ),
                    ),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(
                        PlaybackCommand(
                            PlaybackAction.FAVORITE,
                            albumTrack.id,
                            null,
                            null,
                            false,
                            false,
                            fromLikedTracks = true,
                            parentId = "alb-1",
                        ),
                    ),
                )

                // Record a Liked-tracks removal so we can verify detail favorites do not clobber undo.
                val removeLiked = PlaybackCommand(
                    PlaybackAction.FAVORITE,
                    likedTrack.id,
                    null,
                    null,
                    false,
                    true,
                    fromLikedTracks = true,
                )
                assertNull(session.send(removeLiked))

                // Host-validated parentId allows disconnected FAVORITE, rejects stale liked value, and preserves undo.
                val likeAlbumTrack = PlaybackCommand(
                    PlaybackAction.FAVORITE,
                    albumTrack.id,
                    null,
                    null,
                    false,
                    false,
                    parentId = "alb-1",
                )
                assertNull(session.send(likeAlbumTrack))
                assertEquals(PlaybackProblem.UNAVAILABLE, session.send(likeAlbumTrack))
                assertNull(session.send(likeAlbumTrack.copy(liked = true)))
                assertNull(session.send(removeLiked.copy(liked = false)))
                assertEquals(listOf(false, true, false, true), runtime.likeCalls.map { it.liked })

                // Host-validated parentId allows START for an older unliked album/artist member.
                val start = async {
                    session.send(
                        PlaybackCommand(
                            PlaybackAction.START,
                            albumTrack.id,
                            null,
                            null,
                            false,
                            false,
                            parentId = "alb-1",
                        ),
                    )
                }
                val conn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                conn.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(start.await())
                assertEquals(listOf(albumTrack.id), runtime.setQueueCalls.single().mediaIds)

                // Disconnect during host.musicMember reports DISCONNECTED instead of UNAVAILABLE.
                runtime.snapshot = snapshotOf(
                    currentItem = albumTrack,
                    loadId = 5uL,
                    state = FfiPlaybackState.PAUSED,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertTrue(events.receive() is Player)
                runtime.memberCheck = { _, _ ->
                    conn.disconnect()
                    false
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(
                        PlaybackCommand(
                            PlaybackAction.START,
                            albumTrack.id,
                            albumTrack.id,
                            5L,
                            false,
                            false,
                            parentId = "alb-1",
                        ),
                    ),
                )
                assertEquals(Connection(false), events.receive())
                assertEquals(1, runtime.setQueueCalls.size)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun shuffleDetailValidatesDestinationExcludesCurrentMapsErrorsAndFencesRevisionAndDetach() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val album = destinationItem("alb-1", artist = false, title = "Discovery")
                val artist = destinationItem("art-1", artist = true, title = "Daft Punk")
                runtime.destinations[album.id] = album
                runtime.destinations[artist.id] = artist
                val albumTrack = mediaItem("t-2")
                val artistTrack = mediaItem("t-9")
                val calls = mutableListOf<Pair<String, String?>>()
                runtime.readShuffleDetail = { parentId, excluded ->
                    calls += parentId to excluded
                    when (parentId) {
                        album.id -> albumTrack.takeUnless { excluded == it.id }
                        artist.id -> artistTrack.takeUnless { excluded == it.id }
                        else -> null
                    }
                }
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val revGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, shuffleDetail returns null without hitting host.
                    assertNull(messenger.shuffleDetail(0, album.id, null))
                    assertTrue(calls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Stale revision returns null; blank or unknown parentId returns UNAVAILABLE without shuffling.
                    assertNull(messenger.shuffleDetail(99, album.id, null))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shuffleDetail(0, " ", null)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shuffleDetail(0, "missing", "t-1")?.problem)
                    assertTrue(calls.isEmpty())

                    // Valid album and artist destinations forward excluded (blank normalized to null) and stamp parentId.
                    val albumPage = requireNotNull(messenger.shuffleDetail(0, album.id, "t-1"))
                    assertNull(albumPage.problem)
                    assertEquals(listOf("t-2"), albumPage.tracks.map { it.id })
                    assertEquals(listOf(album.id), albumPage.tracks.map { it.parentId })

                    val artistPage = requireNotNull(messenger.shuffleDetail(0, artist.id, "   "))
                    assertNull(artistPage.problem)
                    assertEquals(listOf("t-9"), artistPage.tracks.map { it.id })
                    assertEquals(listOf(artist.id), artistPage.tracks.map { it.parentId })

                    // Excluded only member yields an empty non-problem page.
                    val emptyPage = requireNotNull(messenger.shuffleDetail(0, album.id, "t-2"))
                    assertNull(emptyPage.problem)
                    assertTrue(emptyPage.tracks.isEmpty())
                    assertEquals(
                        listOf(album.id to "t-1", artist.id to null, album.id to "t-2"),
                        calls,
                    )

                    // FfiException maps cleanly to PlaybackProblem.
                    runtime.readShuffleDetail = { _, _ -> throw FfiException.Storage("disk") }
                    val storageErr = requireNotNull(messenger.shuffleDetail(0, album.id, null))
                    assertEquals(PlaybackProblem.STORAGE, storageErr.problem)
                    assertTrue(storageErr.tracks.isEmpty())

                    // Revision bump while in flight discards the stale result.
                    runtime.readShuffleDetail = { _, _ ->
                        revGate.block()
                        albumTrack
                    }
                    val staleRead = async { messenger.shuffleDetail(0, album.id, "t-1") }
                    revGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    revGate.release()
                    assertNull(staleRead.await())

                    // Cancel/detach while in flight discards the result; relisten restores reads.
                    runtime.readShuffleDetail = { _, _ ->
                        detachGate.block()
                        artistTrack
                    }
                    val detachedRead = async { messenger.shuffleDetail(1, artist.id, null) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertNull(detachedRead.await())

                    runtime.readShuffleDetail = { _, _ -> artistTrack }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    val restored = requireNotNull(messenger.shuffleDetail(1, artist.id, null))
                    assertEquals(listOf("t-9"), restored.tracks.map { it.id })
                    assertEquals(listOf(artist.id), restored.tracks.map { it.parentId })
                } finally {
                    revGate.release()
                    detachGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun artistIndexPopulatesOnlyFirstUnfilteredArtistPageAndArtistPageValidatesAndFences() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val album = destinationItem("alb-1", artist = false, title = "Discovery")
                val artistA = destinationItem("art-a", artist = true, title = "Air", liked = false)
                val artistB = destinationItem("art-b", artist = true, title = "Bicep", liked = true)
                val indexCalls = mutableListOf<Boolean>()
                val pageCalls = mutableListOf<List<Any>>()
                runtime.readDirectory = { artists, favoritesOnly, _, _ ->
                    if (!artists) {
                        listOf(album)
                    } else if (favoritesOnly) {
                        listOf(artistB)
                    } else {
                        listOf(artistA, artistB)
                    }
                }
                runtime.readArtistIndex = { favoritesOnly ->
                    indexCalls += favoritesOnly
                    if (favoritesOnly) listOf("B") else listOf("A", "B", "#")
                }
                runtime.readArtistPage = { bucket, favoritesOnly, offset, limit ->
                    pageCalls += listOf(bucket, favoritesOnly, offset, limit)
                    listOf(artistB)
                }
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val dirGate = BlockingGate()
                val indexGate = BlockingGate()
                val pageGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, artistPage returns null without hitting host.
                    assertNull(messenger.artistPage(0, "B"))
                    assertTrue(indexCalls.isEmpty())
                    assertTrue(pageCalls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Album directory never queries artist index.
                    val albums = requireNotNull(messenger.directoryPage(0, artists = false, favoritesOnly = false, offset = 0))
                    assertNull(albums.artistIndex)
                    assertTrue(indexCalls.isEmpty())

                    // First unfiltered artist page populates artistIndex and honors favoritesOnly.
                    val allArtists = requireNotNull(messenger.directoryPage(0, artists = true, favoritesOnly = false, offset = 0))
                    assertEquals(listOf("A", "B", "#"), allArtists.artistIndex)
                    val favArtists = requireNotNull(messenger.directoryPage(0, artists = true, favoritesOnly = true, offset = 0))
                    assertEquals(listOf("B"), favArtists.artistIndex)
                    assertEquals(listOf(false, true), indexCalls)

                    // Later artist directory pages do not re-query artist index.
                    val nextArtists = requireNotNull(messenger.directoryPage(0, artists = true, favoritesOnly = false, offset = 20))
                    assertNull(nextArtists.artistIndex)
                    assertEquals(listOf(false, true), indexCalls)

                    // Filtered artistPage forwards arguments and never queries artist index.
                    val bucketPage = requireNotNull(messenger.artistPage(0, "B", favoritesOnly = true, offset = 0, limit = 20))
                    assertNull(bucketPage.problem)
                    assertNull(bucketPage.artistIndex)
                    assertEquals(listOf("art-b"), bucketPage.items.map { it.id })
                    assertEquals(listOf(listOf<Any>("B", true, 0u, 20u)), pageCalls)
                    assertEquals(listOf(false, true), indexCalls)

                    // Stale revision returns null; invalid bounds or blank bucket fail locally without hitting host.
                    assertNull(messenger.artistPage(99, "B"))
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "")?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "   ")?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "B", offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "B", offset = UInt.MAX_VALUE.toLong() + 1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "B", limit = 0)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.artistPage(0, "B", limit = 101)?.problem)
                    assertEquals(1, pageCalls.size)

                    // FfiException maps cleanly from both musicArtistIndex and musicArtistPage.
                    runtime.readArtistIndex = { throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.directoryPage(0, artists = true, offset = 0)?.problem)
                    runtime.readArtistPage = { _, _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.artistPage(0, "B")?.problem)

                    // Revision bump while musicDirectory is in flight skips musicArtistIndex and discards result.
                    val indexCallsBefore = indexCalls.size
                    runtime.readArtistIndex = { favoritesOnly ->
                        indexCalls += favoritesOnly
                        listOf("A")
                    }
                    runtime.readDirectory = { _, _, _, _ ->
                        dirGate.block()
                        listOf(artistA)
                    }
                    val staleDir = async { messenger.directoryPage(0, artists = true, offset = 0) }
                    dirGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    dirGate.release()
                    assertNull(staleDir.await())
                    assertEquals(indexCallsBefore, indexCalls.size)

                    // Revision bump while musicArtistIndex or musicArtistPage is in flight discards stale results.
                    runtime.readDirectory = { _, _, _, _ -> listOf(artistA) }
                    runtime.readArtistIndex = {
                        indexGate.block()
                        listOf("A")
                    }
                    runtime.readArtistPage = { _, _, _, _ ->
                        pageGate.block()
                        listOf(artistB)
                    }
                    val staleIndex = async { messenger.directoryPage(1, artists = true, offset = 0) }
                    val staleBucket = async { messenger.artistPage(1, "B") }
                    indexGate.entered.await()
                    pageGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    indexGate.release()
                    pageGate.release()
                    assertNull(staleIndex.await())
                    assertNull(staleBucket.await())

                    // Detach during an in-flight artistPage discards stale result; relisten restores reads.
                    runtime.readArtistPage = { _, _, _, _ ->
                        detachGate.block()
                        listOf(artistB)
                    }
                    val detached = async { messenger.artistPage(2, "B") }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertNull(detached.await())

                    runtime.readArtistPage = { _, _, _, _ -> listOf(artistB) }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    val restored = requireNotNull(messenger.artistPage(2, "B"))
                    assertEquals(listOf("art-b"), restored.items.map { it.id })
                } finally {
                    dirGate.release()
                    indexGate.release()
                    pageGate.release()
                    detachGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun albumDiscsPopulateOnlyFirstUnfilteredAlbumDetailAndDiscPageAndShuffleDiscValidateAndFence() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val album = destinationItem("alb-1", artist = false, title = "Discovery")
                val artist = destinationItem("art-1", artist = true, title = "Daft Punk")
                runtime.destinations[album.id] = album
                runtime.destinations[artist.id] = artist
                val discTwoTrack = mediaItem("trk-d2-1").copy(discNumber = 2u, trackNumber = 1u)
                val unnumberedTrack = mediaItem("trk-d0-1").copy(discNumber = null, trackNumber = 1u)
                val discsCalls = mutableListOf<String>()
                val discPageCalls = mutableListOf<List<Any>>()
                val shuffleDiscCalls = mutableListOf<Triple<String, UInt, String?>>()
                runtime.readDetail = { _, _, _ -> listOf(discTwoTrack) }
                runtime.readDiscs = { parentId ->
                    discsCalls += parentId
                    listOf(1u, 2u, 0u)
                }
                runtime.readDiscPage = { parentId, disc, offset, limit ->
                    discPageCalls += listOf(parentId, disc, offset, limit)
                    if (disc == 0u) listOf(unnumberedTrack) else listOf(discTwoTrack)
                }
                runtime.readShuffleDisc = { parentId, disc, excluded ->
                    shuffleDiscCalls += Triple(parentId, disc, excluded)
                    val candidate = if (disc == 0u) unnumberedTrack else discTwoTrack
                    candidate.takeUnless { excluded == it.id }
                }
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val detailGate = BlockingGate()
                val discsGate = BlockingGate()
                val discPageGate = BlockingGate()
                val shuffleGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, discPage and shuffleDisc return null without touching host.
                    assertNull(messenger.discPage(0, album.id, 1))
                    assertNull(messenger.shuffleDisc(0, album.id, 1, null))
                    assertTrue(discsCalls.isEmpty())
                    assertTrue(discPageCalls.isEmpty())
                    assertTrue(shuffleDiscCalls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // First unfiltered album detail page populates discs (sorted with 0 last); later pages and artist details do not.
                    val firstAlbum = requireNotNull(messenger.detailPage(0, album.id, offset = 0))
                    assertEquals(listOf(1L, 2L, 0L), firstAlbum.discs)
                    assertEquals(listOf(album.id), firstAlbum.tracks.map { it.parentId })

                    val secondAlbum = requireNotNull(messenger.detailPage(0, album.id, offset = 40))
                    assertNull(secondAlbum.discs)

                    val artistDetail = requireNotNull(messenger.detailPage(0, artist.id, offset = 0))
                    assertNull(artistDetail.discs)
                    assertEquals(listOf(album.id), discsCalls)

                    // Filtered discPage and shuffleDisc stamp parentId, allow disc 0, and never query musicDiscs.
                    val discTwo = requireNotNull(messenger.discPage(0, album.id, disc = 2, offset = 0, limit = 40))
                    assertNull(discTwo.problem)
                    assertNull(discTwo.discs)
                    assertEquals(listOf("trk-d2-1"), discTwo.tracks.map { it.id })
                    assertEquals(listOf(album.id), discTwo.tracks.map { it.parentId })

                    val discZero = requireNotNull(messenger.discPage(0, album.id, disc = 0, offset = 0, limit = 40))
                    assertNull(discZero.problem)
                    assertEquals(listOf("trk-d0-1"), discZero.tracks.map { it.id })
                    assertEquals(listOf(album.id), discZero.tracks.map { it.parentId })

                    val shuffledTwo = requireNotNull(messenger.shuffleDisc(0, album.id, disc = 2, excluded = "trk-other"))
                    assertNull(shuffledTwo.problem)
                    assertNull(shuffledTwo.discs)
                    assertEquals(listOf("trk-d2-1"), shuffledTwo.tracks.map { it.id })
                    assertEquals(listOf(album.id), shuffledTwo.tracks.map { it.parentId })

                    val shuffledZero = requireNotNull(messenger.shuffleDisc(0, album.id, disc = 0, excluded = "   "))
                    assertNull(shuffledZero.problem)
                    assertEquals(listOf("trk-d0-1"), shuffledZero.tracks.map { it.id })
                    assertEquals(listOf(album.id), shuffledZero.tracks.map { it.parentId })

                    val emptyShuffle = requireNotNull(messenger.shuffleDisc(0, album.id, disc = 2, excluded = "trk-d2-1"))
                    assertNull(emptyShuffle.problem)
                    assertTrue(emptyShuffle.tracks.isEmpty())

                    assertEquals(
                        listOf(listOf<Any>(album.id, 2u, 0u, 40u), listOf<Any>(album.id, 0u, 0u, 40u)),
                        discPageCalls,
                    )
                    assertEquals(
                        listOf(
                            Triple(album.id, 2u, "trk-other"),
                            Triple(album.id, 0u, null),
                            Triple(album.id, 2u, "trk-d2-1"),
                        ),
                        shuffleDiscCalls,
                    )
                    assertEquals(listOf(album.id), discsCalls)

                    // Stale revision returns null; invalid bounds fail locally; blank/missing/artist parents return UNAVAILABLE.
                    assertNull(messenger.discPage(99, album.id, 2))
                    assertNull(messenger.shuffleDisc(99, album.id, 2))
                    assertEquals(PlaybackProblem.FAILED, messenger.discPage(0, album.id, disc = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.discPage(0, album.id, disc = UInt.MAX_VALUE.toLong() + 1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.discPage(0, album.id, disc = 1, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.discPage(0, album.id, disc = 1, limit = 0)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.discPage(0, album.id, disc = 1, limit = 101)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.shuffleDisc(0, album.id, disc = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.shuffleDisc(0, album.id, disc = UInt.MAX_VALUE.toLong() + 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.discPage(0, " ", disc = 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.discPage(0, "missing", disc = 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.discPage(0, artist.id, disc = 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shuffleDisc(0, " ", disc = 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shuffleDisc(0, "missing", disc = 1)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shuffleDisc(0, artist.id, disc = 1)?.problem)
                    assertEquals(2, discPageCalls.size)
                    assertEquals(3, shuffleDiscCalls.size)

                    // FfiException maps cleanly on musicDiscs, musicDiscPage, and shuffleDisc.
                    runtime.readDiscs = { throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.detailPage(0, album.id, offset = 0)?.problem)
                    runtime.readDiscPage = { _, _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.discPage(0, album.id, disc = 1)?.problem)
                    runtime.readShuffleDisc = { _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.shuffleDisc(0, album.id, disc = 1)?.problem)

                    // Revision bump while musicDetail is in flight skips musicDiscs and discards result.
                    val discsCallsBefore = discsCalls.size
                    runtime.readDiscs = { parentId ->
                        discsCalls += parentId
                        listOf(1u, 2u)
                    }
                    runtime.readDetail = { _, _, _ ->
                        detailGate.block()
                        listOf(discTwoTrack)
                    }
                    val staleDetail = async { messenger.detailPage(0, album.id, offset = 0) }
                    detailGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    detailGate.release()
                    assertNull(staleDetail.await())
                    assertEquals(discsCallsBefore, discsCalls.size)

                    // Revision bump while musicDiscs, musicDiscPage, or shuffleDisc is in flight discards stale results.
                    runtime.readDetail = { _, _, _ -> listOf(discTwoTrack) }
                    runtime.readDiscs = {
                        discsGate.block()
                        listOf(1u, 2u)
                    }
                    runtime.readDiscPage = { _, _, _, _ ->
                        discPageGate.block()
                        listOf(discTwoTrack)
                    }
                    runtime.readShuffleDisc = { _, _, _ ->
                        shuffleGate.block()
                        discTwoTrack
                    }
                    val staleDiscs = async { messenger.detailPage(1, album.id, offset = 0) }
                    val staleDiscPage = async { messenger.discPage(1, album.id, disc = 2) }
                    val staleShuffle = async { messenger.shuffleDisc(1, album.id, disc = 2, excluded = null) }
                    discsGate.entered.await()
                    discPageGate.entered.await()
                    shuffleGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    discsGate.release()
                    discPageGate.release()
                    shuffleGate.release()
                    assertNull(staleDiscs.await())
                    assertNull(staleDiscPage.await())
                    assertNull(staleShuffle.await())

                    // Detach during in-flight discPage discards stale result; relisten restores reads.
                    runtime.readDiscPage = { _, _, _, _ ->
                        detachGate.block()
                        listOf(discTwoTrack)
                    }
                    val detachedDisc = async { messenger.discPage(2, album.id, disc = 2) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertNull(detachedDisc.await())

                    runtime.readDiscPage = { _, _, _, _ -> listOf(discTwoTrack) }
                    runtime.readShuffleDisc = { _, _, _ -> discTwoTrack }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    val restoredDisc = requireNotNull(messenger.discPage(2, album.id, disc = 2))
                    assertEquals(listOf("trk-d2-1"), restoredDisc.tracks.map { it.id })
                    assertEquals(listOf(album.id), restoredDisc.tracks.map { it.parentId })
                    val restoredShuffle = requireNotNull(messenger.shuffleDisc(2, album.id, disc = 2, excluded = null))
                    assertEquals(listOf("trk-d2-1"), restoredShuffle.tracks.map { it.id })
                    assertEquals(listOf(album.id), restoredShuffle.tracks.map { it.parentId })
                } finally {
                    detailGate.release()
                    discsGate.release()
                    discPageGate.release()
                    shuffleGate.release()
                    detachGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun playlistReadsAndShuffleValidateStampAndFence() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val pl = FfiMusicPlaylist(
                    id = "pl-1",
                    title = "Road Trip",
                    version = "v1",
                    count = 2u,
                    coverId = "vehicoule-sillage",
                )
                val emptyPl = FfiMusicPlaylist(
                    id = "pl-empty",
                    title = "Empty",
                    version = "v0",
                    count = 0u,
                    coverId = null,
                )
                val trackOne = mediaItem("vehicoule-sillage").copy(title = "Sillage")
                val trackTwo = mediaItem("trk-2").copy(title = "Mauve", liked = true)

                val listCalls = mutableListOf<Pair<UInt, UInt>>()
                val pageCalls = mutableListOf<Triple<String, UInt, UInt>>()
                val candidateCalls = mutableListOf<Pair<UInt, UInt>>()
                val shuffleCalls = mutableListOf<Pair<String, String?>>()

                runtime.readPlaylists = { offset, limit ->
                    listCalls += offset to limit
                    listOf(pl, emptyPl)
                }
                runtime.readPlaylistPage = { id, offset, limit ->
                    pageCalls += Triple(id, offset, limit)
                    when (id) {
                        pl.id -> FfiMusicPlaylistPage(pl, listOf(trackOne, trackOne))
                        emptyPl.id -> FfiMusicPlaylistPage(emptyPl, emptyList())
                        else -> null
                    }
                }
                runtime.readPlaylistCandidates = { offset, limit ->
                    candidateCalls += offset to limit
                    listOf(trackOne, trackTwo)
                }
                runtime.readShufflePlaylist = { id, excluded ->
                    shuffleCalls += id to excluded
                    when (id) {
                        pl.id -> trackOne.takeUnless { excluded == it.id }
                        else -> null
                    }
                }

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val listGate = BlockingGate()
                val pageGate = BlockingGate()
                val candGate = BlockingGate()
                val shufflePageGate = BlockingGate()
                val shuffleGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, all playlist reads return null without touching host.
                    assertNull(messenger.playlists(0))
                    assertNull(messenger.playlistPage(0, pl.id))
                    assertNull(messenger.playlistCandidates(0))
                    assertNull(messenger.shufflePlaylist(0, pl.id))
                    assertTrue(listCalls.isEmpty())
                    assertTrue(pageCalls.isEmpty())
                    assertTrue(candidateCalls.isEmpty())
                    assertTrue(shuffleCalls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Directory maps coverId -> mediaArtworkRef (null when coverId is null).
                    val dir = requireNotNull(messenger.playlists(0, offset = 0, limit = 20))
                    assertNull(dir.problem)
                    assertEquals(
                        listOf(
                            MusicPlaylist("pl-1", "Road Trip", "v1", 2L, mediaArtworkRef("vehicoule-sillage")),
                            MusicPlaylist("pl-empty", "Empty", "v0", 0L, null),
                        ),
                        dir.items,
                    )

                    // Detail preserves duplicate occurrences and stamps playlistId.
                    val page = requireNotNull(messenger.playlistPage(0, pl.id, offset = 0, limit = 40))
                    assertNull(page.problem)
                    assertEquals(MusicPlaylist("pl-1", "Road Trip", "v1", 2L, mediaArtworkRef("vehicoule-sillage")), page.playlist)
                    assertEquals(listOf("vehicoule-sillage", "vehicoule-sillage"), page.tracks.map { it.id })
                    assertEquals(listOf("pl-1", "pl-1"), page.tracks.map { it.playlistId })
                    assertEquals(listOf<String?>(null, null), page.tracks.map { it.parentId })

                    // Empty playlist is distinct from missing playlist.
                    val emptyPage = requireNotNull(messenger.playlistPage(0, emptyPl.id))
                    assertNull(emptyPage.problem)
                    assertEquals(MusicPlaylist("pl-empty", "Empty", "v0", 0L, null), emptyPage.playlist)
                    assertTrue(emptyPage.tracks.isEmpty())

                    val missingPage = requireNotNull(messenger.playlistPage(0, "missing"))
                    assertNull(missingPage.playlist)
                    assertTrue(missingPage.tracks.isEmpty())
                    assertEquals(PlaybackProblem.UNAVAILABLE, missingPage.problem)

                    // Candidates carry no playlistId or parentId.
                    val candidates = requireNotNull(messenger.playlistCandidates(0, offset = 0, limit = 50))
                    assertNull(candidates.problem)
                    assertEquals(listOf("vehicoule-sillage", "trk-2"), candidates.tracks.map { it.id })
                    assertTrue(candidates.tracks.all { it.playlistId == null && it.parentId == null })

                    // Shuffle validates playlist, normalizes blank excluded, and stamps playlistId.
                    val shuffled = requireNotNull(messenger.shufflePlaylist(0, pl.id, excluded = "trk-2"))
                    assertNull(shuffled.problem)
                    assertEquals(listOf("vehicoule-sillage"), shuffled.tracks.map { it.id })
                    assertEquals(listOf("pl-1"), shuffled.tracks.map { it.playlistId })

                    val shuffledBlank = requireNotNull(messenger.shufflePlaylist(0, pl.id, excluded = "   "))
                    assertNull(shuffledBlank.problem)
                    assertEquals(listOf("vehicoule-sillage"), shuffledBlank.tracks.map { it.id })

                    val shuffledEmpty = requireNotNull(messenger.shufflePlaylist(0, pl.id, excluded = "vehicoule-sillage"))
                    assertNull(shuffledEmpty.problem)
                    assertTrue(shuffledEmpty.tracks.isEmpty())

                    val missingShuffle = requireNotNull(messenger.shufflePlaylist(0, "missing", excluded = null))
                    assertEquals(PlaybackProblem.UNAVAILABLE, missingShuffle.problem)
                    assertTrue(missingShuffle.tracks.isEmpty())

                    assertEquals(
                        listOf("pl-1" to "trk-2", "pl-1" to null, "pl-1" to "vehicoule-sillage"),
                        shuffleCalls,
                    )

                    // Stale revisions return null; invalid bounds fail locally; blank IDs return UNAVAILABLE.
                    assertNull(messenger.playlists(99))
                    assertNull(messenger.playlistPage(99, pl.id))
                    assertNull(messenger.playlistCandidates(99))
                    assertNull(messenger.shufflePlaylist(99, pl.id))

                    assertEquals(PlaybackProblem.FAILED, messenger.playlists(0, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlists(0, offset = UInt.MAX_VALUE.toLong() + 1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlists(0, limit = 0)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlists(0, limit = 101)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistPage(0, pl.id, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistPage(0, pl.id, limit = 0)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistPage(0, pl.id, limit = 101)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.playlistPage(0, "   ")?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistCandidates(0, offset = -1)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistCandidates(0, limit = 0)?.problem)
                    assertEquals(PlaybackProblem.FAILED, messenger.playlistCandidates(0, limit = 101)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shufflePlaylist(0, " ")?.problem)
                    assertEquals(1, listCalls.size)
                    assertEquals(1, candidateCalls.size)
                    assertEquals(3, shuffleCalls.size)

                    // FfiException maps cleanly.
                    runtime.readPlaylists = { _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.playlists(0)?.problem)
                    runtime.readPlaylistPage = { _, _, _ -> throw FfiException.Offline("net") }
                    assertEquals(PlaybackProblem.OFFLINE, messenger.playlistPage(0, pl.id)?.problem)
                    runtime.readPlaylistCandidates = { _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.playlistCandidates(0)?.problem)
                    runtime.readPlaylistPage = { _, _, _ -> FfiMusicPlaylistPage(pl, listOf(trackOne)) }
                    runtime.readShufflePlaylist = { _, _ -> throw FfiException.NotFound("gone") }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.shufflePlaylist(0, pl.id)?.problem)

                    // Revision bump while musicPlaylistPage inside shufflePlaylist is in flight skips shufflePlaylist.
                    val shuffleCallsBefore = shuffleCalls.size
                    runtime.readPlaylistPage = { _, _, _ ->
                        shufflePageGate.block()
                        FfiMusicPlaylistPage(pl, listOf(trackOne))
                    }
                    runtime.readShufflePlaylist = { id, excluded ->
                        shuffleCalls += id to excluded
                        trackOne
                    }
                    val staleShufflePre = async { messenger.shufflePlaylist(0, pl.id) }
                    shufflePageGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    shufflePageGate.release()
                    assertNull(staleShufflePre.await())
                    assertEquals(shuffleCallsBefore, shuffleCalls.size)

                    // Revision bump while in-flight discards stale results for all 4 reads.
                    runtime.readPlaylists = { _, _ -> listGate.block(); listOf(pl) }
                    runtime.readPlaylistPage = { _, _, limit ->
                        if (limit == 1u) FfiMusicPlaylistPage(pl, listOf(trackOne))
                        else { pageGate.block(); FfiMusicPlaylistPage(pl, listOf(trackOne)) }
                    }
                    runtime.readPlaylistCandidates = { _, _ -> candGate.block(); listOf(trackOne) }
                    runtime.readShufflePlaylist = { _, _ -> shuffleGate.block(); trackOne }

                    val staleList = async { messenger.playlists(1) }
                    val stalePage = async { messenger.playlistPage(1, pl.id, offset = 0, limit = 40) }
                    val staleCand = async { messenger.playlistCandidates(1) }
                    val staleShuffle = async { messenger.shufflePlaylist(1, pl.id) }
                    listGate.entered.await()
                    pageGate.entered.await()
                    candGate.entered.await()
                    shuffleGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    listGate.release()
                    pageGate.release()
                    candGate.release()
                    shuffleGate.release()
                    assertNull(staleList.await())
                    assertNull(stalePage.await())
                    assertNull(staleCand.await())
                    assertNull(staleShuffle.await())

                    // Detach during in-flight playlistPage discards result; relisten restores reads.
                    runtime.readPlaylistPage = { _, _, _ ->
                        detachGate.block()
                        FfiMusicPlaylistPage(pl, listOf(trackOne))
                    }
                    val detached = async { messenger.playlistPage(2, pl.id) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertNull(detached.await())

                    runtime.readPlaylistPage = { _, _, _ -> FfiMusicPlaylistPage(pl, listOf(trackOne)) }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    val restored = requireNotNull(messenger.playlistPage(2, pl.id))
                    assertEquals(listOf("pl-1"), restored.tracks.map { it.playlistId })
                } finally {
                    listGate.release()
                    pageGate.release()
                    candGate.release()
                    shufflePageGate.release()
                    shuffleGate.release()
                    detachGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun editPlaylistValidatesSurvivesOwnRevisionBumpAndFencesStaleAndDetach() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedExecutor = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, executor = gatedExecutor, io = Dispatchers.IO)
                val edits = mutableListOf<FfiPlaylistEdit>()
                runtime.editPlaylistHandler = { edit ->
                    edits += edit
                    FfiPlaylistResult(stale = false, id = edit.id ?: "pl-created")
                }

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val editGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, editPlaylist returns null without hitting host.
                    assertNull(messenger.editPlaylist(0, PlaylistEdit(PlaylistAction.CREATE, title = "Mix")))
                    assertTrue(edits.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // All 6 valid actions forward exact FfiPlaylistEdit payloads.
                    val validEdits = listOf(
                        PlaylistEdit(PlaylistAction.CREATE, title = "Mix"),
                        PlaylistEdit(PlaylistAction.RENAME, id = "pl-1", version = "v1", title = "Road Mix"),
                        PlaylistEdit(PlaylistAction.APPEND, id = "pl-1", version = "v2", trackId = "trk-1"),
                        PlaylistEdit(PlaylistAction.REMOVE, id = "pl-1", version = "v3", position = 0L),
                        PlaylistEdit(PlaylistAction.MOVE, id = "pl-1", version = "v4", position = 2L, target = 0L),
                        PlaylistEdit(PlaylistAction.DELETE, id = "pl-1", version = "v5"),
                    )
                    for (edit in validEdits) {
                        val res = requireNotNull(messenger.editPlaylist(0, edit))
                        assertFalse(res.stale)
                        assertNull(res.problem)
                        assertEquals(edit.id ?: "pl-created", res.id)
                    }
                    assertEquals(
                        listOf(
                            FfiPlaylistEdit(FfiPlaylistAction.CREATE, null, null, "Mix", null, null, null),
                            FfiPlaylistEdit(FfiPlaylistAction.RENAME, "pl-1", "v1", "Road Mix", null, null, null),
                            FfiPlaylistEdit(FfiPlaylistAction.APPEND, "pl-1", "v2", null, "trk-1", null, null),
                            FfiPlaylistEdit(FfiPlaylistAction.REMOVE, "pl-1", "v3", null, null, 0u, null),
                            FfiPlaylistEdit(FfiPlaylistAction.MOVE, "pl-1", "v4", null, null, 2u, 0u),
                            FfiPlaylistEdit(FfiPlaylistAction.DELETE, "pl-1", "v5", null, null, null, null),
                        ),
                        edits,
                    )

                    // Host validation rejects malformed edits locally without hitting host.
                    val editsBeforeInvalid = edits.size
                    val invalidEdits = listOf(
                        PlaylistEdit(PlaylistAction.CREATE, title = "  "),
                        PlaylistEdit(PlaylistAction.CREATE, id = "pl-1", title = "Mix"),
                        PlaylistEdit(PlaylistAction.CREATE, version = "v1", title = "Mix"),
                        PlaylistEdit(PlaylistAction.CREATE, title = "Mix", trackId = "trk-1"),
                        PlaylistEdit(PlaylistAction.RENAME, id = "pl-1", title = "New"),
                        PlaylistEdit(PlaylistAction.RENAME, id = " ", version = "v1", title = "New"),
                        PlaylistEdit(PlaylistAction.RENAME, id = "pl-1", version = "v1", title = " "),
                        PlaylistEdit(PlaylistAction.RENAME, id = "pl-1", version = "v1", title = "New", trackId = "trk-1"),
                        PlaylistEdit(PlaylistAction.APPEND, id = "pl-1", version = "v1", trackId = " "),
                        PlaylistEdit(PlaylistAction.APPEND, id = "pl-1", trackId = "trk-1"),
                        PlaylistEdit(PlaylistAction.APPEND, id = "pl-1", version = "v1", trackId = "trk-1", position = 0L),
                        PlaylistEdit(PlaylistAction.REMOVE, id = "pl-1", version = "v1", position = null),
                        PlaylistEdit(PlaylistAction.REMOVE, id = "pl-1", version = "v1", position = -1L),
                        PlaylistEdit(PlaylistAction.REMOVE, id = "pl-1", version = "v1", position = UInt.MAX_VALUE.toLong() + 1),
                        PlaylistEdit(PlaylistAction.REMOVE, id = "pl-1", version = "v1", position = 0L, target = 1L),
                        PlaylistEdit(PlaylistAction.MOVE, id = "pl-1", version = "v1", position = 0L, target = null),
                        PlaylistEdit(PlaylistAction.MOVE, id = "pl-1", version = "v1", position = -1L, target = 0L),
                        PlaylistEdit(PlaylistAction.MOVE, id = "pl-1", version = "v1", position = 0L, target = -1L),
                        PlaylistEdit(PlaylistAction.MOVE, id = "pl-1", version = "v1", position = 0L, target = UInt.MAX_VALUE.toLong() + 1),
                        PlaylistEdit(PlaylistAction.DELETE, id = "pl-1", version = null),
                        PlaylistEdit(PlaylistAction.DELETE, id = " ", version = "v1"),
                        PlaylistEdit(PlaylistAction.DELETE, id = "pl-1", version = "v1", title = "extra"),
                    )
                    for (bad in invalidEdits) {
                        val res = requireNotNull(messenger.editPlaylist(0, bad))
                        assertFalse(res.stale)
                        assertNull(res.id)
                        assertEquals(PlaybackProblem.FAILED, res.problem)
                    }
                    assertEquals(editsBeforeInvalid, edits.size)

                    // Stale revision before call returns null without hitting host.
                    assertNull(messenger.editPlaylist(99, PlaylistEdit(PlaylistAction.CREATE, title = "Late")))
                    assertEquals(editsBeforeInvalid, edits.size)

                    // Own library revision bump emitted during editMusicPlaylist is tolerated.
                    runtime.editPlaylistHandler = { edit ->
                        edits += edit
                        runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                        FfiPlaylistResult(stale = false, id = "pl-created")
                    }
                    val bumped = requireNotNull(messenger.editPlaylist(0, PlaylistEdit(PlaylistAction.CREATE, title = "OwnBump")))
                    assertFalse(bumped.stale)
                    assertNull(bumped.problem)
                    assertEquals("pl-created", bumped.id)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)

                    // Stale CAS version returned by Rust is preserved.
                    runtime.editPlaylistHandler = { FfiPlaylistResult(stale = true, id = null) }
                    val staleCas = requireNotNull(
                        messenger.editPlaylist(1, PlaylistEdit(PlaylistAction.RENAME, id = "pl-1", version = "old", title = "X")),
                    )
                    assertTrue(staleCas.stale)
                    assertNull(staleCas.id)
                    assertNull(staleCas.problem)

                    // FfiException maps cleanly.
                    runtime.editPlaylistHandler = { throw FfiException.Storage("disk") }
                    assertEquals(
                        PlaybackProblem.STORAGE,
                        messenger.editPlaylist(1, PlaylistEdit(PlaylistAction.DELETE, id = "pl-1", version = "v1"))?.problem,
                    )
                    runtime.editPlaylistHandler = { throw FfiException.NotFound("missing") }
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.editPlaylist(1, PlaylistEdit(PlaylistAction.DELETE, id = "pl-1", version = "v1"))?.problem,
                    )

                    // Revision bump while queued waiting for executor aborts before calling host.
                    val editsBeforeQueued = edits.size
                    runtime.editPlaylistHandler = { edit ->
                        edits += edit
                        FfiPlaylistResult(stale = false, id = "should-not-run")
                    }
                    gatedExecutor.pauseNext()
                    val queued = async {
                        messenger.editPlaylist(1, PlaylistEdit(PlaylistAction.CREATE, title = "Queued"))
                    }
                    gatedExecutor.awaitPaused()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    gatedExecutor.release()
                    assertNull(queued.await())
                    assertEquals(editsBeforeQueued, edits.size)

                    // Detach while editMusicPlaylist is running discards result.
                    val ioRuntime = FakePlaybackRuntime(dispatcher, executor = Dispatchers.IO, io = Dispatchers.IO)
                    ioRuntime.editPlaylistHandler = {
                        editGate.block()
                        FfiPlaylistResult(stale = false, id = "pl-late")
                    }
                    val detachBridge = PlaybackBridge(ioRuntime, this, owner.lifecycle, tick = { awaitCancellation() })
                    val detachMessenger = FakeBinaryMessenger()
                    detachBridge.attach(detachMessenger)
                    try {
                        detachMessenger.invokeEventChannel("listen")
                        assertEquals(Connection(false), detachMessenger.events.receive())
                        assertEquals(0L, (detachMessenger.events.receive() as Player).libraryRevision)
                        val pending = async {
                            detachMessenger.editPlaylist(0, PlaylistEdit(PlaylistAction.CREATE, title = "Detaching"))
                        }
                        editGate.entered.await()
                        detachMessenger.invokeEventChannel("cancel")
                        editGate.release()
                        assertNull(pending.await())
                    } finally {
                        detachBridge.detach(detachMessenger)
                    }
                } finally {
                    editGate.release()
                    gatedExecutor.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun playlistPlaybackAndFavoriteValidateMembershipAndExclusiveOrigins() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.items["pl-track"] = mediaItem("pl-track", liked = false)
            runtime.items["outside"] = mediaItem("outside", liked = false)
            runtime.playlistMemberships += ("pl-1" to "pl-track")
            runtime.memberships += ("alb-1" to "pl-track")
            runtime.heardIds = setOf("pl-track")

            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                // Mutually exclusive origins rejected before calling host membership/mutation methods.
                val memberChecks = mutableListOf<Pair<String, String>>()
                runtime.playlistMemberCheck = { pl, trk ->
                    memberChecks += pl to trk
                    (pl to trk) in runtime.playlistMemberships
                }
                val conflicting = listOf(
                    PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, false, parentId = "alb-1", playlistId = "pl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, false, fromLikedTracks = true, playlistId = "pl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, false, fromListening = true, playlistId = "pl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, false, fromLikedTracks = true, fromListening = true),
                )
                for (bad in conflicting) {
                    assertEquals(PlaybackProblem.UNAVAILABLE, session.send(bad))
                }
                assertTrue(memberChecks.isEmpty())
                assertTrue(runtime.likeCalls.isEmpty())

                // Blank playlistId rejected without hitting host.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, false, playlistId = "  ")),
                )
                assertTrue(memberChecks.isEmpty())

                // Non-member rejected for FAVORITE (even if in preview list).
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false, playlistId = "pl-1")),
                )
                assertEquals(listOf("pl-1" to "a"), memberChecks)
                assertTrue(runtime.likeCalls.isEmpty())

                // Member with stale liked state rejected for FAVORITE.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, liked = true, playlistId = "pl-1")),
                )
                assertTrue(runtime.likeCalls.isEmpty())

                // Valid playlist member FAVORITE succeeds without Media3 connection when unselected.
                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "pl-track", null, null, false, liked = false, playlistId = "pl-1")),
                )
                assertEquals(1, runtime.likeCalls.size)
                assertEquals("pl-track", runtime.likeCalls.single().mediaId)
                assertTrue(runtime.likeCalls.single().liked)

                // Non-member rejected for START even when track is in preview.
                val badStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false, playlistId = "pl-1"))
                }
                val badConn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                badConn.connect()
                assertEquals(Connection(true), events.receive())
                assertEquals(PlaybackProblem.UNAVAILABLE, badStart.await())
                assertTrue(runtime.setQueueCalls.isEmpty())
                assertEquals(Connection(false), events.receive())
                badConn.cancelled.await()

                // Valid playlist member START succeeds even though track is not in preview or imports.
                val goodStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "pl-track", null, null, false, true, playlistId = "pl-1"))
                }
                val goodConn = runtime.connections.receive()
                val token = Any()
                runtime.playbackGeneration = token
                goodConn.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(goodStart.await())
                assertEquals(listOf("pl-track"), runtime.setQueueCalls.single().mediaIds)

                // Lease loss during musicPlaylistMember returns DISCONNECTED without enqueueing.
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("pl-track"),
                    loadId = 7uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertTrue(events.receive() is Player)

                runtime.playlistMemberCheck = { _, _ ->
                    runtime.playbackGeneration = Any()
                    true
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.START, "pl-track", "pl-track", 7L, true, true, playlistId = "pl-1")),
                )
                assertEquals(1, runtime.setQueueCalls.size)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun localFoldersAndLocalTracksGuardRevisionsBoundsOriginsErrorsAndDetach() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(dispatcher, io = Dispatchers.IO)
                val folderOne = FfiLocalFolder(
                    id = "fld-1",
                    title = "Vinyl Rips",
                    uri = "content://com.android.externalstorage.documents/tree/primary%3AMusic",
                    count = 2uL,
                    revoked = false,
                    failed = false,
                )
                val revokedFolder = FfiLocalFolder(
                    id = "fld-revoked",
                    title = "SD Card",
                    uri = "content://com.android.externalstorage.documents/tree/sd%3AMusic",
                    count = 1uL,
                    revoked = true,
                    failed = false,
                )
                val failedFolder = FfiLocalFolder(
                    id = "fld-failed",
                    title = "Broken",
                    uri = "content://com.android.externalstorage.documents/tree/broken%3AMusic",
                    count = 0uL,
                    revoked = false,
                    failed = true,
                )
                val indTrack = mediaItem("trk-ind", liked = false).copy(title = "Individual")
                val fldTrack = mediaItem("trk-fld", liked = true).copy(title = "Watched")
                runtime.localFoldersById[folderOne.id] = folderOne
                runtime.localFoldersById[revokedFolder.id] = revokedFolder
                runtime.localFoldersById[failedFolder.id] = failedFolder

                val folderCalls = Collections.synchronizedList(mutableListOf<Pair<UInt, UInt>>())
                val lookupCalls = Collections.synchronizedList(mutableListOf<String>())
                val trackCalls = Collections.synchronizedList(mutableListOf<Triple<String?, UInt, UInt>>())
                runtime.readLocalFolders = { offset, limit ->
                    folderCalls += offset to limit
                    listOf(folderOne, revokedFolder, failedFolder)
                }
                runtime.readLocalFolder = { id ->
                    lookupCalls += id
                    runtime.localFoldersById[id]
                }
                runtime.readLocalTracks = { folderId, offset, limit ->
                    trackCalls += Triple(folderId, offset, limit)
                    if (folderId == null) listOf(indTrack) else listOf(fldTrack)
                }

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val folderGate = BlockingGate()
                val trackGate = BlockingGate()
                val lookupGate = BlockingGate()
                val detachFolderGate = BlockingGate()
                val detachTrackGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, reads return null without hitting host.
                    assertNull(messenger.localFolders(0))
                    assertNull(messenger.localTracks(0, null))
                    assertNull(messenger.localTracks(0, folderOne.id))
                    assertTrue(folderCalls.isEmpty())
                    assertTrue(lookupCalls.isEmpty())
                    assertTrue(trackCalls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Happy path: localFolders drops URIs and maps revoked/failed/count.
                    val foldersPage = requireNotNull(messenger.localFolders(0, offset = 0, limit = 20))
                    assertNull(foldersPage.problem)
                    assertEquals(
                        listOf(
                            LocalFolder("fld-1", "Vinyl Rips", 2L, false, false),
                            LocalFolder("fld-revoked", "SD Card", 1L, true, false),
                            LocalFolder("fld-failed", "Broken", 0L, false, true),
                        ),
                        foldersPage.items,
                    )
                    assertEquals(listOf(0u to 20u), folderCalls)

                    // Individual localTracks (folderId = null) stamps localOrigin = "" and skips localFolder lookup.
                    val indPage = requireNotNull(messenger.localTracks(0, folderId = null, offset = 0, limit = 40))
                    assertNull(indPage.problem)
                    assertEquals(listOf("trk-ind"), indPage.tracks.map { it.id })
                    assertEquals(listOf(""), indPage.tracks.map { it.localOrigin })
                    assertTrue(lookupCalls.isEmpty())

                    // Watched folder localTracks verifies folder existence and stamps localOrigin = folder.id.
                    val fldPage = requireNotNull(messenger.localTracks(0, folderId = "fld-1", offset = 5, limit = 25))
                    assertNull(fldPage.problem)
                    assertEquals(listOf("trk-fld"), fldPage.tracks.map { it.id })
                    assertEquals(listOf("fld-1"), fldPage.tracks.map { it.localOrigin })
                    assertEquals(listOf("fld-1"), lookupCalls)

                    // Revoked folder still serves previously imported tracks.
                    val revPage = requireNotNull(messenger.localTracks(0, folderId = "fld-revoked", offset = 0, limit = 40))
                    assertNull(revPage.problem)
                    assertEquals(listOf("fld-revoked"), revPage.tracks.map { it.localOrigin })

                    // Missing/stopped folder returns UNAVAILABLE without calling host.localTracks.
                    val trackCallsBeforeMissing = trackCalls.size
                    val missingPage = requireNotNull(messenger.localTracks(0, folderId = "stopped-fld", offset = 0, limit = 40))
                    assertEquals(PlaybackProblem.UNAVAILABLE, missingPage.problem)
                    assertTrue(missingPage.tracks.isEmpty())
                    assertEquals(trackCallsBeforeMissing, trackCalls.size)

                    // Bounds validation and blank folderId rejected without calling host.
                    val folderCallsBeforeInvalid = folderCalls.size
                    val lookupCallsBeforeInvalid = lookupCalls.size
                    val trackCallsBeforeInvalid = trackCalls.size
                    for ((offset, limit) in listOf(-1L to 10L, 0L to 0L, 0L to 101L, (UInt.MAX_VALUE.toLong() + 1L) to 10L)) {
                        assertEquals(PlaybackProblem.FAILED, messenger.localFolders(0, offset, limit)?.problem)
                        assertEquals(PlaybackProblem.FAILED, messenger.localTracks(0, null, offset, limit)?.problem)
                        assertEquals(PlaybackProblem.FAILED, messenger.localTracks(0, "fld-1", offset, limit)?.problem)
                    }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.localTracks(0, "", 0, 10)?.problem)
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.localTracks(0, "   ", 0, 10)?.problem)
                    assertEquals(folderCallsBeforeInvalid, folderCalls.size)
                    assertEquals(lookupCallsBeforeInvalid, lookupCalls.size)
                    assertEquals(trackCallsBeforeInvalid, trackCalls.size)

                    // Stale revision before call returns null without hitting host.
                    assertNull(messenger.localFolders(99))
                    assertNull(messenger.localTracks(99, null))
                    assertNull(messenger.localTracks(99, "fld-1"))
                    assertEquals(folderCallsBeforeInvalid, folderCalls.size)
                    assertEquals(lookupCallsBeforeInvalid, lookupCalls.size)
                    assertEquals(trackCallsBeforeInvalid, trackCalls.size)

                    // FfiException mapping preserves typed errors.
                    runtime.readLocalFolders = { _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.localFolders(0)?.problem)
                    runtime.readLocalTracks = { _, _, _ -> throw FfiException.Offline("net") }
                    assertEquals(PlaybackProblem.OFFLINE, messenger.localTracks(0, null)?.problem)
                    runtime.readLocalFolder = { throw FfiException.NotFound("gone") }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.localTracks(0, "fld-1")?.problem)

                    // Revision bump between localFolder and localTracks aborts before calling host.localTracks.
                    val trackCallsBeforePreBump = trackCalls.size
                    runtime.readLocalFolder = { id ->
                        lookupGate.block()
                        runtime.localFoldersById[id]
                    }
                    runtime.readLocalTracks = { folderId, offset, limit ->
                        trackCalls += Triple(folderId, offset, limit)
                        listOf(fldTrack)
                    }
                    val staleBetween = async { messenger.localTracks(0, "fld-1") }
                    lookupGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    lookupGate.release()
                    assertNull(staleBetween.await())
                    assertEquals(trackCallsBeforePreBump, trackCalls.size)

                    // Revision bump while in-flight discards stale results for both reads.
                    runtime.readLocalFolder = { id -> runtime.localFoldersById[id] }
                    runtime.readLocalFolders = { _, _ ->
                        folderGate.block()
                        listOf(folderOne)
                    }
                    runtime.readLocalTracks = { _, _, _ ->
                        trackGate.block()
                        listOf(indTrack)
                    }
                    val staleFolders = async { messenger.localFolders(1) }
                    val staleTracks = async { messenger.localTracks(1, null) }
                    folderGate.entered.await()
                    trackGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    folderGate.release()
                    trackGate.release()
                    assertNull(staleFolders.await())
                    assertNull(staleTracks.await())

                    // Detach during in-flight localFolders and localTracks discards results; relisten restores reads.
                    runtime.readLocalFolders = { _, _ ->
                        detachFolderGate.block()
                        listOf(folderOne)
                    }
                    runtime.readLocalTracks = { _, _, _ ->
                        detachTrackGate.block()
                        listOf(fldTrack)
                    }
                    val detachedFolders = async { messenger.localFolders(2) }
                    val detachedTracks = async { messenger.localTracks(2, "fld-1") }
                    detachFolderGate.entered.await()
                    detachTrackGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachFolderGate.release()
                    detachTrackGate.release()
                    assertNull(detachedFolders.await())
                    assertNull(detachedTracks.await())

                    runtime.readLocalFolders = { _, _ -> listOf(folderOne) }
                    runtime.readLocalTracks = { _, _, _ -> listOf(fldTrack) }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    assertEquals(listOf("fld-1"), requireNotNull(messenger.localFolders(2)).items.map { it.id })
                    assertEquals(listOf("fld-1"), requireNotNull(messenger.localTracks(2, "fld-1")).tracks.map { it.localOrigin })
                } finally {
                    folderGate.release()
                    trackGate.release()
                    lookupGate.release()
                    detachFolderGate.release()
                    detachTrackGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun localOriginPlaybackAndFavoriteValidateMembershipAndExclusiveOrigins() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.items["ind-track"] = mediaItem("ind-track", liked = false)
            runtime.items["fld-track"] = mediaItem("fld-track", liked = false)
            runtime.localTrackMemberships += (null to "ind-track")
            runtime.localTrackMemberships += ("fld-1" to "fld-track")
            runtime.playlistMemberships += ("pl-1" to "ind-track")
            runtime.memberships += ("alb-1" to "fld-track")
            runtime.heardIds = setOf("ind-track", "fld-track")

            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                val memberChecks = mutableListOf<Pair<String?, String>>()
                runtime.localTrackMemberCheck = { folderId, trackId ->
                    memberChecks += folderId to trackId
                    (folderId to trackId) in runtime.localTrackMemberships
                }

                // Mutually exclusive origins rejected before calling host membership/mutation methods.
                val conflicting = listOf(
                    PlaybackCommand(PlaybackAction.FAVORITE, "fld-track", null, null, false, false, parentId = "alb-1", localOrigin = "fld-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "ind-track", null, null, false, false, playlistId = "pl-1", localOrigin = ""),
                    PlaybackCommand(PlaybackAction.FAVORITE, "ind-track", null, null, false, false, fromLikedTracks = true, localOrigin = ""),
                    PlaybackCommand(PlaybackAction.FAVORITE, "fld-track", null, null, false, false, fromListening = true, localOrigin = "fld-1"),
                )
                for (bad in conflicting) {
                    assertEquals(PlaybackProblem.UNAVAILABLE, session.send(bad))
                }
                assertTrue(memberChecks.isEmpty())
                assertTrue(runtime.likeCalls.isEmpty())

                // Whitespace-only non-empty localOrigin rejected without hitting host.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "fld-track", null, null, false, false, localOrigin = "   ")),
                )
                assertTrue(memberChecks.isEmpty())

                // Non-member rejected for FAVORITE (even if in preview list) for both individual and folder origins.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false, localOrigin = "")),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false, localOrigin = "fld-1")),
                )
                assertEquals(listOf(null to "a", "fld-1" to "a"), memberChecks)
                assertTrue(runtime.likeCalls.isEmpty())

                // Member with stale liked state rejected for FAVORITE.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "ind-track", null, null, false, liked = true, localOrigin = "")),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "fld-track", null, null, false, liked = true, localOrigin = "fld-1")),
                )
                assertTrue(runtime.likeCalls.isEmpty())

                // Valid individual and folder member FAVORITE succeed without Media3 connection when unselected.
                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "ind-track", null, null, false, liked = false, localOrigin = "")),
                )
                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "fld-track", null, null, false, liked = false, localOrigin = "fld-1")),
                )
                assertEquals(listOf("ind-track" to true, "fld-track" to true), runtime.likeCalls.map { it.mediaId to it.liked })

                // Non-member rejected for START even when track is in preview.
                val badStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false, localOrigin = "fld-1"))
                }
                val badConn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                badConn.connect()
                assertEquals(Connection(true), events.receive())
                assertEquals(PlaybackProblem.UNAVAILABLE, badStart.await())
                assertTrue(runtime.setQueueCalls.isEmpty())
                assertEquals(Connection(false), events.receive())
                badConn.cancelled.await()

                // Valid individual member START succeeds even though track is not in preview or imports.
                val indStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "ind-track", null, null, false, true, localOrigin = ""))
                }
                val indConn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                indConn.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(indStart.await())
                assertEquals(listOf("ind-track"), runtime.setQueueCalls.last().mediaIds)

                // Valid folder member START succeeds when selected with active lease.
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("ind-track"),
                    loadId = 5uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertTrue(events.receive() is Player)

                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.START, "fld-track", "ind-track", 5L, true, true, localOrigin = "fld-1")),
                )
                assertEquals(listOf("fld-track"), runtime.setQueueCalls.last().mediaIds)

                // Lease loss during localTrackMember returns DISCONNECTED without enqueueing.
                runtime.localTrackMemberCheck = { _, _ ->
                    runtime.playbackGeneration = Any()
                    true
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.START, "fld-track", "ind-track", 5L, true, true, localOrigin = "fld-1")),
                )
                assertEquals(2, runtime.setQueueCalls.size)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun offlinePageGuardsRevisionsBoundsPlayableStampingErrorsAndDetach() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedIo = GatedDispatcher(Dispatchers.IO)
                val runtime = FakePlaybackRuntime(dispatcher, io = gatedIo)

                val musicTrack = mediaItem("trk-dl-1", liked = true).copy(
                    title = "Sillage",
                    artworkUrl = "https://private.example/secret-cover.jpg",
                    artworkPluginId = "plugin.secret",
                )
                val unplayableTrack = mediaItem("trk-dl-bad", liked = false).copy(title = "Broken")
                val musicAlbum = destinationItem("alb-dl-1", artist = false, title = "Album")
                val videoItem = mediaItem("vid-dl-1", liked = false).copy(
                    universe = FfiUniverse.VIDEO,
                    kind = FfiMediaKind.MOVIE,
                    title = "Solaris",
                )
                val bookItem = mediaItem("book-dl-1", liked = false).copy(
                    universe = FfiUniverse.BOOKS,
                    kind = FfiMediaKind.BOOK,
                    title = "Dune",
                )

                val playableCopy = FfiOfflineEntry(
                    id = "dl-music-1",
                    version = "v1:completed:4096",
                    item = musicTrack,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 4096uL,
                    totalBytes = 4096uL,
                    reclaimableBytes = 4096uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val unplayableCopy = FfiOfflineEntry(
                    id = "dl-music-bad",
                    version = "v2:completed:0",
                    item = unplayableTrack,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 0uL,
                    totalBytes = 1024uL,
                    reclaimableBytes = 0uL,
                    playable = false,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val albumCopy = FfiOfflineEntry(
                    id = "dl-album-1",
                    version = "v3:completed:10",
                    item = musicAlbum,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 10uL,
                    totalBytes = 10uL,
                    reclaimableBytes = 10uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val videoCopy = FfiOfflineEntry(
                    id = "dl-video-1",
                    version = "v4:completed:8192",
                    item = videoItem,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 8192uL,
                    totalBytes = 8192uL,
                    reclaimableBytes = 8192uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val bookCopy = FfiOfflineEntry(
                    id = "dl-book-1",
                    version = "v5:completed:max",
                    item = bookItem,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = ULong.MAX_VALUE,
                    totalBytes = ULong.MAX_VALUE,
                    reclaimableBytes = ULong.MAX_VALUE,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )

                val queuedTransfer = FfiOfflineEntry(
                    id = "dl-q-1",
                    version = "vq",
                    item = musicTrack,
                    status = FfiDownloadStatus.QUEUED,
                    downloadedBytes = 0uL,
                    totalBytes = null,
                    reclaimableBytes = 0uL,
                    playable = false,
                    canCancel = true,
                    canRetry = false,
                    canRemove = false,
                )
                val failedTransfer = FfiOfflineEntry(
                    id = "dl-f-1",
                    version = "vf",
                    item = videoItem,
                    status = FfiDownloadStatus.FAILED,
                    downloadedBytes = 512uL,
                    totalBytes = 2048uL,
                    reclaimableBytes = 512uL,
                    playable = false,
                    canCancel = false,
                    canRetry = true,
                    canRemove = true,
                )
                val cancelledTransfer = FfiOfflineEntry(
                    id = "dl-c-1",
                    version = "vc",
                    item = bookItem,
                    status = FfiDownloadStatus.CANCELLED,
                    downloadedBytes = 128uL,
                    totalBytes = null,
                    reclaimableBytes = 128uL,
                    playable = false,
                    canCancel = false,
                    canRetry = true,
                    canRemove = true,
                )
                // Even if transfers=true erroneously returned a completed playable music track,
                // it must never be exposed as playable or stamped with downloadId.
                val bogusTransfer = playableCopy.copy(id = "dl-bogus")

                val calls = Collections.synchronizedList(mutableListOf<Triple<Boolean, UInt, UInt>>())
                runtime.readOfflinePage = { transfers, offset, limit ->
                    calls += Triple(transfers, offset, limit)
                    if (transfers) {
                        listOf(queuedTransfer, failedTransfer, cancelledTransfer, bogusTransfer)
                    } else {
                        listOf(playableCopy, unplayableCopy, albumCopy, videoCopy, bookCopy)
                    }
                }

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val inFlightGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, reads return null without hitting host.
                    assertNull(messenger.offlinePage(0, transfers = true))
                    assertNull(messenger.offlinePage(0, transfers = false))
                    assertTrue(calls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Copies: only verified completed Music tracks are playable and stamped with downloadId.
                    val copies = requireNotNull(messenger.offlinePage(0, transfers = false, offset = 0, limit = 25))
                    assertNull(copies.problem)
                    assertEquals(5, copies.items.size)
                    val first = copies.items[0]
                    assertEquals("dl-music-1", first.id)
                    assertEquals("v1:completed:4096", first.version)
                    assertEquals(OfflineUniverse.MUSIC, first.universe)
                    assertEquals(OfflineStatus.COMPLETED, first.status)
                    assertEquals(4096L, first.downloadedBytes)
                    assertEquals(4096L, first.totalBytes)
                    assertEquals(4096L, first.reclaimableBytes)
                    assertTrue(first.playable)
                    assertEquals("dl-music-1", first.item.downloadId)
                    // Artwork is an opaque media: reference; the raw URL never crosses into Dart.
                    assertEquals(mediaArtworkRef("trk-dl-1"), first.item.artworkAsset)
                    assertFalse(first.canCancel)
                    assertFalse(first.canRetry)
                    assertTrue(first.canRemove)

                    // Non-playable music track, album, video and book copies never receive downloadId or playable=true.
                    assertFalse(copies.items[1].playable)
                    assertNull(copies.items[1].item.downloadId)
                    assertFalse(copies.items[2].playable)
                    assertNull(copies.items[2].item.downloadId)
                    assertEquals(OfflineUniverse.VIDEO, copies.items[3].universe)
                    assertFalse(copies.items[3].playable)
                    assertNull(copies.items[3].item.downloadId)
                    assertEquals(OfflineUniverse.BOOKS, copies.items[4].universe)
                    assertFalse(copies.items[4].playable)
                    assertNull(copies.items[4].item.downloadId)
                    assertEquals(Long.MAX_VALUE, copies.items[4].downloadedBytes)
                    assertEquals(Long.MAX_VALUE, copies.items[4].totalBytes)
                    assertEquals(Long.MAX_VALUE, copies.items[4].reclaimableBytes)

                    // Transfers: never playable or stamped with downloadId; preserves statuses and flags.
                    val transfers = requireNotNull(messenger.offlinePage(0, transfers = true, offset = 5, limit = 10))
                    assertNull(transfers.problem)
                    assertEquals(
                        listOf(OfflineStatus.QUEUED, OfflineStatus.FAILED, OfflineStatus.CANCELLED, OfflineStatus.COMPLETED),
                        transfers.items.map { it.status },
                    )
                    assertEquals(
                        listOf(OfflineUniverse.MUSIC, OfflineUniverse.VIDEO, OfflineUniverse.BOOKS, OfflineUniverse.MUSIC),
                        transfers.items.map { it.universe },
                    )
                    assertTrue(transfers.items.none { it.playable })
                    assertTrue(transfers.items.all { it.item.downloadId == null })
                    assertNull(transfers.items[0].totalBytes)
                    assertTrue(transfers.items[0].canCancel)
                    assertTrue(transfers.items[1].canRetry)
                    assertTrue(transfers.items[1].canRemove)
                    assertEquals(listOf(Triple(false, 0u, 25u), Triple(true, 5u, 10u)), calls)

                    // Bounds validation rejected without hitting host.
                    val callsBeforeInvalid = calls.size
                    for ((offset, limit) in listOf(-1L to 10L, 0L to 0L, 0L to 101L, (UInt.MAX_VALUE.toLong() + 1L) to 10L)) {
                        assertEquals(PlaybackProblem.FAILED, messenger.offlinePage(0, true, offset, limit)?.problem)
                        assertEquals(PlaybackProblem.FAILED, messenger.offlinePage(0, false, offset, limit)?.problem)
                    }
                    assertEquals(callsBeforeInvalid, calls.size)

                    // Stale revision before call returns null without hitting host.
                    assertNull(messenger.offlinePage(99, true))
                    assertNull(messenger.offlinePage(99, false))
                    assertEquals(callsBeforeInvalid, calls.size)

                    // FfiException maps to typed problems.
                    runtime.readOfflinePage = { _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.offlinePage(0, false)?.problem)
                    runtime.readOfflinePage = { _, _, _ -> throw FfiException.Offline("net") }
                    assertEquals(PlaybackProblem.OFFLINE, messenger.offlinePage(0, true)?.problem)
                    runtime.readOfflinePage = { _, _, _ -> throw FfiException.NotFound("gone") }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.offlinePage(0, false)?.problem)
                    runtime.readOfflinePage = { _, _, _ -> throw FfiException.Plugin("err") }
                    assertEquals(PlaybackProblem.FAILED, messenger.offlinePage(0, true)?.problem)

                    // Revision bump while queued on IO aborts before hitting host.
                    val callsBeforeQueued = calls.size
                    runtime.readOfflinePage = { t, o, l ->
                        calls += Triple(t, o, l)
                        listOf(playableCopy)
                    }
                    gatedIo.pauseNext()
                    val queued = async { messenger.offlinePage(0, false) }
                    gatedIo.awaitPaused()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)
                    gatedIo.release()
                    assertNull(queued.await())
                    assertEquals(callsBeforeQueued, calls.size)

                    // Revision bump while in-flight discards stale results.
                    runtime.readOfflinePage = { _, _, _ ->
                        inFlightGate.block()
                        listOf(playableCopy)
                    }
                    val stale = async { messenger.offlinePage(1, false) }
                    inFlightGate.entered.await()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    inFlightGate.release()
                    assertNull(stale.await())

                    // Detach during in-flight read discards result; relisten restores reads.
                    runtime.readOfflinePage = { _, _, _ ->
                        detachGate.block()
                        listOf(playableCopy)
                    }
                    val detached = async { messenger.offlinePage(2, false) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertNull(detached.await())

                    runtime.readOfflinePage = { _, _, _ -> listOf(playableCopy) }
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    assertEquals(listOf("dl-music-1"), requireNotNull(messenger.offlinePage(2, false)).items.map { it.id })
                } finally {
                    inFlightGate.release()
                    detachGate.release()
                    gatedIo.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun manageDownloadRunsOnIoAllowsCancelDuringRetryNeverBlocksExecutorAndHandlesRevisionAndErrors() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedIo = GatedDispatcher(Dispatchers.IO)
                val singleExecutor = Dispatchers.IO.limitedParallelism(1)
                val runtime = FakePlaybackRuntime(dispatcher, executor = singleExecutor, io = gatedIo)
                val calls = Collections.synchronizedList(mutableListOf<Triple<String, String, FfiOfflineAction>>())
                runtime.manageDownloadHandler = { id, version, action ->
                    calls += Triple(id, version, action)
                    true
                }

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                val retryGate = BlockingGate()
                val detachGate = BlockingGate()
                bridge.attach(messenger)
                try {
                    // Before listen, returns DISCONNECTED without hitting host.
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        messenger.manageDownload(0, "dl-1", "v1", OfflineAction.CANCEL),
                    )
                    assertTrue(calls.isEmpty())

                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Stale revision and blank id/version rejected without hitting host.
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(99, "dl-1", "v1", OfflineAction.CANCEL))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "", "v1", OfflineAction.CANCEL))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "  ", "v1", OfflineAction.RETRY))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "dl-1", "", OfflineAction.REMOVE))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "dl-1", "  ", OfflineAction.REMOVE))
                    assertTrue(calls.isEmpty())

                    // Happy path for CANCEL, RETRY, REMOVE.
                    assertNull(messenger.manageDownload(0, "dl-1", "v1", OfflineAction.CANCEL))
                    assertNull(messenger.manageDownload(0, "dl-2", "v2", OfflineAction.RETRY))
                    assertNull(messenger.manageDownload(0, "dl-3", "v3", OfflineAction.REMOVE))
                    assertEquals(
                        listOf(
                            Triple("dl-1", "v1", FfiOfflineAction.CANCEL),
                            Triple("dl-2", "v2", FfiOfflineAction.RETRY),
                            Triple("dl-3", "v3", FfiOfflineAction.REMOVE),
                        ),
                        calls,
                    )

                    // Stale version or invalid action returning false maps to UNAVAILABLE.
                    runtime.manageDownloadHandler = { _, _, _ -> false }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "dl-1", "stale", OfflineAction.REMOVE))

                    // Own library revision bump emitted during host.manageDownload is tolerated.
                    runtime.manageDownloadHandler = { id, version, action ->
                        calls += Triple(id, version, action)
                        runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                        true
                    }
                    assertNull(messenger.manageDownload(0, "dl-4", "v4", OfflineAction.REMOVE))
                    assertEquals(1L, (messenger.events.receive() as Player).libraryRevision)

                    // Typed FfiException mapping.
                    runtime.manageDownloadHandler = { _, _, _ -> throw FfiException.Storage("disk") }
                    assertEquals(PlaybackProblem.STORAGE, messenger.manageDownload(1, "dl-1", "v1", OfflineAction.REMOVE))
                    runtime.manageDownloadHandler = { _, _, _ -> throw FfiException.Offline("net") }
                    assertEquals(PlaybackProblem.OFFLINE, messenger.manageDownload(1, "dl-1", "v1", OfflineAction.RETRY))
                    runtime.manageDownloadHandler = { _, _, _ -> throw FfiException.NotFound("gone") }
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(1, "dl-1", "v1", OfflineAction.CANCEL))
                    runtime.manageDownloadHandler = { _, _, _ -> throw FfiException.Plugin("boom") }
                    assertEquals(PlaybackProblem.FAILED, messenger.manageDownload(1, "dl-1", "v1", OfflineAction.RETRY))

                    // Revision bump while queued waiting for IO aborts with UNAVAILABLE without calling host.
                    val callsBeforeQueued = calls.size
                    runtime.manageDownloadHandler = { id, version, action ->
                        calls += Triple(id, version, action)
                        true
                    }
                    gatedIo.pauseNext()
                    val queued = async { messenger.manageDownload(1, "dl-queued", "v1", OfflineAction.RETRY) }
                    gatedIo.awaitPaused()
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    assertEquals(2L, (messenger.events.receive() as Player).libraryRevision)
                    gatedIo.release()
                    assertEquals(PlaybackProblem.UNAVAILABLE, queued.await())
                    assertEquals(callsBeforeQueued, calls.size)

                    // Blocking RETRY on IO must neither block playback executor nor prevent concurrent CANCEL.
                    val cancelSeen = CompletableDeferred<Unit>()
                    runtime.manageDownloadHandler = { id, version, action ->
                        calls += Triple(id, version, action)
                        when (action) {
                            FfiOfflineAction.RETRY -> {
                                retryGate.block()
                                true
                            }
                            FfiOfflineAction.CANCEL -> {
                                cancelSeen.complete(Unit)
                                true
                            }
                            FfiOfflineAction.REMOVE -> true
                        }
                    }
                    val retryJob = async { messenger.manageDownload(2, "dl-live", "v1", OfflineAction.RETRY) }
                    retryGate.entered.await()
                    withTimeout(1_000) {
                        // Playback executor command completes immediately while RETRY is blocked on IO.
                        assertNull(
                            messenger.sendCommand(
                                PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false),
                            ),
                        )
                        // Concurrent CANCEL completes immediately without waiting for RETRY to finish.
                        assertNull(messenger.manageDownload(2, "dl-live", "v1", OfflineAction.CANCEL))
                        cancelSeen.await()
                    }
                    retryGate.release()
                    assertNull(retryJob.await())
                    assertEquals(listOf("a"), runtime.likeCalls.map { it.mediaId })

                    // Detach while host.manageDownload is running returns DISCONNECTED.
                    runtime.manageDownloadHandler = { _, _, _ ->
                        detachGate.block()
                        true
                    }
                    val detaching = async { messenger.manageDownload(2, "dl-detach", "v1", OfflineAction.REMOVE) }
                    detachGate.entered.await()
                    messenger.invokeEventChannel("cancel")
                    detachGate.release()
                    assertEquals(PlaybackProblem.DISCONNECTED, detaching.await())
                } finally {
                    retryGate.release()
                    detachGate.release()
                    gatedIo.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun downloadOriginPlaybackAndFavoriteValidateMembershipLeaseAndExclusiveOrigins() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            val runtime = FakePlaybackRuntime(dispatcher)
            runtime.items["dl-track"] = mediaItem("dl-track", liked = false)
            runtime.items["dl-track-2"] = mediaItem("dl-track-2", liked = false)
            runtime.offlineMemberships += ("dl-1" to "dl-track")
            runtime.offlineMemberships += ("dl-2" to "dl-track-2")
            runtime.localTrackMemberships += (null to "dl-track")
            runtime.playlistMemberships += ("pl-1" to "dl-track")
            runtime.memberships += ("alb-1" to "dl-track")
            runtime.heardIds = setOf("dl-track")

            val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
            val session = PlaybackSession(runtime, this, events::trySend, tick = { awaitCancellation() })
            val observer = launch { session.observe() }
            try {
                assertEquals(Connection(false), events.receive())
                assertTrue(events.receive() is Player)

                val memberChecks = mutableListOf<Pair<String, String>>()
                runtime.offlineMemberCheck = { downloadId, mediaId ->
                    memberChecks += downloadId to mediaId
                    (downloadId to mediaId) in runtime.offlineMemberships
                }

                // Mutually exclusive origins rejected before calling host membership/mutation methods.
                val conflicting = listOf(
                    PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, parentId = "alb-1", downloadId = "dl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, playlistId = "pl-1", downloadId = "dl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, localOrigin = "", downloadId = "dl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, fromLikedTracks = true, downloadId = "dl-1"),
                    PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, fromListening = true, downloadId = "dl-1"),
                )
                for (bad in conflicting) {
                    assertEquals(PlaybackProblem.UNAVAILABLE, session.send(bad))
                }
                assertTrue(memberChecks.isEmpty())
                assertTrue(runtime.likeCalls.isEmpty())

                // Blank downloadId rejected without hitting host.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, downloadId = "")),
                )
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, false, downloadId = "   ")),
                )
                assertTrue(memberChecks.isEmpty())

                // Non-member rejected for FAVORITE even if track is in preview list.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "a", null, null, false, false, downloadId = "dl-1")),
                )
                assertEquals(listOf("dl-1" to "a"), memberChecks)
                assertTrue(runtime.likeCalls.isEmpty())

                // Member with stale liked state rejected for FAVORITE.
                assertEquals(
                    PlaybackProblem.UNAVAILABLE,
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, liked = true, downloadId = "dl-1")),
                )
                assertTrue(runtime.likeCalls.isEmpty())

                // Valid download member FAVORITE succeeds without Media3 connection when unselected.
                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.FAVORITE, "dl-track", null, null, false, liked = false, downloadId = "dl-1")),
                )
                assertEquals(listOf("dl-track" to true), runtime.likeCalls.map { it.mediaId to it.liked })

                // Non-member rejected for START even when track is in preview list.
                val badStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "a", null, null, false, false, downloadId = "dl-1"))
                }
                val badConn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                badConn.connect()
                assertEquals(Connection(true), events.receive())
                assertEquals(PlaybackProblem.UNAVAILABLE, badStart.await())
                assertTrue(runtime.setQueueCalls.isEmpty())
                assertEquals(Connection(false), events.receive())
                badConn.cancelled.await()

                // Valid download member START succeeds even though track is not in preview or imports.
                val firstStart = async {
                    session.send(PlaybackCommand(PlaybackAction.START, "dl-track", null, null, false, true, downloadId = "dl-1"))
                }
                val firstConn = runtime.connections.receive()
                runtime.playbackGeneration = Any()
                firstConn.connect()
                assertEquals(Connection(true), events.receive())
                assertNull(firstStart.await())
                assertEquals(listOf("dl-track"), runtime.setQueueCalls.single().mediaIds)

                // Valid download member START succeeds when selected with active lease.
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("dl-track"),
                    loadId = 6uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertTrue(events.receive() is Player)

                assertNull(
                    session.send(PlaybackCommand(PlaybackAction.START, "dl-track-2", "dl-track", 6L, true, false, downloadId = "dl-2")),
                )
                assertEquals(listOf("dl-track-2"), runtime.setQueueCalls.last().mediaIds)

                // Lease loss during offlineMember returns DISCONNECTED without enqueueing.
                runtime.offlineMemberCheck = { _, _ ->
                    runtime.playbackGeneration = Any()
                    true
                }
                assertEquals(
                    PlaybackProblem.DISCONNECTED,
                    session.send(PlaybackCommand(PlaybackAction.START, "dl-track-2", "dl-track", 6L, true, false, downloadId = "dl-2")),
                )
                assertEquals(2, runtime.setQueueCalls.size)
            } finally {
                observer.cancelAndJoin()
            }
        }
    }

    @Test
    fun crossFlowInvalidationExpiresConcurrentReadsIncludingLocalAndDownloadsWhilePlaybackContinues() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(
                    dispatcher,
                    executor = Dispatchers.IO.limitedParallelism(1),
                    io = Dispatchers.IO,
                )
                val folderTrack = mediaItem("trk-fld", liked = false, durationMs = 180_000uL).copy(title = "Folder Song")
                val downloadTrack = mediaItem("trk-dl", liked = true, durationMs = 120_000uL).copy(title = "Offline Song")
                val album = destinationItem("alb-1", artist = false, title = "Album One")
                val playlist = FfiMusicPlaylist("pl-1", "Mix", "v1", 1u, null)
                val folder = FfiLocalFolder(
                    id = "fld-1",
                    title = "Music Folder",
                    uri = "content://com.android.externalstorage.documents/tree/primary%3AMusic",
                    count = 1uL,
                    revoked = false,
                    failed = false,
                )
                val playableCopy = FfiOfflineEntry(
                    id = "dl-1",
                    version = "v1:ok",
                    item = downloadTrack,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 4096uL,
                    totalBytes = 4096uL,
                    reclaimableBytes = 4096uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val failedTransfer = FfiOfflineEntry(
                    id = "dl-2",
                    version = "v1:fail",
                    item = folderTrack,
                    status = FfiDownloadStatus.FAILED,
                    downloadedBytes = 512uL,
                    totalBytes = 2048uL,
                    reclaimableBytes = 512uL,
                    playable = false,
                    canCancel = false,
                    canRetry = true,
                    canRemove = true,
                )
                val overview = FfiMusicOverview(
                    savedTracks = 2,
                    likedTracks = 1,
                    hasHistory = true,
                    hasAlbums = true,
                    hasArtists = false,
                )
                runtime.preview = emptyList()
                runtime.imported = listOf(folderTrack.id)
                runtime.items[folderTrack.id] = folderTrack
                runtime.items[downloadTrack.id] = downloadTrack
                runtime.destinations[album.id] = album
                runtime.localFoldersById[folder.id] = folder
                runtime.snapshot = snapshotOf(
                    currentItem = folderTrack,
                    loadId = 11uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.playhead = FfiPlayheadSnapshot(11uL, 10_000uL, 180_000uL, 0uL, true, 0)
                val serviceGen = Any()
                runtime.playbackGeneration = serviceGen

                val tickWaiting = Channel<Unit>(Channel.UNLIMITED)
                val tickGate = Channel<Unit>(Channel.RENDEZVOUS)
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(
                    runtime,
                    this,
                    owner.lifecycle,
                    tick = {
                        tickWaiting.trySend(Unit)
                        tickGate.receive()
                    },
                )

                val musicGate = BlockingGate()
                val detailGate = BlockingGate()
                val playlistGate = BlockingGate()
                val localFolderGate = BlockingGate()
                val localTrackGate = BlockingGate()
                val offlineCopyGate = BlockingGate()
                val offlineTransferGate = BlockingGate()
                val retryGate = BlockingGate()
                val hostCalls = AtomicInteger(0)

                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    val initial = messenger.events.receive() as Player
                    assertEquals(0L, initial.libraryRevision)
                    assertEquals(11L, initial.loadId)
                    assertEquals(folderTrack.id, initial.track?.id)
                    assertTrue(initial.playing)
                    assertTrue(initial.selected)
                    assertEquals(Position(11L, 10_000L, 180_000L, true), messenger.events.receive())
                    val conn = runtime.connections.receive()
                    conn.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    tickWaiting.receive()

                    // Block concurrent L1, L5, L6, L7 and L8 reads across a LIBRARY invalidation.
                    runtime.readMusic = { _, _ ->
                        hostCalls.incrementAndGet()
                        musicGate.block()
                        FfiMusicPage(listOf(downloadTrack), overview)
                    }
                    runtime.readDetail = { _, _, _ ->
                        hostCalls.incrementAndGet()
                        detailGate.block()
                        listOf(folderTrack)
                    }
                    runtime.readPlaylistPage = { _, _, _ ->
                        hostCalls.incrementAndGet()
                        playlistGate.block()
                        FfiMusicPlaylistPage(playlist, listOf(folderTrack))
                    }
                    runtime.readLocalFolders = { _, _ ->
                        hostCalls.incrementAndGet()
                        localFolderGate.block()
                        listOf(folder)
                    }
                    runtime.readLocalTracks = { _, _, _ ->
                        hostCalls.incrementAndGet()
                        localTrackGate.block()
                        listOf(folderTrack)
                    }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        hostCalls.incrementAndGet()
                        if (transfers) {
                            offlineTransferGate.block()
                            listOf(failedTransfer)
                        } else {
                            offlineCopyGate.block()
                            listOf(playableCopy)
                        }
                    }

                    val staleMusic = async { messenger.musicPage(0) }
                    val staleDetail = async { messenger.detailPage(0, album.id) }
                    val stalePlaylist = async { messenger.playlistPage(0, playlist.id) }
                    val staleFolders = async { messenger.localFolders(0) }
                    val staleLocalTracks = async { messenger.localTracks(0, folder.id) }
                    val staleCopies = async { messenger.offlinePage(0, transfers = false) }
                    val staleTransfers = async { messenger.offlinePage(0, transfers = true) }

                    musicGate.entered.await()
                    detailGate.entered.await()
                    playlistGate.entered.await()
                    localFolderGate.entered.await()
                    localTrackGate.entered.await()
                    offlineCopyGate.entered.await()
                    offlineTransferGate.entered.await()

                    // An L6 playlist mutation emits a LIBRARY revision bump without disrupting playback.
                    runtime.editPlaylistHandler = {
                        runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                        FfiPlaylistResult(stale = false, id = playlist.id)
                    }
                    val editReply = requireNotNull(
                        messenger.editPlaylist(
                            0,
                            PlaylistEdit(PlaylistAction.APPEND, id = playlist.id, version = "v1", trackId = folderTrack.id),
                        ),
                    )
                    assertFalse(editReply.stale)
                    assertNull(editReply.problem)
                    assertEquals(playlist.id, editReply.id)

                    val rev1 = messenger.events.receive() as Player
                    assertEquals(1L, rev1.libraryRevision)
                    assertEquals(11L, rev1.loadId)
                    assertTrue(rev1.playing)
                    assertTrue(rev1.selected)
                    assertFalse(conn.cancelled.isCompleted)

                    // Playhead sampling and playback commands continue uninterrupted while IO reads remain blocked.
                    runtime.playhead = runtime.playhead.copy(positionMs = 14_000uL)
                    tickGate.send(Unit)
                    assertEquals(Position(11L, 14_000L, 180_000L, true), messenger.events.receive())
                    tickWaiting.receive()
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.SEEK, folderTrack.id, folderTrack.id, 11L, true, false, 20_000L),
                        ),
                    )
                    assertEquals(listOf(SeekCall(folderTrack.id, 11uL, 20_000uL)), runtime.seekCalls)

                    // Release all pre-invalidation reads; every cross-flow reply must expire as null.
                    musicGate.release()
                    detailGate.release()
                    playlistGate.release()
                    localFolderGate.release()
                    localTrackGate.release()
                    offlineCopyGate.release()
                    offlineTransferGate.release()
                    assertNull(staleMusic.await())
                    assertNull(staleDetail.await())
                    assertNull(stalePlaylist.await())
                    assertNull(staleFolders.await())
                    assertNull(staleLocalTracks.await())
                    assertNull(staleCopies.await())
                    assertNull(staleTransfers.await())

                    // Follow-up stale revision 0 calls are rejected before touching the host.
                    val callsBeforeStale = hostCalls.get()
                    assertNull(messenger.localFolders(0))
                    assertNull(messenger.localTracks(0, folder.id))
                    assertNull(messenger.offlinePage(0, transfers = false))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.manageDownload(0, "dl-1", "v1:ok", OfflineAction.REMOVE))
                    assertEquals(PlaybackProblem.UNAVAILABLE, messenger.favoriteDestination(0, album.id, true))
                    assertNull(messenger.editPlaylist(0, PlaylistEdit(PlaylistAction.CREATE, title = "Stale")))
                    assertEquals(callsBeforeStale, hostCalls.get())

                    // Blocking L8 RETRY on IO leaves concurrent CANCEL, LIBRARY invalidation, ticks and SEEK responsive.
                    val cancelSeen = CompletableDeferred<Unit>()
                    runtime.manageDownloadHandler = { _, _, action ->
                        when (action) {
                            FfiOfflineAction.RETRY -> {
                                retryGate.block()
                                true
                            }
                            FfiOfflineAction.CANCEL -> {
                                runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                                cancelSeen.complete(Unit)
                                true
                            }
                            FfiOfflineAction.REMOVE -> true
                        }
                    }
                    val retryJob = async { messenger.manageDownload(1, "dl-2", "v1:fail", OfflineAction.RETRY) }
                    retryGate.entered.await()
                    assertNull(messenger.manageDownload(1, "dl-2", "v1:fail", OfflineAction.CANCEL))
                    cancelSeen.await()
                    val rev2 = messenger.events.receive() as Player
                    assertEquals(2L, rev2.libraryRevision)
                    assertEquals(11L, rev2.loadId)
                    assertTrue(rev2.playing)
                    assertFalse(conn.cancelled.isCompleted)

                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.SEEK, folderTrack.id, folderTrack.id, 11L, true, false, 25_000L),
                        ),
                    )
                    runtime.playhead = runtime.playhead.copy(positionMs = 25_000uL)
                    tickGate.send(Unit)
                    assertEquals(Position(11L, 25_000L, 180_000L, true), messenger.events.receive())
                    tickWaiting.receive()
                    retryGate.release()
                    assertNull(retryJob.await())

                    // Fresh cross-flow reads at revision 2 succeed with expected origin stamps.
                    runtime.readMusic = { _, _ -> FfiMusicPage(listOf(downloadTrack), overview) }
                    runtime.readDetail = { _, _, _ -> listOf(folderTrack) }
                    runtime.readPlaylistPage = { _, _, _ -> FfiMusicPlaylistPage(playlist, listOf(folderTrack)) }
                    runtime.readLocalFolders = { _, _ -> listOf(folder) }
                    runtime.readLocalTracks = { _, _, _ -> listOf(folderTrack) }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        if (transfers) listOf(failedTransfer) else listOf(playableCopy)
                    }
                    assertEquals(listOf(downloadTrack.id), requireNotNull(messenger.musicPage(2)).tracks.map { it.id })
                    assertEquals(listOf(album.id), requireNotNull(messenger.detailPage(2, album.id)).tracks.map { it.parentId })
                    assertEquals(listOf(playlist.id), requireNotNull(messenger.playlistPage(2, playlist.id)).tracks.map { it.playlistId })
                    assertEquals(listOf(folder.id), requireNotNull(messenger.localFolders(2)).items.map { it.id })
                    assertEquals(listOf(folder.id), requireNotNull(messenger.localTracks(2, folder.id)).tracks.map { it.localOrigin })
                    val freshCopies = requireNotNull(messenger.offlinePage(2, transfers = false))
                    assertEquals(listOf("dl-1"), freshCopies.items.map { it.item.downloadId })
                    val freshTransfers = requireNotNull(messenger.offlinePage(2, transfers = true))
                    assertEquals(listOf<String?>(null), freshTransfers.items.map { it.item.downloadId })

                    assertTrue(runtime.setQueueCalls.isEmpty())
                    assertTrue(runtime.toggleCalls.isEmpty())
                    assertEquals(2, runtime.seekCalls.size)
                    assertFalse(conn.cancelled.isCompleted)
                } finally {
                    musicGate.release()
                    detailGate.release()
                    playlistGate.release()
                    localFolderGate.release()
                    localTrackGate.release()
                    offlineCopyGate.release()
                    offlineTransferGate.release()
                    retryGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun detachStopAndRelistenDuringLocalAndOfflineReadsPreserveUninterruptedPlayback() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakePlaybackRuntime(
                    dispatcher,
                    executor = Dispatchers.IO.limitedParallelism(1),
                    io = Dispatchers.IO,
                )
                val folderTrack = mediaItem("trk-fld", liked = false, durationMs = 120_000uL).copy(title = "Watched")
                val indTrack = mediaItem("trk-ind", liked = false, durationMs = 90_000uL).copy(title = "Individual")
                val downloadTrack = mediaItem("trk-dl", liked = true, durationMs = 100_000uL).copy(title = "Offline")
                val folder = FfiLocalFolder(
                    id = "fld-1",
                    title = "Vinyl",
                    uri = "content://com.android.externalstorage.documents/tree/primary%3AVinyl",
                    count = 1uL,
                    revoked = false,
                    failed = false,
                )
                val playableCopy = FfiOfflineEntry(
                    id = "dl-1",
                    version = "v1:ok",
                    item = downloadTrack,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 2048uL,
                    totalBytes = 2048uL,
                    reclaimableBytes = 2048uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                )
                val queuedTransfer = FfiOfflineEntry(
                    id = "dl-q",
                    version = "v1:q",
                    item = indTrack,
                    status = FfiDownloadStatus.QUEUED,
                    downloadedBytes = 0uL,
                    totalBytes = 1024uL,
                    reclaimableBytes = 0uL,
                    playable = false,
                    canCancel = true,
                    canRetry = false,
                    canRemove = false,
                )
                runtime.preview = emptyList()
                runtime.imported = listOf(folderTrack.id)
                runtime.items[folderTrack.id] = folderTrack
                runtime.items[indTrack.id] = indTrack
                runtime.items[downloadTrack.id] = downloadTrack
                runtime.localFoldersById[folder.id] = folder
                runtime.snapshot = snapshotOf(
                    currentItem = folderTrack,
                    loadId = 15uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.playhead = FfiPlayheadSnapshot(15uL, 5_000uL, 120_000uL, 0uL, true, 0)
                val serviceGen = Any()
                runtime.playbackGeneration = serviceGen

                val tickWaiting = Channel<Unit>(Channel.UNLIMITED)
                val tickGate = Channel<Unit>(Channel.RENDEZVOUS)
                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(
                    runtime,
                    this,
                    owner.lifecycle,
                    tick = {
                        tickWaiting.trySend(Unit)
                        tickGate.receive()
                    },
                )

                suspend fun awaitConnectedSession(expectedPos: Long, expectedRev: Long): ConnectionAttempt {
                    assertEquals(Connection(false), messenger.events.receive())
                    val player = messenger.events.receive() as Player
                    assertEquals(expectedRev, player.libraryRevision)
                    assertEquals(15L, player.loadId)
                    assertEquals(folderTrack.id, player.track?.id)
                    assertTrue(player.playing)
                    assertTrue(player.selected)
                    assertEquals(Position(15L, expectedPos, 120_000L, true), messenger.events.receive())
                    val attempt = runtime.connections.receive()
                    attempt.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    tickWaiting.receive()
                    return attempt
                }

                val stopFolderGate = BlockingGate()
                val stopTrackGate = BlockingGate()
                val stopCopyGate = BlockingGate()
                val stopTransferGate = BlockingGate()
                val stopManageGate = BlockingGate()
                val relistenTrackGate = BlockingGate()
                val relistenOfflineGate = BlockingGate()
                val detachLookupGate = BlockingGate()
                val detachOfflineGate = BlockingGate()
                var conn2: ConnectionAttempt? = null

                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    val conn1 = awaitConnectedSession(expectedPos = 5_000L, expectedRev = 0L)

                    // Phase 1: Activity STOP + RESTART at the same revision during in-flight L7/L8 reads and mutations.
                    runtime.readLocalFolders = { _, _ ->
                        stopFolderGate.block()
                        listOf(folder)
                    }
                    runtime.readLocalTracks = { _, _, _ ->
                        stopTrackGate.block()
                        listOf(folderTrack)
                    }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        if (transfers) {
                            stopTransferGate.block()
                            listOf(queuedTransfer)
                        } else {
                            stopCopyGate.block()
                            listOf(playableCopy)
                        }
                    }
                    runtime.manageDownloadHandler = { _, _, _ ->
                        stopManageGate.block()
                        true
                    }

                    val stoppedFolders = async { messenger.localFolders(0) }
                    val stoppedTracks = async { messenger.localTracks(0, folder.id) }
                    val stoppedCopies = async { messenger.offlinePage(0, transfers = false) }
                    val stoppedTransfers = async { messenger.offlinePage(0, transfers = true) }
                    val stoppedManage = async { messenger.manageDownload(0, "dl-1", "v1:ok", OfflineAction.REMOVE) }

                    stopFolderGate.entered.await()
                    stopTrackGate.entered.await()
                    stopCopyGate.entered.await()
                    stopTransferGate.entered.await()
                    stopManageGate.entered.await()

                    owner.registry.currentState = Lifecycle.State.CREATED
                    conn1.cancelled.await()
                    conn1.finished.await()

                    // Service keeps playing while activity is stopped; restart attaches to the same load and revision.
                    runtime.playhead = runtime.playhead.copy(positionMs = 19_000uL)
                    runtime.readLocalFolders = { _, _ -> listOf(folder) }
                    runtime.readLocalTracks = { folderId, _, _ -> if (folderId == null) listOf(indTrack) else listOf(folderTrack) }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        if (transfers) listOf(queuedTransfer) else listOf(playableCopy)
                    }
                    runtime.manageDownloadHandler = { _, _, _ -> true }

                    owner.registry.currentState = Lifecycle.State.STARTED
                    conn2 = awaitConnectedSession(expectedPos = 19_000L, expectedRev = 0L)
                    conn2.delayDisconnect = true

                    // Blocked reads and mutations from the stopped session must expire without clobbering the restarted session.
                    stopFolderGate.release()
                    stopTrackGate.release()
                    stopCopyGate.release()
                    stopTransferGate.release()
                    stopManageGate.release()
                    assertNull(stoppedFolders.await())
                    assertNull(stoppedTracks.await())
                    assertNull(stoppedCopies.await())
                    assertNull(stoppedTransfers.await())
                    assertEquals(PlaybackProblem.DISCONNECTED, stoppedManage.await())
                    assertTrue(messenger.events.tryReceive().isFailure)

                    assertEquals(listOf(folder.id), requireNotNull(messenger.localFolders(0)).items.map { it.id })
                    assertEquals(listOf(folder.id), requireNotNull(messenger.localTracks(0, folder.id)).tracks.map { it.localOrigin })
                    assertEquals(listOf("dl-1"), requireNotNull(messenger.offlinePage(0, transfers = false)).items.map { it.item.downloadId })
                    runtime.playhead = runtime.playhead.copy(positionMs = 23_000uL)
                    tickGate.send(Unit)
                    assertEquals(Position(15L, 23_000L, 120_000L, true), messenger.events.receive())
                    tickWaiting.receive()
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.SEEK, folderTrack.id, folderTrack.id, 15L, true, false, 25_000L),
                        ),
                    )

                    // Phase 2: EventChannel cancel + relisten during in-flight L7/L8 reads and delayed conn2 disconnect.
                    runtime.readLocalTracks = { _, _, _ ->
                        relistenTrackGate.block()
                        listOf(indTrack)
                    }
                    runtime.readOfflinePage = { _, _, _ ->
                        relistenOfflineGate.block()
                        listOf(playableCopy)
                    }
                    val oldRelistenTracks = async { messenger.localTracks(0, null) }
                    val oldRelistenOffline = async { messenger.offlinePage(0, transfers = false) }
                    relistenTrackGate.entered.await()
                    relistenOfflineGate.entered.await()

                    messenger.invokeEventChannel("cancel")
                    conn2.cancelled.await()
                    runtime.playhead = runtime.playhead.copy(positionMs = 31_000uL)
                    runtime.readLocalTracks = { folderId, _, _ -> if (folderId == null) listOf(indTrack) else listOf(folderTrack) }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        if (transfers) listOf(queuedTransfer) else listOf(playableCopy)
                    }

                    messenger.invokeEventChannel("listen")
                    val conn3 = awaitConnectedSession(expectedPos = 31_000L, expectedRev = 0L)
                    conn2.releaseDisconnect()
                    conn2.finished.await()
                    assertTrue(messenger.events.tryReceive().isFailure)
                    relistenTrackGate.release()
                    relistenOfflineGate.release()
                    assertNull(oldRelistenTracks.await())
                    assertNull(oldRelistenOffline.await())
                    assertEquals(listOf(""), requireNotNull(messenger.localTracks(0, null)).tracks.map { it.localOrigin })
                    assertEquals(listOf("dl-1"), requireNotNull(messenger.offlinePage(0, transfers = false)).items.map { it.item.downloadId })

                    // Phase 3: Full bridge detach + reattach during in-flight L7 folder lookup and L8 transfer read.
                    val staleLocalTrackReads = AtomicInteger(0)
                    runtime.readLocalFolder = { id ->
                        detachLookupGate.block()
                        runtime.localFoldersById[id]
                    }
                    runtime.readLocalTracks = { _, _, _ ->
                        staleLocalTrackReads.incrementAndGet()
                        listOf(folderTrack)
                    }
                    runtime.readOfflinePage = { _, _, _ ->
                        detachOfflineGate.block()
                        listOf(queuedTransfer)
                    }
                    val detachedFolderTracks = async { messenger.localTracks(0, folder.id) }
                    val detachedTransfers = async { messenger.offlinePage(0, transfers = true) }
                    detachLookupGate.entered.await()
                    detachOfflineGate.entered.await()

                    bridge.detach(messenger)
                    conn3.cancelled.await()
                    assertTrue(messenger.handlers.isEmpty())

                    // Reattach while old IO reads are still blocked; releasing them must expire without invoking localTracks.
                    runtime.playhead = runtime.playhead.copy(positionMs = 44_000uL)
                    runtime.readLocalFolder = { id -> runtime.localFoldersById[id] }
                    runtime.readOfflinePage = { transfers, _, _ ->
                        if (transfers) listOf(queuedTransfer) else listOf(playableCopy)
                    }
                    bridge.attach(messenger)
                    messenger.invokeEventChannel("listen")
                    val conn4 = awaitConnectedSession(expectedPos = 44_000L, expectedRev = 0L)

                    detachLookupGate.release()
                    detachOfflineGate.release()
                    assertNull(detachedFolderTracks.await())
                    assertEquals(0, staleLocalTrackReads.get())
                    assertNull(detachedTransfers.await())

                    runtime.readLocalTracks = { folderId, _, _ -> if (folderId == null) listOf(indTrack) else listOf(folderTrack) }
                    assertEquals(listOf(folder.id), requireNotNull(messenger.localTracks(0, folder.id)).tracks.map { it.localOrigin })
                    assertEquals(listOf("dl-q"), requireNotNull(messenger.offlinePage(0, transfers = true)).items.map { it.id })
                    runtime.playhead = runtime.playhead.copy(positionMs = 48_000uL)
                    tickGate.send(Unit)
                    assertEquals(Position(15L, 48_000L, 120_000L, true), messenger.events.receive())
                    tickWaiting.receive()

                    assertFalse(conn4.cancelled.isCompleted)
                    assertTrue(runtime.setQueueCalls.isEmpty())
                    assertTrue(runtime.toggleCalls.isEmpty())
                    assertEquals(listOf(SeekCall(folderTrack.id, 15uL, 25_000uL)), runtime.seekCalls)
                } finally {
                    conn2?.releaseDisconnect()
                    stopFolderGate.release()
                    stopTrackGate.release()
                    stopCopyGate.release()
                    stopTransferGate.release()
                    stopManageGate.release()
                    relistenTrackGate.release()
                    relistenOfflineGate.release()
                    detachLookupGate.release()
                    detachOfflineGate.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun staleCommandsAcrossOriginsLifecycleAndTrackSwitchNeverDisruptActivePlayback() = runBlocking {
        withTimeout(8_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedExecutor = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, executor = gatedExecutor, io = Dispatchers.IO)
                val folderTrack = mediaItem("trk-fld", liked = false, durationMs = 150_000uL)
                val downloadTrack = mediaItem("trk-dl", liked = false, durationMs = 90_000uL)
                val playlistTrack = mediaItem("trk-pl", liked = false, durationMs = 100_000uL)
                val albumTrack = mediaItem("trk-alb", liked = false, durationMs = 110_000uL)
                runtime.preview = emptyList()
                runtime.items[folderTrack.id] = folderTrack
                runtime.items[downloadTrack.id] = downloadTrack
                runtime.items[playlistTrack.id] = playlistTrack
                runtime.items[albumTrack.id] = albumTrack
                runtime.localTrackMemberships += ("fld-1" to folderTrack.id)
                runtime.offlineMemberships += ("dl-1" to downloadTrack.id)
                runtime.playlistMemberships += ("pl-1" to playlistTrack.id)
                runtime.memberships += ("alb-1" to albumTrack.id)

                val messenger = FakeBinaryMessenger()
                val owner = FakeLifecycleOwner()
                owner.registry.currentState = Lifecycle.State.STARTED
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })

                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(0L, (messenger.events.receive() as Player).libraryRevision)

                    // Start playback from an L7 watched folder, then switch to an L8 playable download.
                    val startL7 = async {
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.START, folderTrack.id, null, null, false, false, localOrigin = "fld-1"),
                        )
                    }
                    val conn1 = runtime.connections.receive()
                    val serviceGen1 = Any()
                    runtime.playbackGeneration = serviceGen1
                    conn1.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    assertNull(startL7.await())
                    assertEquals(listOf(SetQueueCall(listOf(folderTrack.id), 0uL, null, null)), runtime.setQueueCalls)

                    runtime.snapshot = snapshotOf(
                        currentItem = folderTrack,
                        loadId = 20uL,
                        state = FfiPlaybackState.PLAYING,
                        toggleWillPause = true,
                        seekable = true,
                    )
                    runtime.playhead = FfiPlayheadSnapshot(20uL, 10_000uL, 150_000uL, 0uL, true, 0)
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                    assertEquals(20L, (messenger.events.receive() as Player).loadId)
                    assertEquals(Position(20L, 10_000L, 150_000L, true), messenger.events.receive())

                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(
                                PlaybackAction.START,
                                downloadTrack.id,
                                folderTrack.id,
                                20L,
                                true,
                                false,
                                downloadId = "dl-1",
                            ),
                        ),
                    )
                    assertEquals(
                        SetQueueCall(listOf(downloadTrack.id), 0uL, folderTrack.id, 20uL),
                        runtime.setQueueCalls.last(),
                    )

                    runtime.snapshot = snapshotOf(
                        currentItem = downloadTrack,
                        loadId = 21uL,
                        state = FfiPlaybackState.PLAYING,
                        toggleWillPause = true,
                        seekable = true,
                    )
                    runtime.playhead = FfiPlayheadSnapshot(21uL, 2_000uL, 90_000uL, 0uL, true, 0)
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
                    assertEquals(21L, (messenger.events.receive() as Player).loadId)
                    assertEquals(Position(21L, 2_000L, 90_000L, true), messenger.events.receive())

                    // Stop folder tracking and remove the offline copy while downloadTrack keeps playing.
                    runtime.localTrackMemberships.remove("fld-1" to folderTrack.id)
                    runtime.offlineMemberships.remove("dl-1" to downloadTrack.id)

                    // Stale load, revoked L7/L8 origin, and mismatched liked commands must all be rejected cleanly.
                    val staleCommands = listOf(
                        PlaybackCommand(PlaybackAction.TOGGLE, folderTrack.id, folderTrack.id, 20L, true, false),
                        PlaybackCommand(PlaybackAction.SEEK, folderTrack.id, folderTrack.id, 20L, true, false, 15_000L),
                        PlaybackCommand(PlaybackAction.START, playlistTrack.id, folderTrack.id, 20L, true, false, playlistId = "pl-1"),
                        PlaybackCommand(PlaybackAction.START, folderTrack.id, downloadTrack.id, 21L, true, false, localOrigin = "fld-1"),
                        PlaybackCommand(PlaybackAction.START, downloadTrack.id, downloadTrack.id, 21L, true, false, downloadId = "dl-1"),
                        PlaybackCommand(PlaybackAction.FAVORITE, playlistTrack.id, null, null, false, liked = true, playlistId = "pl-1"),
                        PlaybackCommand(PlaybackAction.FAVORITE, albumTrack.id, null, null, false, liked = true, parentId = "alb-1"),
                    )
                    for (stale in staleCommands) {
                        assertEquals(PlaybackProblem.UNAVAILABLE, messenger.sendCommand(stale))
                    }
                    assertEquals(2, runtime.setQueueCalls.size)
                    assertTrue(runtime.toggleCalls.isEmpty())
                    assertTrue(runtime.seekCalls.isEmpty())
                    assertTrue(runtime.likeCalls.isEmpty())

                    // Live commands for the current load still succeed after offline copy removal.
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.SEEK, downloadTrack.id, downloadTrack.id, 21L, true, false, 12_000L),
                        ),
                    )
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.FAVORITE, downloadTrack.id, downloadTrack.id, 21L, true, false),
                        ),
                    )
                    assertEquals(listOf(SeekCall(downloadTrack.id, 21uL, 12_000uL)), runtime.seekCalls)
                    assertEquals(listOf(downloadTrack.id to true), runtime.likeCalls.map { it.mediaId to it.liked })

                    // Commands queued on the executor before an activity stop/restart must never replay.
                    val editCalls = AtomicInteger(0)
                    runtime.editPlaylistHandler = {
                        editCalls.incrementAndGet()
                        FfiPlaylistResult(stale = false, id = "pl-new")
                    }
                    gatedExecutor.pauseNext()
                    val queuedStart = async {
                        messenger.sendCommand(
                            PlaybackCommand(
                                PlaybackAction.START,
                                playlistTrack.id,
                                downloadTrack.id,
                                21L,
                                true,
                                false,
                                playlistId = "pl-1",
                            ),
                        )
                    }
                    gatedExecutor.awaitPaused()
                    gatedExecutor.pauseNext()
                    val queuedToggle = async {
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.TOGGLE, downloadTrack.id, downloadTrack.id, 21L, true, true),
                        )
                    }
                    gatedExecutor.awaitPaused()
                    gatedExecutor.pauseNext()
                    val queuedEdit = async {
                        messenger.editPlaylist(0, PlaylistEdit(PlaylistAction.CREATE, title = "Late"))
                    }
                    gatedExecutor.awaitPaused()

                    owner.registry.currentState = Lifecycle.State.CREATED
                    conn1.cancelled.await()
                    owner.registry.currentState = Lifecycle.State.STARTED
                    assertEquals(Connection(false), messenger.events.receive())
                    assertEquals(21L, (messenger.events.receive() as Player).loadId)
                    assertEquals(Position(21L, 2_000L, 90_000L, true), messenger.events.receive())
                    val conn2 = runtime.connections.receive()
                    conn2.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    gatedExecutor.release()
                    assertEquals(PlaybackProblem.DISCONNECTED, queuedStart.await())
                    assertEquals(PlaybackProblem.DISCONNECTED, queuedToggle.await())
                    assertNull(queuedEdit.await())
                    assertEquals(2, runtime.setQueueCalls.size)
                    assertTrue(runtime.toggleCalls.isEmpty())
                    assertEquals(0, editCalls.get())

                    // Rotating playbackGeneration while a cross-origin START is queued fences it without affecting playback.
                    gatedExecutor.pauseNext()
                    val staleGenStart = async {
                        messenger.sendCommand(
                            PlaybackCommand(
                                PlaybackAction.START,
                                albumTrack.id,
                                downloadTrack.id,
                                21L,
                                true,
                                false,
                                parentId = "alb-1",
                            ),
                        )
                    }
                    gatedExecutor.awaitPaused()
                    runtime.playbackGeneration = Any()
                    gatedExecutor.release()
                    assertEquals(PlaybackProblem.DISCONNECTED, staleGenStart.await())
                    assertEquals(2, runtime.setQueueCalls.size)

                    // Reconnecting on the new generation restores live commands for the uninterrupted load.
                    conn2.disconnect()
                    assertEquals(Connection(false), messenger.events.receive())
                    conn2.connect()
                    assertEquals(Connection(true), messenger.events.receive())
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(PlaybackAction.TOGGLE, downloadTrack.id, downloadTrack.id, 21L, true, true),
                        ),
                    )
                    assertEquals(listOf(ToggleCall(downloadTrack.id, 21uL, true)), runtime.toggleCalls)
                } finally {
                    gatedExecutor.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun queueSnapshotAndQueueChangedRevisionFencing() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val owner = FakeLifecycleOwner()
                owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
                val runtime = FakePlaybackRuntime(dispatcher)
                runtime.items["a"] = mediaItem("a", liked = true)
                runtime.items["b"] = mediaItem("b", liked = false)
                runtime.items["c"] = mediaItem("c", liked = false)
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("a"),
                    loadId = 7uL,
                    state = FfiPlaybackState.PAUSED,
                    seekable = true,
                ).copy(repeatMode = FfiRepeatMode.ALL, shuffle = true)
                runtime.queue = FfiQueueSnapshot(
                    entries = listOf(
                        queueEntry(10uL, "a"),
                        queueEntry(11uL, "b"),
                        queueEntry(12uL, "a"),
                    ),
                    currentIndex = 0uL,
                    currentEntryId = 10uL,
                    preResolvedNext = true,
                    version = 5uL,
                )
                val messenger = FakeBinaryMessenger()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    val initial = messenger.events.receive() as Player
                    assertEquals(PlaybackRepeatMode.ALL, initial.repeatMode)
                    assertEquals(true, initial.shuffle)
                    assertEquals(0L, initial.queueRevision)
                    assertEquals(0L, initial.libraryRevision)

                    runtime.itemReads.clear()
                    val snap = requireNotNull(messenger.queueSnapshot(0L, 0L))
                    assertEquals(5L, snap.version)
                    assertEquals(0L, snap.currentIndex)
                    assertEquals(10L, snap.currentEntryId)
                    assertEquals(listOf(10L, 11L, 12L), snap.entries.map { it.entryId })
                    assertEquals(listOf(true, false, true), snap.entries.map { it.track.liked })
                    // Deduplicated SQLite lookup: "a" appears twice in queue, read once.
                    assertEquals(listOf("a", "b"), runtime.itemReads)

                    // Stale queue or library revision returns null.
                    assertNull(messenger.queueSnapshot(1L, 0L))
                    assertNull(messenger.queueSnapshot(0L, 1L))

                    // FfiSnapshotKind.QUEUE emits QueueChanged(1L) independently of Player.
                    runtime.queue = runtime.queue.copy(
                        entries = listOf(queueEntry(10uL, "a"), queueEntry(13uL, "c")),
                        version = 6uL,
                    )
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.QUEUE, 6uL)
                    assertEquals(QueueChanged(1L), messenger.events.receive())
                    assertNull(messenger.queueSnapshot(0L, 0L))

                    // Updating library liked state refreshes liked flags on next revision.
                    runtime.items["c"] = mediaItem("c", liked = true)
                    runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                    val refreshedPlayer = messenger.events.receive() as Player
                    assertEquals(1L, refreshedPlayer.libraryRevision)
                    assertEquals(1L, refreshedPlayer.queueRevision)
                    val updated = requireNotNull(messenger.queueSnapshot(1L, 1L))
                    assertEquals(6L, updated.version)
                    assertEquals(listOf("a", "c"), updated.entries.map { it.track.id })
                    assertEquals(listOf(true, true), updated.entries.map { it.track.liked })
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun sendQueueActionsAndFencing() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val owner = FakeLifecycleOwner()
                owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
                val gatedExecutor = GatedDispatcher(dispatcher)
                val runtime = FakePlaybackRuntime(dispatcher, executor = gatedExecutor)
                runtime.items["a"] = mediaItem("a")
                runtime.items["b"] = mediaItem("b")
                runtime.items["c"] = mediaItem("c")
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("a"),
                    loadId = 3uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.queue = FfiQueueSnapshot(
                    entries = listOf(
                        queueEntry(10uL, "a"),
                        queueEntry(11uL, "b"),
                        queueEntry(12uL, "c"),
                    ),
                    currentIndex = 0uL,
                    currentEntryId = 10uL,
                    preResolvedNext = true,
                    version = 9uL,
                )
                val messenger = FakeBinaryMessenger()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    messenger.events.receive() as Player
                    val conn = runtime.connections.receive()
                    // Disconnected before Media3 lease ready -> DISCONNECTED.
                    assertEquals(
                        PlaybackProblem.DISCONNECTED,
                        messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "a", loadId = 3L)),
                    )

                    runtime.playbackGeneration = Any()
                    conn.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    // Valid queue commands dispatch cleanly.
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "a", loadId = 3L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.PREVIOUS, selectedId = "a", loadId = 3L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.TOGGLE_SHUFFLE, selectedId = "a", loadId = 3L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.CYCLE_REPEAT, selectedId = "a", loadId = 3L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.JUMP_TO_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 9L, entryId = 12L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.REMOVE_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 9L, entryId = 11L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.MOVE_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 9L, entryId = 12L, toIndex = 1L)))
                    assertNull(messenger.sendQueue(QueueCommand(QueueAction.CLEAR_QUEUE, selectedId = "a", loadId = 3L, queueVersion = 9L)))
                    assertEquals(
                        listOf("next", "previous", "toggleShuffle", "cycleRepeat", "jump:12", "remove:11", "move:12->1", "clear"),
                        runtime.queueActionLog,
                    )

                    // Fencing checks: wrong selection/load, wrong queueVersion, missing entryId, out-of-bounds toIndex, stray args.
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "b", loadId = 3L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "a", loadId = 4L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "a", loadId = 3L, entryId = 10L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.JUMP_TO_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 8L, entryId = 11L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.REMOVE_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 9L, entryId = 999L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.MOVE_ENTRY, selectedId = "a", loadId = 3L, queueVersion = 9L, entryId = 12L, toIndex = 3L)),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendQueue(QueueCommand(QueueAction.CLEAR_QUEUE, selectedId = "a", loadId = 3L, queueVersion = 8L)),
                    )
                    assertEquals(8, runtime.queueActionLog.size)

                    // Generation change mid-flight fences queued QueueCommand with DISCONNECTED.
                    gatedExecutor.pauseNext()
                    val stale = async {
                        messenger.sendQueue(QueueCommand(QueueAction.NEXT, selectedId = "a", loadId = 3L))
                    }
                    gatedExecutor.awaitPaused()
                    runtime.playbackGeneration = Any()
                    gatedExecutor.release()
                    assertEquals(PlaybackProblem.DISCONNECTED, stale.await())
                    assertEquals(8, runtime.queueActionLog.size)
                } finally {
                    gatedExecutor.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun fromQueueFavoriteAndMultiTrackQueueIdsStart() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val owner = FakeLifecycleOwner()
                owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
                val runtime = FakePlaybackRuntime(dispatcher)
                runtime.preview = listOf("a", "b")
                runtime.items["a"] = mediaItem("a", liked = false)
                runtime.items["b"] = mediaItem("b", liked = false)
                runtime.items["qOnly"] = mediaItem("qOnly", liked = false)
                runtime.items["secret"] = mediaItem("secret", liked = false)
                runtime.snapshot = snapshotOf(
                    currentItem = runtime.items.getValue("a"),
                    loadId = 5uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                runtime.queue = FfiQueueSnapshot(
                    entries = listOf(queueEntry(1uL, "a"), queueEntry(2uL, "qOnly")),
                    currentIndex = 0uL,
                    currentEntryId = 1uL,
                    preResolvedNext = true,
                    version = 1uL,
                )
                val messenger = FakeBinaryMessenger()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    messenger.events.receive() as Player
                    val conn = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    // fromQueue allows liking a queue entry outside preview/imports.
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.FAVORITE,
                                mediaId = "qOnly",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                fromQueue = true,
                            ),
                        ),
                    )
                    assertEquals(1, runtime.likeCalls.size)
                    assertEquals("qOnly", runtime.likeCalls.single().mediaId)
                    assertEquals(true, runtime.likeCalls.single().liked)

                    // Stale liked flag on fromQueue is rejected.
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.FAVORITE,
                                mediaId = "qOnly",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                fromQueue = true,
                            ),
                        ),
                    )
                    // Non-queue ID or fromQueue on START is rejected.
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.FAVORITE,
                                mediaId = "secret",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                fromQueue = true,
                            ),
                        ),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.START,
                                mediaId = "qOnly",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                fromQueue = true,
                            ),
                        ),
                    )

                    // Multi-track queueIds on START passes full validated queue + startIndex.
                    assertNull(
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.START,
                                mediaId = "b",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                queueIds = listOf("a", "b"),
                            ),
                        ),
                    )
                    assertEquals(
                        listOf(SetQueueCall(listOf("a", "b"), 1uL, "a", 5uL)),
                        runtime.setQueueCalls,
                    )

                    // Rejects smuggled unprojected ID, missing target ID, or queueIds on non-START.
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.START,
                                mediaId = "b",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                queueIds = listOf("b", "secret"),
                            ),
                        ),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.START,
                                mediaId = "b",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                queueIds = listOf("a"),
                            ),
                        ),
                    )
                    assertEquals(
                        PlaybackProblem.UNAVAILABLE,
                        messenger.sendCommand(
                            PlaybackCommand(
                                action = PlaybackAction.TOGGLE,
                                mediaId = "a",
                                selectedId = "a",
                                loadId = 5L,
                                playing = true,
                                liked = false,
                                queueIds = listOf("a", "b"),
                            ),
                        ),
                    )
                    assertEquals(1, runtime.setQueueCalls.size)
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun fetchLyricsMapsStatesAndFencesActiveTrack() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val owner = FakeLifecycleOwner()
                owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
                val runtime = FakePlaybackRuntime(dispatcher)
                runtime.snapshot = snapshotOf(
                    currentItem = mediaItem("a"),
                    loadId = 5uL,
                    state = FfiPlaybackState.PLAYING,
                    toggleWillPause = true,
                    seekable = true,
                )
                val messenger = FakeBinaryMessenger()
                val bridge = PlaybackBridge(runtime, this, owner.lifecycle, tick = { awaitCancellation() })
                bridge.attach(messenger)
                try {
                    messenger.invokeEventChannel("listen")
                    assertEquals(Connection(false), messenger.events.receive())
                    messenger.events.receive() as Player
                    val conn = runtime.connections.receive()
                    runtime.playbackGeneration = Any()
                    conn.connect()
                    assertEquals(Connection(true), messenger.events.receive())

                    // Blank mediaId returns UNAVAILABLE without calling host.
                    assertEquals(
                        LyricsResult(status = LyricsStatus.UNAVAILABLE),
                        messenger.fetchLyrics("   "),
                    )
                    assertTrue(runtime.lyricsCalls.isEmpty())

                    // Stale mediaId (not currently playing track) returns null without calling host.
                    assertNull(messenger.fetchLyrics("b"))
                    assertTrue(runtime.lyricsCalls.isEmpty())

                    // Synced + plain text response maps to TEXT.
                    runtime.fetchLyricsHandler = { _, _ ->
                        FfiLyrics(
                            pluginId = "p",
                            providerId = "prov",
                            trackName = "a",
                            artistName = "Artist",
                            albumName = null,
                            durationMs = 60_000uL,
                            instrumental = false,
                            plainLyrics = "Line one\nLine two",
                            syncedLyrics = "[00:01.00]Line one\n[00:05.00]Line two",
                            hasWordSync = false,
                        )
                    }
                    assertEquals(
                        LyricsResult(
                            status = LyricsStatus.TEXT,
                            plain = "Line one\nLine two",
                            synced = "[00:01.00]Line one\n[00:05.00]Line two",
                        ),
                        messenger.fetchLyrics("a"),
                    )
                    assertEquals(listOf("a" to null), runtime.lyricsCalls)

                    // Instrumental response maps to INSTRUMENTAL.
                    runtime.fetchLyricsHandler = { _, _ ->
                        FfiLyrics(
                            pluginId = "p",
                            providerId = "prov",
                            trackName = "a",
                            artistName = "Artist",
                            albumName = null,
                            durationMs = 60_000uL,
                            instrumental = true,
                            plainLyrics = "ignored",
                            syncedLyrics = null,
                            hasWordSync = null,
                        )
                    }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.INSTRUMENTAL),
                        messenger.fetchLyrics("a"),
                    )

                    // Blank plain + synced maps to UNAVAILABLE.
                    runtime.fetchLyricsHandler = { _, _ ->
                        FfiLyrics(
                            pluginId = "p",
                            providerId = "prov",
                            trackName = "a",
                            artistName = "Artist",
                            albumName = null,
                            durationMs = null,
                            instrumental = false,
                            plainLyrics = "   ",
                            syncedLyrics = "",
                            hasWordSync = null,
                        )
                    }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.UNAVAILABLE),
                        messenger.fetchLyrics("a"),
                    )

                    // FfiException.Offline -> OFFLINE.
                    runtime.fetchLyricsHandler = { _, _ -> throw FfiException.Offline("offline") }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.OFFLINE),
                        messenger.fetchLyrics("a"),
                    )

                    // FfiException.NoActiveProvider -> UNAVAILABLE.
                    runtime.fetchLyricsHandler = { _, _ -> throw FfiException.NoActiveProvider() }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.UNAVAILABLE),
                        messenger.fetchLyrics("a"),
                    )

                    // FfiException.UpstreamTimeout -> FAILED.
                    runtime.fetchLyricsHandler = { _, _ -> throw FfiException.UpstreamTimeout("timeout") }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.FAILED),
                        messenger.fetchLyrics("a"),
                    )

                    // IllegalStateException from host shutdown race maps to UNAVAILABLE while active.
                    runtime.fetchLyricsHandler = { _, _ -> throw IllegalStateException("closed") }
                    assertEquals(
                        LyricsResult(status = LyricsStatus.UNAVAILABLE),
                        messenger.fetchLyrics("a"),
                    )

                    // Track switching during in-flight host.fetchLyrics fences the stale reply to null.
                    runtime.fetchLyricsHandler = { _, _ ->
                        runtime.snapshot = snapshotOf(
                            currentItem = mediaItem("b"),
                            loadId = 6uL,
                            state = FfiPlaybackState.PLAYING,
                            toggleWillPause = true,
                            seekable = true,
                        )
                        FfiLyrics(
                            pluginId = "p",
                            providerId = "prov",
                            trackName = "a",
                            artistName = "Artist",
                            albumName = null,
                            durationMs = 60_000uL,
                            instrumental = false,
                            plainLyrics = "Stale",
                            syncedLyrics = "[00:01.00]Stale",
                            hasWordSync = false,
                        )
                    }
                    assertNull(messenger.fetchLyrics("a"))

                    // Detached / cancelled event stream returns FAILED (not null).
                    messenger.invokeEventChannel("cancel")
                    assertEquals(
                        LyricsResult(status = LyricsStatus.FAILED),
                        messenger.fetchLyrics("a"),
                    )
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    private class FakeLifecycleOwner : LifecycleOwner {
        val registry: LifecycleRegistry = LifecycleRegistry.createUnsafe(this)

        // LifecycleRegistry holds only a WeakReference to its owner. Keep this owner reachable
        // while tests hold only owner.lifecycle across coroutine suspension points.
        override val lifecycle: Lifecycle = object : Lifecycle() {
            override val currentState: State get() = registry.currentState
            override val currentStateFlow get() = registry.currentStateFlow
            override fun addObserver(observer: LifecycleObserver) = registry.addObserver(observer)
            override fun removeObserver(observer: LifecycleObserver) = registry.removeObserver(observer)
        }
    }

    private class FakeBinaryMessenger : BinaryMessenger {
        val handlers = linkedMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val events = Channel<PlaybackEvent>(Channel.UNLIMITED)

        override fun send(channel: String, message: ByteBuffer?) {
            send(channel, message, null)
        }

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(EVENTS_CHANNEL, channel)
            val buffer = requireNotNull(message)
            buffer.rewind()
            events.trySend(PlaybackPigeonMethodCodec.decodeEnvelope(buffer) as PlaybackEvent)
            callback?.reply(null)
        }

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }

        suspend fun sendCommand(command: PlaybackCommand): PlaybackProblem? {
            return call(SEND_CHANNEL, listOf(command)) as PlaybackProblem?
        }

        suspend fun history(revision: Long): MusicPage? =
            call("dev.flutter.pigeon.vehicoule.PlaybackApi.listeningPage",
                listOf(revision, 0L, 40L, ListeningView.HISTORY, "")) as MusicPage?

        suspend fun musicPage(revision: Long, offset: Long = 0, limit: Long = 4): MusicPage? =
            call("dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage", listOf(revision, offset, limit)) as MusicPage?

        suspend fun directoryPage(
            revision: Long,
            artists: Boolean = false,
            favoritesOnly: Boolean = false,
            offset: Long = 0,
            limit: Long = 20,
        ): DirectoryPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage",
            listOf(revision, artists, favoritesOnly, offset, limit),
        ) as DirectoryPage?

        suspend fun artistPage(
            revision: Long,
            bucket: String,
            favoritesOnly: Boolean = false,
            offset: Long = 0,
            limit: Long = 20,
        ): DirectoryPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.artistPage",
            listOf(revision, bucket, favoritesOnly, offset, limit),
        ) as DirectoryPage?

        suspend fun detailPage(
            revision: Long,
            parentId: String,
            offset: Long = 0,
            limit: Long = 40,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage",
            listOf(revision, parentId, offset, limit),
        ) as MusicPage?

        suspend fun discPage(
            revision: Long,
            parentId: String,
            disc: Long,
            offset: Long = 0,
            limit: Long = 40,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.discPage",
            listOf(revision, parentId, disc, offset, limit),
        ) as MusicPage?

        suspend fun shuffleDetail(
            revision: Long,
            parentId: String,
            excluded: String? = null,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.shuffleDetail",
            listOf(revision, parentId, excluded),
        ) as MusicPage?

        suspend fun shuffleDisc(
            revision: Long,
            parentId: String,
            disc: Long,
            excluded: String? = null,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.shuffleDisc",
            listOf(revision, parentId, disc, excluded),
        ) as MusicPage?

        suspend fun favoriteDestination(
            revision: Long,
            id: String,
            liked: Boolean,
        ): PlaybackProblem? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.favoriteDestination",
            listOf(revision, id, liked),
        ) as PlaybackProblem?

        suspend fun playlists(
            revision: Long,
            offset: Long = 0,
            limit: Long = 20,
        ): PlaylistDirectory? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.playlists",
            listOf(revision, offset, limit),
        ) as PlaylistDirectory?

        suspend fun playlistPage(
            revision: Long,
            id: String,
            offset: Long = 0,
            limit: Long = 40,
        ): PlaylistPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage",
            listOf(revision, id, offset, limit),
        ) as PlaylistPage?

        suspend fun playlistCandidates(
            revision: Long,
            offset: Long = 0,
            limit: Long = 50,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.playlistCandidates",
            listOf(revision, offset, limit),
        ) as MusicPage?

        suspend fun shufflePlaylist(
            revision: Long,
            id: String,
            excluded: String? = null,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.shufflePlaylist",
            listOf(revision, id, excluded),
        ) as MusicPage?

        suspend fun editPlaylist(
            revision: Long,
            edit: PlaylistEdit,
        ): PlaylistResult? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist",
            listOf(revision, edit),
        ) as PlaylistResult?

        suspend fun localFolders(
            revision: Long,
            offset: Long = 0,
            limit: Long = 20,
        ): FolderPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.localFolders",
            listOf(revision, offset, limit),
        ) as FolderPage?

        suspend fun localTracks(
            revision: Long,
            folderId: String? = null,
            offset: Long = 0,
            limit: Long = 40,
        ): MusicPage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.localTracks",
            listOf(revision, folderId, offset, limit),
        ) as MusicPage?

        suspend fun offlinePage(
            revision: Long,
            transfers: Boolean,
            offset: Long = 0,
            limit: Long = 20,
        ): OfflinePage? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.offlinePage",
            listOf(revision, transfers, offset, limit),
        ) as OfflinePage?

        suspend fun manageDownload(
            revision: Long,
            id: String,
            version: String,
            action: OfflineAction,
        ): PlaybackProblem? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.manageDownload",
            listOf(revision, id, version, action),
        ) as PlaybackProblem?

        suspend fun queueSnapshot(
            queueRevision: Long,
            libraryRevision: Long,
        ): QueueSnapshot? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.queueSnapshot",
            listOf(queueRevision, libraryRevision),
        ) as QueueSnapshot?

        suspend fun sendQueue(command: QueueCommand): PlaybackProblem? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.sendQueue",
            listOf(command),
        ) as PlaybackProblem?

        suspend fun fetchLyrics(mediaId: String): LyricsResult? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.fetchLyrics",
            listOf(mediaId),
        ) as LyricsResult?

        suspend fun appSettings(): AppSettingsResult? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.appSettings",
            emptyList(),
        ) as AppSettingsResult?

        suspend fun updateAppSettings(settings: AppSettings): AppSettingsResult? = call(
            "dev.flutter.pigeon.vehicoule.PlaybackApi.updateAppSettings",
            listOf(settings),
        ) as AppSettingsResult?

        suspend fun pluginState(): PluginStateResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.pluginState",
            emptyList(),
        ) as PluginStateResult

        suspend fun completeFirstRun(installAll: Boolean): PluginStateResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.completeFirstRun",
            listOf(installAll),
        ) as PluginStateResult

        suspend fun setCatalogSource(url: String?): PluginStateResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.setCatalogSource",
            listOf(url),
        ) as PluginStateResult

        suspend fun checkCatalogUpdates(): CatalogCheckResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.checkCatalogUpdates",
            emptyList(),
        ) as CatalogCheckResult

        suspend fun installPlugin(pluginId: String): PluginActionResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.installPlugin",
            listOf(pluginId),
        ) as PluginActionResult

        suspend fun updatePlugin(pluginId: String): PluginActionResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.updatePlugin",
            listOf(pluginId),
        ) as PluginActionResult

        suspend fun dismissPluginUpdate(pluginId: String): PluginStateResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.dismissPluginUpdate",
            listOf(pluginId),
        ) as PluginStateResult

        suspend fun setPluginEnabled(pluginId: String, enabled: Boolean): PluginActionResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.setPluginEnabled",
            listOf(pluginId, enabled),
        ) as PluginActionResult

        suspend fun uninstallPlugin(pluginId: String): PluginStateResult = call(
            "dev.flutter.pigeon.vehicoule.PluginApi.uninstallPlugin",
            listOf(pluginId),
        ) as PluginStateResult

        private suspend fun call(channel: String, args: List<Any?>): Any? {
            val handler = requireNotNull(handlers[channel]) { "No handler for $channel" }
            val encoded = requireNotNull(PlaybackApi.codec.encodeMessage(args))
            encoded.rewind()
            val reply = CompletableDeferred<ByteBuffer?>()
            handler.onMessage(encoded) { response -> reply.complete(response) }
            val response = requireNotNull(reply.await())
            response.rewind()
            @Suppress("UNCHECKED_CAST")
            val wrapped = PlaybackApi.codec.decodeMessage(response) as List<Any?>
            assertEquals(1, wrapped.size)
            return wrapped[0]
        }

        fun invokeEventChannel(method: String) {
            val handler = requireNotNull(handlers[EVENTS_CHANNEL]) { "No handler for $EVENTS_CHANNEL" }
            val encoded = PlaybackPigeonMethodCodec.encodeMethodCall(MethodCall(method, null))
            encoded.rewind()
            var replyBytes: ByteBuffer? = null
            var replied = false
            handler.onMessage(encoded) { response ->
                replyBytes = response
                replied = true
            }
            assertTrue(replied)
            val response = requireNotNull(replyBytes)
            response.rewind()
            assertNull(PlaybackPigeonMethodCodec.decodeEnvelope(response))
        }
    }

    private data class SetQueueCall(
        val mediaIds: List<String>,
        val startIndex: ULong,
        val expectedMediaId: String?,
        val expectedLoadId: ULong?,
    )

    private data class ToggleCall(
        val expectedMediaId: String,
        val expectedLoadId: ULong?,
        val expectedWillPause: Boolean,
    )

    private data class SeekCall(
        val expectedMediaId: String,
        val expectedLoadId: ULong?,
        val positionMs: ULong,
    )

    private data class LikeCall(
        val mediaId: String,
        val liked: Boolean,
        val nowMs: Long,
    )

    private class BlockingGate {
        val entered = CompletableDeferred<Unit>()
        private val released = CountDownLatch(1)

        fun block() {
            entered.complete(Unit)
            check(released.await(3, TimeUnit.SECONDS)) { "Executor gate was not released" }
        }

        fun release() = released.countDown()
    }

    private class CountingDispatcher(private val delegate: CoroutineDispatcher) : CoroutineDispatcher() {
        @Volatile var dispatches: Int = 0
            private set

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            dispatches++
            delegate.dispatch(context, block)
        }
    }

    private class GatedDispatcher(private val delegate: CoroutineDispatcher) : CoroutineDispatcher() {
        private var pausePending = false
        private var paused: CompletableDeferred<Unit>? = null
        private val held = ArrayDeque<Pair<CoroutineContext, Runnable>>()

        fun pauseNext() {
            pausePending = true
            paused = CompletableDeferred()
        }

        suspend fun awaitPaused() {
            paused?.await()
        }

        fun release() {
            pausePending = false
            paused?.complete(Unit)
            while (held.isNotEmpty()) releaseNext()
        }

        fun releaseNext() {
            val (context, block) = held.removeFirst()
            delegate.dispatch(context, block)
        }

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (pausePending) {
                pausePending = false
                held.addLast(context to block)
                paused?.complete(Unit)
            } else {
                delegate.dispatch(context, block)
            }
        }
    }

    private class ConnectionAttempt(
        private val onConnected: () -> Unit,
        private val onDisconnected: () -> Unit,
    ) {
        val cancelled = CompletableDeferred<Unit>()
        val finished = CompletableDeferred<Unit>()
        private val allowDisconnect = CompletableDeferred<Unit>()
        var delayDisconnect: Boolean = false

        fun connect() = onConnected()
        fun disconnect() = onDisconnected()
        fun releaseDisconnect() {
            allowDisconnect.complete(Unit)
        }

        suspend fun run() {
            try {
                awaitCancellation()
            } finally {
                cancelled.complete(Unit)
                if (delayDisconnect) {
                    withContext(NonCancellable) { allowDisconnect.await() }
                }
                onDisconnected()
                finished.complete(Unit)
            }
        }
    }

    private class FakePlaybackRuntime(
        dispatcher: CoroutineDispatcher,
        override val executor: CoroutineDispatcher = dispatcher,
        override val io: CoroutineDispatcher = dispatcher,
    ) : PlaybackRuntime {
        override val changes = PlaybackChanges()
        @Volatile var heardIds = emptySet<String>()
        @Volatile var imported = emptyList<String>()
        private val importReadCount = AtomicInteger(0)
        val importReads: Int get() = importReadCount.get()
        override fun imports(): List<String> {
            importReadCount.incrementAndGet()
            return imported
        }
        @Volatile override var preview: List<String> = listOf("a", "b")
        @Volatile override var playbackGeneration: Any? = null

        val connections = Channel<ConnectionAttempt>(Channel.UNLIMITED)
        val itemReads: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val items: MutableMap<String, FfiMediaItem> = ConcurrentHashMap(
            mapOf(
                "a" to mediaItem("a"),
                "b" to mediaItem("b"),
            ),
        )
        @Volatile var snapshot: FfiPlayerSnapshot = snapshotOf()
        @Volatile var playhead: FfiPlayheadSnapshot = FfiPlayheadSnapshot(0uL, 0uL, 0uL, 0uL, false, 0)

        @Volatile var readMusic: (UInt, UInt) -> FfiMusicPage = { _, _ -> error("Unexpected library read") }
        @Volatile var readDirectory: (Boolean, Boolean, UInt, UInt) -> List<FfiMediaItem> = { _, _, _, _ -> emptyList() }
        @Volatile var readArtistIndex: (Boolean) -> List<String> = { emptyList() }
        @Volatile var readArtistPage: (String, Boolean, UInt, UInt) -> List<FfiMediaItem> = { _, _, _, _ -> emptyList() }
        @Volatile var readDetail: (String, UInt, UInt) -> List<FfiMediaItem> = { _, _, _ -> emptyList() }
        @Volatile var readDiscs: (String) -> List<UInt> = { emptyList() }
        @Volatile var readDiscPage: (String, UInt, UInt, UInt) -> List<FfiMediaItem> = { _, _, _, _ -> emptyList() }
        @Volatile var readShuffleDetail: (String, String?) -> FfiMediaItem? = { _, _ -> null }
        @Volatile var readShuffleDisc: (String, UInt, String?) -> FfiMediaItem? = { _, _, _ -> null }
        val destinations: MutableMap<String, FfiMediaItem> = ConcurrentHashMap()
        @Volatile var readDestination: (String) -> FfiMediaItem? = { id -> destinations[id] }
        val memberships = mutableSetOf<Pair<String, String>>()
        @Volatile var memberCheck: (String, String) -> Boolean = { parentId, trackId -> (parentId to trackId) in memberships }
        @Volatile var readPlaylists: (UInt, UInt) -> List<FfiMusicPlaylist> = { _, _ -> emptyList() }
        @Volatile var readPlaylistPage: (String, UInt, UInt) -> FfiMusicPlaylistPage? = { _, _, _ -> null }
        @Volatile var readPlaylistCandidates: (UInt, UInt) -> List<FfiMediaItem> = { _, _ -> emptyList() }
        val playlistMemberships = mutableSetOf<Pair<String, String>>()
        @Volatile var playlistMemberCheck: (String, String) -> Boolean = { id, trackId -> (id to trackId) in playlistMemberships }
        @Volatile var readShufflePlaylist: (String, String?) -> FfiMediaItem? = { _, _ -> null }
        @Volatile var editPlaylistHandler: (FfiPlaylistEdit) -> FfiPlaylistResult = { FfiPlaylistResult(false, it.id) }
        @Volatile var readLocalFolders: (UInt, UInt) -> List<FfiLocalFolder> = { _, _ -> emptyList() }
        val localFoldersById: MutableMap<String, FfiLocalFolder> = ConcurrentHashMap()
        @Volatile var readLocalFolder: (String) -> FfiLocalFolder? = { id -> localFoldersById[id] }
        @Volatile var readLocalTracks: (String?, UInt, UInt) -> List<FfiMediaItem> = { _, _, _ -> emptyList() }
        val localTrackMemberships = mutableSetOf<Pair<String?, String>>()
        @Volatile var localTrackMemberCheck: (String?, String) -> Boolean = { folderId, trackId -> (folderId to trackId) in localTrackMemberships }
        @Volatile var readOfflinePage: (Boolean, UInt, UInt) -> List<FfiOfflineEntry> = { _, _, _ -> emptyList() }
        val offlineMemberships = mutableSetOf<Pair<String, String>>()
        @Volatile var offlineMemberCheck: (String, String) -> Boolean = { id, mediaId -> (id to mediaId) in offlineMemberships }
        @Volatile var manageDownloadHandler: (String, String, FfiOfflineAction) -> Boolean = { _, _, _ -> true }
        @Volatile var playerSnapshotHook: (() -> FfiPlayerSnapshot)? = null
        var setQueueHandler: (List<String>, ULong, String?, ULong?) -> Boolean = { _, _, _, _ -> true }
        var toggleHandler: (String, ULong?, Boolean) -> Boolean = { _, _, _ -> true }
        var seekHandler: (String, ULong?, ULong) -> Boolean = { _, _, _ -> true }
        var setLikedHandler: (String, Boolean, Long) -> Unit = { id, liked, _ ->
            items[id]?.let { items[id] = it.copy(liked = liked) }
        }

        val setQueueCalls = mutableListOf<SetQueueCall>()
        val toggleCalls = mutableListOf<ToggleCall>()
        val seekCalls = mutableListOf<SeekCall>()
        val likeCalls = mutableListOf<LikeCall>()
        val queueActionLog = mutableListOf<String>()
        val lyricsCalls: MutableList<Pair<String, String?>> = Collections.synchronizedList(mutableListOf())
        @Volatile var fetchLyricsHandler: (String, String?) -> FfiLyrics = { _, _ ->
            throw FfiException.NoActiveProvider()
        }
        @Volatile var appSettingsHandler: () -> FfiAppSettings = {
            FfiAppSettings(FfiAppTheme.SYSTEM, FfiAppLanguage.SYSTEM)
        }
        @Volatile var setAppSettingsHandler: (FfiAppSettings) -> FfiAppSettings = { it }
        @Volatile var pluginStateHandler: () -> FfiPluginCatalogState = {
            FfiPluginCatalogState(
                firstRunComplete = true,
                catalogUrl = null,
                defaultCatalogUrl = "https://plugins.vehicoule.org/catalog/index.json",
                plugins = emptyList(),
                pendingUpdateCount = 0u,
            )
        }
        @Volatile var completeFirstRunHandler: (Boolean) -> FfiPluginCatalogState = { pluginStateHandler() }
        @Volatile var setCatalogSourceHandler: (String?) -> FfiPluginCatalogState = { pluginStateHandler() }
        @Volatile var checkCatalogUpdatesHandler: () -> FfiCatalogCheckResult = {
            FfiCatalogCheckResult(emptyList(), pluginStateHandler())
        }
        @Volatile var installCatalogPluginHandler: (String) -> FfiPluginActionResult = {
            error("Unexpected installCatalogPlugin($it)")
        }
        @Volatile var updatePluginHandler: (String) -> FfiPluginActionResult = {
            error("Unexpected updatePlugin($it)")
        }
        @Volatile var dismissPluginUpdateHandler: (String) -> FfiPluginCatalogState = { pluginStateHandler() }
        @Volatile var setPluginEnabledHandler: (String, Boolean) -> FfiPluginActionResult = { id, _ ->
            error("Unexpected setPluginEnabled($id)")
        }
        @Volatile var uninstallPluginHandler: (String) -> FfiPluginCatalogState = { pluginStateHandler() }
        @Volatile var queue: FfiQueueSnapshot = FfiQueueSnapshot(emptyList(), null, null, false, 0uL)

        override val host: VehicouleHostInterface = object : VehicouleHostInterface by unsupportedHostProxy() {
            override fun heardTrack(id: String) = id in heardIds
            override fun musicHistory(offset: UInt, limit: UInt) =
                listOf(42L, 41L).map { FfiListeningEntry(items.getValue("saved"), it, 123L, 1L, null) }
            override fun musicPage(offset: UInt, limit: UInt) = readMusic(offset, limit)
            override fun musicDirectory(artists: Boolean, favoritesOnly: Boolean, offset: UInt, limit: UInt) =
                readDirectory(artists, favoritesOnly, offset, limit)
            override fun musicArtistIndex(favoritesOnly: Boolean) = readArtistIndex(favoritesOnly)
            override fun musicArtistPage(bucket: String, favoritesOnly: Boolean, offset: UInt, limit: UInt) =
                readArtistPage(bucket, favoritesOnly, offset, limit)
            override fun musicDetail(parentId: String, offset: UInt, limit: UInt) =
                readDetail(parentId, offset, limit)
            override fun musicDiscs(parentId: String) = readDiscs(parentId)
            override fun musicDiscPage(parentId: String, disc: UInt, offset: UInt, limit: UInt) =
                readDiscPage(parentId, disc, offset, limit)
            override fun shuffleDetail(parentId: String, excluded: String?) =
                readShuffleDetail(parentId, excluded)
            override fun shuffleDisc(parentId: String, disc: UInt, excluded: String?) =
                readShuffleDisc(parentId, disc, excluded)
            override fun musicDestination(id: String) = readDestination(id)
            override fun musicMember(parentId: String, trackId: String) = memberCheck(parentId, trackId)
            override fun musicPlaylists(offset: UInt, limit: UInt) = readPlaylists(offset, limit)
            override fun musicPlaylistPage(id: String, offset: UInt, limit: UInt) =
                readPlaylistPage(id, offset, limit)
            override fun musicPlaylistCandidates(offset: UInt, limit: UInt) =
                readPlaylistCandidates(offset, limit)
            override fun musicPlaylistMember(id: String, trackId: String) =
                playlistMemberCheck(id, trackId)
            override fun shufflePlaylist(id: String, excluded: String?) =
                readShufflePlaylist(id, excluded)
            override fun editMusicPlaylist(edit: FfiPlaylistEdit) = editPlaylistHandler(edit)
            override fun localFolders(offset: UInt, limit: UInt) = readLocalFolders(offset, limit)
            override fun localFolder(id: String) = readLocalFolder(id)
            override fun localTracks(folderId: String?, offset: UInt, limit: UInt) =
                readLocalTracks(folderId, offset, limit)
            override fun localTrackMember(folderId: String?, mediaId: String) =
                localTrackMemberCheck(folderId, mediaId)
            override fun offlinePage(transfers: Boolean, offset: UInt, limit: UInt) =
                readOfflinePage(transfers, offset, limit)
            override fun offlineMember(id: String, mediaId: String) =
                offlineMemberCheck(id, mediaId)
            override fun manageDownload(id: String, version: String, action: FfiOfflineAction) =
                manageDownloadHandler(id, version, action)

            override fun playerSnapshot(): FfiPlayerSnapshot =
                playerSnapshotHook?.invoke() ?: snapshot

            override fun queueSnapshot(): FfiQueueSnapshot = queue

            override fun playheadSnapshot(): FfiPlayheadSnapshot = playhead

            override fun getMediaItem(mediaId: String): FfiMediaItem? {
                itemReads += mediaId
                return items[mediaId]
            }

            override fun playbackSetQueueForSelection(
                mediaIds: List<String>,
                startIndex: ULong,
                expectedMediaId: String?,
                expectedLoadId: ULong?,
            ): Boolean {
                setQueueCalls += SetQueueCall(mediaIds, startIndex, expectedMediaId, expectedLoadId)
                return setQueueHandler(mediaIds, startIndex, expectedMediaId, expectedLoadId)
            }

            override fun playbackTogglePlayPauseForSelection(
                expectedMediaId: String,
                expectedLoadId: ULong?,
                expectedWillPause: Boolean,
            ): Boolean {
                toggleCalls += ToggleCall(expectedMediaId, expectedLoadId, expectedWillPause)
                return toggleHandler(expectedMediaId, expectedLoadId, expectedWillPause)
            }

            override fun playbackSeekForSelection(
                expectedMediaId: String,
                expectedLoadId: ULong?,
                positionMs: ULong,
            ): Boolean {
                seekCalls += SeekCall(expectedMediaId, expectedLoadId, positionMs)
                return seekHandler(expectedMediaId, expectedLoadId, positionMs)
            }

            override fun playbackNext() {
                queueActionLog += "next"
            }

            override fun playbackPrevious() {
                queueActionLog += "previous"
            }

            override fun playbackToggleShuffle() {
                queueActionLog += "toggleShuffle"
            }

            override fun playbackCycleRepeat(): FfiRepeatMode {
                queueActionLog += "cycleRepeat"
                return FfiRepeatMode.ALL
            }

            override fun playbackJumpToEntry(entryId: ULong) {
                queueActionLog += "jump:$entryId"
            }

            override fun playbackRemoveEntry(entryId: ULong) {
                queueActionLog += "remove:$entryId"
            }

            override fun playbackMoveEntry(entryId: ULong, to: ULong) {
                queueActionLog += "move:$entryId->$to"
            }

            override fun playbackClearQueue() {
                queueActionLog += "clear"
            }

            override fun setLiked(mediaId: String, liked: Boolean, nowMs: Long) {
                likeCalls += LikeCall(mediaId, liked, nowMs)
                setLikedHandler(mediaId, liked, nowMs)
            }

            override fun fetchLyrics(mediaId: String, pluginId: String?): FfiLyrics {
                lyricsCalls += mediaId to pluginId
                return fetchLyricsHandler(mediaId, pluginId)
            }

            override fun appSettings(): FfiAppSettings = appSettingsHandler()

            override fun setAppSettings(settings: FfiAppSettings): FfiAppSettings =
                setAppSettingsHandler(settings)

            override fun pluginCatalogState(): FfiPluginCatalogState = pluginStateHandler()

            override fun completeFirstRun(installAll: Boolean): FfiPluginCatalogState =
                completeFirstRunHandler(installAll)

            override fun setCatalogSource(url: String?): FfiPluginCatalogState =
                setCatalogSourceHandler(url)

            override fun checkCatalogUpdates(): FfiCatalogCheckResult =
                checkCatalogUpdatesHandler()

            override fun installCatalogPlugin(pluginId: String): FfiPluginActionResult =
                installCatalogPluginHandler(pluginId)

            override fun updatePlugin(pluginId: String): FfiPluginActionResult =
                updatePluginHandler(pluginId)

            override fun dismissPluginUpdate(pluginId: String): FfiPluginCatalogState =
                dismissPluginUpdateHandler(pluginId)

            override fun setPluginEnabled(pluginId: String, enabled: Boolean): FfiPluginActionResult =
                setPluginEnabledHandler(pluginId, enabled)

            override fun uninstallPlugin(pluginId: String): FfiPluginCatalogState =
                uninstallPluginHandler(pluginId)
        }

        override suspend fun maintainConnection(
            onConnected: () -> Unit,
            onDisconnected: () -> Unit,
        ) {
            val attempt = ConnectionAttempt(onConnected, onDisconnected)
            connections.send(attempt)
            attempt.run()
        }
    }

    private companion object {
        const val SEND_CHANNEL = "dev.flutter.pigeon.vehicoule.PlaybackApi.send"
        const val EVENTS_CHANNEL = "dev.flutter.pigeon.vehicoule.PlaybackEvents.playbackEvents"

        fun unsupportedHostProxy(): VehicouleHostInterface = Proxy.newProxyInstance(
            VehicouleHostInterface::class.java.classLoader,
            arrayOf(VehicouleHostInterface::class.java),
        ) { _, method, _ ->
            throw UnsupportedOperationException("Unexpected VehicouleHostInterface.${method.name}")
        } as VehicouleHostInterface

        fun queueEntry(entryId: ULong, mediaId: String) = FfiQueueEntry(
            entryId = entryId,
            mediaId = mediaId,
            title = mediaId,
            artists = listOf("Artist"),
            album = null,
            durationMs = 60_000uL,
            artworkUrl = null,
        )

        fun mediaItem(id: String, liked: Boolean = false, durationMs: ULong? = 60_000uL) = FfiMediaItem(
            id = id,
            universe = FfiUniverse.MUSIC,
            kind = FfiMediaKind.TRACK,
            title = id,
            subtitle = null,
            artists = listOf("Artist"),
            album = null,
            albumId = null,
            trackNumber = null,
            discNumber = null,
            durationMs = durationMs,
            isrc = null,
            artworkUrl = null,
            artworkPluginId = null,
            explicit = false,
            liked = liked,
            likedAtMs = null,
            createdAtMs = 1L,
            updatedAtMs = 1L,
        )

        fun destinationItem(
            id: String,
            artist: Boolean = false,
            title: String = id,
            artists: List<String> = if (artist) emptyList() else listOf("Artist"),
            subtitle: String? = null,
            liked: Boolean = false,
        ) = mediaItem(id, liked = liked, durationMs = null).copy(
            kind = if (artist) FfiMediaKind.ARTIST else FfiMediaKind.ALBUM,
            title = title,
            subtitle = subtitle,
            artists = artists,
        )

        fun snapshotOf(
            currentItem: FfiMediaItem? = null,
            loadId: ULong? = null,
            state: FfiPlaybackState = FfiPlaybackState.IDLE,
            toggleWillPause: Boolean = false,
            seekable: Boolean = false,
            lastError: FfiPlayerError? = null,
            version: ULong = 1uL,
        ) = FfiPlayerSnapshot(
            currentItem = currentItem,
            loadId = loadId,
            state = state,
            toggleWillPause = toggleWillPause,
            seekable = seekable,
            repeatMode = FfiRepeatMode.OFF,
            shuffle = false,
            volume = 1.0f,
            accent = FfiAccentSeed(0u, 0u, 0u, true),
            lastError = lastError,
            version = version,
        )
    }
}
