package org.vehicoule.desktop

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.WindowPlacement
import androidx.compose.ui.window.rememberWindowState
import dev.nucleusframework.application.LocalNucleusWindow
import dev.nucleusframework.application.Window
import dev.nucleusframework.application.nucleusApplication
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.io.path.Path
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.jetbrains.skia.Image
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.shell.ShellAction
import org.vehicoule.shared.shell.VehicouleShell
import org.vehicoule.shared.shell.VehicouleStartup
import org.vehicoule.shared.theme.VehicouleAppearance
import org.vehicoule.shared.theme.VehicouleTheme

fun main(args: Array<String>) {
    val paths = DesktopPaths.forPlatform()
    val session = DesktopSession(paths)
    val actions = Channel<ShellAction>(Channel.BUFFERED)
    try {
        nucleusApplication(args) {
            val windowState = rememberWindowState(size = DpSize(1280.dp, 820.dp))
            val scope = rememberCoroutineScope()
            var attempt by remember { mutableIntStateOf(0) }
            var closing by remember { mutableStateOf(false) }
            var previousPlacement by remember { mutableStateOf(WindowPlacement.Floating) }
            val flow = remember { actions.receiveAsFlow() }
            val state by
                produceState<Connection>(Connection.Opening, attempt) {
                    value = Connection.Opening
                    try {
                        value =
                            withContext(Dispatchers.IO + NonCancellable) {
                                Connection.Ready(session.open(), paths.readAppearance())
                            }
                    } catch (failure: CancellationException) {
                        throw failure
                    } catch (failure: Exception) {
                        System.err.println("Could not open Vehicoule: ${failure.message}")
                        value = Connection.Failed
                    } catch (failure: LinkageError) {
                        System.err.println(
                            "Could not load the native playback host: ${failure.message}"
                        )
                        value = Connection.Failed
                    }
                }
            Window(
                title = "Vehicoule",
                state = windowState,
                onCloseRequest = {
                    if (!closing) {
                        closing = true
                        scope.launch {
                            try {
                                withContext(Dispatchers.IO) { session.close() }
                            } catch (failure: CancellationException) {
                                throw failure
                            } catch (failure: Exception) {
                                System.err.println(
                                    "Could not close the playback session: ${failure.message}"
                                )
                            } finally {
                                exitApplication()
                            }
                        }
                    }
                },
                onPreviewKeyEvent = { event ->
                    handleShortcut(event, session.playback, actions) {
                        if (windowState.placement == WindowPlacement.Fullscreen) {
                            windowState.placement = previousPlacement
                        } else {
                            previousPlacement = windowState.placement
                            windowState.placement = WindowPlacement.Fullscreen
                        }
                    }
                },
                onKeyEvent = { event ->
                    val playback = session.playback
                    if (
                        event.type == KeyEventType.KeyDown &&
                            event.key == Key.Spacebar &&
                            playback != null
                    ) {
                        playback.dispatch(PlayerIntent.TogglePlayback)
                        true
                    } else {
                        false
                    }
                },
            ) {
                val nucleusWindow = LocalNucleusWindow.current
                LaunchedEffect(nucleusWindow) {
                    nucleusWindow.setMinimumSize(DpSize(420.dp, 480.dp))
                }
                when (val current = state) {
                    Connection.Opening ->
                        VehicouleTheme { VehicouleStartup(failed = false, onRetry = {}) }
                    Connection.Failed ->
                        VehicouleTheme { VehicouleStartup(failed = true, onRetry = { attempt++ }) }
                    is Connection.Ready -> {
                        var appearance by remember(current) { mutableStateOf(current.appearance) }
                        VehicouleTheme(appearance) {
                            VehicouleShell(
                                current.playback,
                                appearance,
                                onAppearance = { selection ->
                                    appearance = selection
                                    paths.writeAppearance(selection)
                                },
                                actions = flow,
                            )
                        }
                    }
                }
            }
        }
    } finally {
        session.close()
        actions.close()
    }
}

private fun handleShortcut(
    event: KeyEvent,
    playback: FfiPlaybackUi?,
    actions: Channel<ShellAction>,
    toggleFullscreen: () -> Unit,
): Boolean {
    if (event.type != KeyEventType.KeyDown) return false
    if (
        event.key == Key.F11 || (event.isCtrlPressed && event.isMetaPressed && event.key == Key.F)
    ) {
        toggleFullscreen()
        return true
    }
    val action =
        when {
            event.key == Key.Escape -> ShellAction.Back
            (event.isMetaPressed || event.isCtrlPressed) && event.key == Key.F ->
                ShellAction.Explore
            (event.isMetaPressed || event.isCtrlPressed) && event.key == Key.Comma ->
                ShellAction.Settings
            (event.isMetaPressed || event.isCtrlPressed) && event.key == Key.I ->
                ShellAction.TrackInformation
            else -> null
        }
    if (action != null && playback != null) return actions.trySend(action).isSuccess
    if (playback == null || !event.isCtrlPressed && !event.isMetaPressed) return false
    val intent =
        when (event.key) {
            Key.DirectionLeft -> PlayerIntent.Previous
            Key.DirectionRight -> PlayerIntent.Next
            else -> return false
        }
    playback.dispatch(intent)
    return true
}

private sealed interface Connection {
    data object Opening : Connection

    data object Failed : Connection

    data class Ready(val playback: FfiPlaybackUi, val appearance: VehicouleAppearance) : Connection
}

private class DesktopSession(private val paths: DesktopPaths) : AutoCloseable {
    private var closed = false
    @Volatile private var current: DesktopPlayback? = null
    val playback: FfiPlaybackUi?
        get() = current?.playback

    @Synchronized
    fun open(): FfiPlaybackUi {
        check(!closed) { "Desktop session is closed" }
        val opened = current ?: DesktopPlayback.open(paths).also { current = it }
        return opened.playback
    }

    @Synchronized
    override fun close() {
        closed = true
        val closing = current
        current = null
        closing?.close()
    }
}

private class DesktopPlayback(
    private val host: VehicouleHost,
    val playback: FfiPlaybackUi,
    private val commands: ExecutorService,
) : AutoCloseable {
    override fun close() {
        try {
            playback.close()
            // Fence transport before committing the last checkpoint. Artwork and lyrics may still
            // hold FFI references.
            commands.submit { host.playbackSuspend() }.get()
        } finally {
            commands.shutdown()
            host.close()
        }
    }

    companion object {
        fun open(paths: DesktopPaths): DesktopPlayback {
            val host = VehicouleHost.openDesktop(paths.data.toString(), paths.cache.toString())
            val commands = Executors.newSingleThreadExecutor { runnable ->
                Thread(runnable, "vehicoule-desktop-transport").apply { isDaemon = true }
            }
            try {
                return DesktopPlayback(
                    host,
                    FfiPlaybackUi(
                        host,
                        { filename ->
                            Image.makeFromEncoded(Files.readAllBytes(Path(filename))).use {
                                it.toComposeImageBitmap()
                            }
                        },
                        commandDispatcher = commands.asCoroutineDispatcher(),
                    ),
                    commands,
                )
            } catch (failure: Throwable) {
                commands.shutdown()
                host.close()
                throw failure
            }
        }
    }
}

private data class DesktopPaths(val data: Path, val cache: Path) {
    private val appearanceFile = data.resolve("appearance")

    fun readAppearance(): VehicouleAppearance =
        runCatching { Files.readString(appearanceFile).trim() }
            .getOrNull()
            ?.let { name -> VehicouleAppearance.entries.firstOrNull { it.name == name } }
            ?: VehicouleAppearance.System

    fun writeAppearance(appearance: VehicouleAppearance) {
        runCatching { Files.writeString(appearanceFile, appearance.name) }
            .onFailure { System.err.println("Could not save appearance: ${it.message}") }
    }

    companion object {
        fun forPlatform(): DesktopPaths {
            val home = Path(System.getProperty("user.home"))
            return when {
                System.getProperty("os.name").startsWith("Mac") ->
                    DesktopPaths(
                        home.resolve("Library/Application Support/Vehicoule"),
                        home.resolve("Library/Caches/Vehicoule"),
                    )
                System.getProperty("os.name").startsWith("Windows") -> {
                    val root =
                        System.getenv("LOCALAPPDATA")?.let { Path(it) }
                            ?: home.resolve("AppData/Local")
                    DesktopPaths(root.resolve("Vehicoule"), root.resolve("Vehicoule/cache"))
                }
                else ->
                    DesktopPaths(
                        (System.getenv("XDG_DATA_HOME")?.takeIf(String::isNotBlank)?.let {
                                Path(it)
                            } ?: home.resolve(".local/share"))
                            .resolve("vehicoule"),
                        (System.getenv("XDG_CACHE_HOME")?.takeIf(String::isNotBlank)?.let {
                                Path(it)
                            } ?: home.resolve(".cache"))
                            .resolve("vehicoule"),
                    )
            }
        }
    }
}
