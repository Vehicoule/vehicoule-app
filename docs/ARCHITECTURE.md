# Architecture

## Flutter transition

Flutter’s `ExploreCatalogSource` is a UI preview seam. Debug builds and the profile benchmark (`VEHICOULE_LOCAL_EXPLORE=true`) use a deterministic local catalog. Release and standard profile builds use an empty catalog until Rust supplies provider data.

Rust owns the library, plugins, network, downloads, artwork cache and playback state. Flutter renders scoped snapshots, sends intents and owns transient interaction state. Android keeps Media3 and its service. Desktop keeps the Rust libmpv host. Preserve the [security boundaries](PLAN.md#4-security-invariants) across every bridge.

Start with Android and a desktop launch check. Share feature logic and theme roles. Let compact and expanded shells choose their own navigation and input. Design desktop after mobile Shell, Player and Home, then deliver new features across both.

The Compose clients in `apps/android`, `apps/desktop` and `apps/shared` remain buildable references until replacements pass equivalent checks. Both Android clients depend on the Compose-free `apps/android/playback` module. Its application owns the UniFFI host and serializes commands with Media3 attachment. The service keeps playback alive when the activity stops. Flutter uses [Pigeon](../apps/flutter/pigeons/playback.dart) for typed commands and events. A started activity collects snapshots and samples position only during playback or on paused updates. The progress ring resets on load changes and ignores mismatched samples.

A standalone macOS experiment with `flutter_rust_bridge` 2.13.0 delivered a Player notification after a repeat command and restored a paused 4000 ms seek after reopening. Cancelling an idle Dart subscription timed out until Rust detached the observer. On Android a direct binding would need access to that same Kotlin-owned host and its single observer, or a redesign of Media3 attachment and background lifetime. Keep UniFFI on Android for this slice. No Rust pointers, file paths or playback tokens cross into Dart.


## Playback and snapshots

A load ID ties a backend confirmation, transport event and playhead sample to one item. Reject delayed events after a skip or stop. Keep the playhead independent of Home, Library, Player and Queue updates. Read mutable library fields such as likes from SQLite or a current snapshot. [Playback coordinator](../crates/vehicoule-core/src/playback/coordinator.rs) · [Snapshot hub](../crates/vehicoule-core/src/snapshots.rs)

Transport calls generally acknowledge admission to the playback actor. `playback_cycle_repeat` computes the next mode in FIFO order and returns after publishing it. The Player snapshot exposes `seekable` to Flutter. For selection-scoped seeks, Rust rechecks the same rule and the displayed track and load when dequeuing the command. An accepted target guides persistence and error recovery until the next backend report. During playback the UI samples at 4 Hz. While paused, `PausedPlayhead` signals a confirmed backend sample for the current load, without changing the Player version. Read `playhead_snapshot` for the actual position. A suspended selection with no backend uses the Player snapshot's resume position.

Send saved media IDs to the queue. The desktop and UniFFI hosts read current metadata from SQLite before admission. Replacements use a single read transaction, preserve duplicates and fail as a whole if an ID is missing. Use queue entry IDs for moves, jumps and removals.

The SQLite session checkpoint keeps queue entry identities, effective and original order, repeat and shuffle, and the selected entry's playhead. Hosts return with the saved selection published in the paused state. Play resolves a fresh source using the current platform player and active providers. A deleted selection is cleared and the remaining queue is preserved. A watch channel coalesces pending checkpoints before the playback writer commits them. Position-only updates match the saved queue. Host shutdown and transport suspension wait for the pending writes.

Each UniFFI `VehicouleHost` supports one active [snapshot observer](../crates/vehicoule-ffi/src/bridge.rs). Attaching another replaces it. [FfiPlaybackUi](../apps/shared/src/hostMain/kotlin/org/vehicoule/shared/player/FfiPlaybackUi.kt) consumes Player, Queue, Library and PausedPlayhead notifications. It ignores Home. Route additional scopes through the same owner when needed. A second screen attaching its own observer would silence player notifications. The Rust `DesktopHost::snapshots()` API supports independent subscriptions.

`VehicouleHost::set_liked` commits the change in SQLite and publishes an updated Library preview for the displayed universe. Deletion, backup import and metadata changes to liked items also republish the displayed Library. A pending switch to another universe still completes. The player adapter rereads the current item's like even when the Player version is unchanged. This leaves playhead polling alone.

Library includes the first 100 likes. Use `list_liked_page(universe, offset, limit)` for the full list, with 1 to 100 items per page. Restart at offset zero after a Library notification because the order may have changed.

For Flutter Music, use `music_page(offset, limit)` with 1 to 100 tracks. SQLite filters before pagination. Offset zero includes saved and liked track counts in the same read transaction. Unliked Music track writes also invalidate these counts. On Android the process observer forwards its Library revision with the initial Player projection and each Library change. A new [Music reader](../apps/flutter/lib/music_library.dart) starts at offset zero, even when reattachment repeats the same revision. Discard expired replies (null), keep failures distinct from empty pages and request data only when needed. Reads run on the I/O dispatcher independently of Media3 commands.

Album and artist directories use the same Library revision and page limits. The overview checks for local catalog references before showing either entry. Rust checks the parent ID and local file membership for detail reads, playback and track likes. An artist includes both performer credits and credits on the linked local album. Before an initial is selected, the first artist directory page includes all available initials for the current favorites filter. Before a disc is selected, the first album detail page includes its disc numbers, with zero reserved for unnumbered tracks. These indexes cover the whole selection. Choosing an initial or disc starts a new paged read. For partially loaded details, SQLite chooses a shuffle candidate across all eligible members of the selected disc or destination, excluding the playing track. The shared [detail view](../apps/flutter/lib/music/destination_detail.dart) also renders transient Explore entries. Only saved local destinations expose a persistent favorite action.

Android uses the system document picker for one local audio file. The Flutter activity requests a temporary read grant and copies at most 512 MiB into app-private storage on the I/O dispatcher. The original stays untouched. The copy is named by its SHA-256 digest under the existing authorized downloads root. MediaMetadataRetriever inspects the local descriptor before publication. Rust checks the canonical destination and atomically ingests the item and local reference, preserving identity and likes on reimport. The Library notification exposes up to ten recent imports, replacing debug choices. Only a separate play action changes the queue. No document URI or private path enters Dart.

Android import preserves the album, disc and track tags. In the same transaction, Rust assigns local catalog references to artists by exact trimmed credit and to albums by title and album artist (falling back to the performer). A title without a credit stays on the track until a credit is available. These keys cannot distinguish editions with identical credits and titles. Only imported tracks carry a local file reference. Albums and artists have independent MediaIds and likes. Earlier private copies gain missing tags on reimport.

A Tokio watch channel must retain its latest value even with zero receivers. Use `send_replace` for replacement or `send_if_modified` for a guarded update. Plain `send` can leave a later synchronous getter with stale state. Transport commands use a dedicated FIFO dispatcher outside Tokio, while snapshot notifications use a separate off-Tokio dispatcher backed by a bounded per-scope coalescing mailbox with generation fencing. Ordering is local to each dispatcher, and callback panics are isolated so neither dispatcher thread exits. Kotlin or Swift can re-enter a synchronous host method during a callback. Keep typed player errors in snapshots for localization. [FFI bridge](../crates/vehicoule-ffi/src/bridge.rs)

## Android session checks

The Media3 service owns the player and bridge. It accepts a controller only after the bridge is attached. Commands wait asynchronously on that same readiness signal. The application owns the Rust host and its command executor. On service destruction, stop accepting commands, capture the final playhead, then suspend on the executor before a replacement service opens.

Run [`apps/android/check-session.sh`](../apps/android/check-session.sh) from the development shell on a disposable Android installation with the debug APK installed and an empty library. Select the device with `ANDROID_SERIAL`. The [local session probe](../apps/android/app/src/debug/java/org/vehicoule/playback/LocalSessionProbe.kt) creates a silent local WAV and uses the shared playback adapter as the only snapshot observer. After each confirmed pause and seek, the script stops the service and waits for suspension. It verifies restoration first in the same process, then after a force-stop. It leaves the paused queue and file in place, and needs no network or plugin.

With the matching Android test APK installed, use this paused fixture to exercise the mini-player through Compose, Rust and Media3. The test resumes playback, checks position advancement, pauses, toggles the favorite and recreates the activity.

```sh
adb shell am instrument --user "$(adb shell am get-current-user)" -w -e sessionProbe true -e class org.vehicoule.MiniPlayerTest org.vehicoule.test/androidx.test.runner.AndroidJUnitRunner
```

## Activation, persistence and cancellation

- Within a UniFFI host, only saved media can enter the queue. Hold the queue admission lock from validation through command submission, or from the deletion check through database removal. The actor rejects deletion while any occurrence remains and forwards the response to the playback writer otherwise. This orders deletion after pending progress, history and session writes without waiting for file cleanup on the actor.
- Obtain the egress client and grant together via `egress_and_grant_for`. Replacing or deactivating a plugin must invalidate its stream tokens, resolved URLs, artwork work and subscriptions. Keep loopback test support behind `cfg(any(test, all(feature = "test-support", debug_assertions)))`. Cargo can unify features across the workspace.
- Serialize trust-state read/modify/write across threads and processes. Write to a unique temporary file, sync and rename. Use an immediate SQLite transaction for lookup followed by insert or update. Preserve existing library identity when two providers or tasks refer to the same item. [Trust store](../crates/vehicoule-plugins-host/src/trust.rs) · [Library store](../crates/vehicoule-core/src/db.rs)
- Cancellation must invalidate queued results as well as running work. Check the generation or load ID before committing an async result. Apply the same rule to route changes and search responses. Account for two requests with different IDs that resolve to the same file.
- Exercise the real consumer when testing a seam. A completed download should reopen offline after restart. A replaced activation should lose access through previously issued handles. Race tests use barriers or notifications to reach the relevant interleaving.

## Desktop playback

The Rust host loads LGPL libmpv 0.42 at runtime. The Nix shell sets `LIBMPV_LGPL_DIR`. `VehicouleHost::open_desktop` opens the existing Desktop `library.db` and propagates libmpv initialization failures. Both Rust desktop entrypoints call [`start_desktop_playback`](../crates/vehicoule-playback-desktop/src/lib.rs) for libmpv, acoustic verification and initial queue restoration. The native host supplies its configured local roots. The UniFFI desktop host authorizes only its downloads directory. The Media3 shell uses `VehicouleHost::open`, `library.sqlite` and the platform player bridge. [UniFFI host](../crates/vehicoule-ffi/src/lib.rs) · [Backend initialization](../crates/vehicoule-playback-desktop/src/backend.rs)

Set `protocol_whitelist=vehicoule` through **both** `stream-lavf-o` and `demuxer-lavf-o`. libmpv 0.42 rejects it as a top-level option. Disable config, scripts, external references, unsafe playlists and automatic subtitle, audio or cover-art discovery. The stripped build can lack the optional `osc` and `ytdl` options. Keep mandatory restrictions fatal. [Stream callback](../crates/vehicoule-playback-desktop/src/stream_cb.rs)

On macOS, keep `apple-sdk_27` in the shell's `buildInputs` to select SDK 27 while retaining the macOS 14 deployment target. The flake also exposes the native license bundle and corresponding source inputs used for desktop distribution. [Nix definitions](../flake.nix)
