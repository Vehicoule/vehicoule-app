import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide Size;

import '../artwork/artwork_source.dart';
import '../artwork/artwork_store.dart';
import '../explore/host_catalog_gateway.dart';
import '../home/home_models.dart';
import '../playback.g.dart';
import '../player/player_actions.dart';
import '../plugins/plugins_controller.dart';
import '../search/search_history.dart';
import '../search/search_models.dart';
import 'blood_audio_bridge.dart';
import 'blood_client.dart';
import 'blood_owner.dart';
import 'blood_provider_client.dart';
import 'blood_shell_path.dart';

/// Wire-level transport feeding [BridgeClient] inside [BloodCoreHost].
///
/// Production code uses [WireOwnerBloodTransport]; tests can inject
/// [CallbackBloodTransport] for deterministic fake-wire verification.
abstract interface class BloodTransport {
  Future<List<String>> exchange(String command);

  Future<void> close();
}

/// Production [BloodTransport] backed by native [WireOwner] (`vca_*`).
final class WireOwnerBloodTransport implements BloodTransport {
  WireOwnerBloodTransport(this.owner);

  final WireOwner owner;

  @override
  Future<List<String>> exchange(String command) => owner.exchange(command);

  @override
  Future<void> close() => owner.close();
}

/// Pure-Dart [BloodTransport] delegating to an injected [BridgeExchange].
final class CallbackBloodTransport implements BloodTransport {
  CallbackBloodTransport(this._exchange, {this._onClose});

  final BridgeExchange _exchange;
  final Future<void> Function()? _onClose;

  @override
  Future<List<String>> exchange(String command) => _exchange(command);

  @override
  Future<void> close() => _onClose?.call() ?? Future<void>.value();
}

/// Injectable provider-host adapter wrapping [ProviderHost] (`vcp_*`).
abstract interface class BloodProviderAdapter {
  int get nativeHandle;

  String? get libraryPath;

  ProviderStatus status();

  void activate(String pluginId);

  void reactivate(String pluginId);

  void deactivate(String pluginId);

  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  });

  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient});

  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  });

  /// Searches for candidate tracks matching a lyric line via `vcp_lyrics_search`.
  ///
  /// Throws [ProviderHostException] with `code == unsupported` when the loaded
  /// dylib predates the symbol or the plugin lacks the capability, and with
  /// `errorCode == 'unsupported_format'` when the provider rejects the query
  /// shape. Callers fall back to [lyrics] only in those two cases.
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  });

  ProviderCatalogHomeResult? catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  });

  ProviderCatalogAlbumResult? catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  });

  ProviderCatalogArtistResult? catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  });

  ProviderCatalogPlaylistResult? catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  });

  /// Fetches the Explore page via `vcp_catalog_explore` (wire 1.2+).
  ///
  /// Throws [ProviderHostException] with `code == unsupported` when the
  /// loaded dylib predates the symbol or the plugin negotiated below wire
  /// 1.2 (`errorCode == 'unsupported_format'`). Callers absorb both as a
  /// graceful empty result; `rate_limited` and other domain errors propagate.
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl});

  /// Fetches the Moods & Genres page via `vcp_catalog_moods_genres` (wire 1.2+).
  /// Error semantics match [catalogExplore].
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl});

  /// Fetches a single category page via `vcp_catalog_category` (wire 1.2+),
  /// drilling down with the [params] token from an originating nav button.
  /// Error semantics match [catalogExplore].
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  });

  ProviderArtworkBytes? fetchArtwork(String token);

  bool close();
}

/// Production [BloodProviderAdapter] backed by native [ProviderHost].
final class NativeBloodProviderAdapter implements BloodProviderAdapter {
  NativeBloodProviderAdapter(this.host, {this.libraryPath});

  final ProviderHost host;

  @override
  final String? libraryPath;

  @override
  int get nativeHandle => host.nativeHandle;

  @override
  ProviderStatus status() => host.status();

  @override
  void activate(String pluginId) => host.activate(pluginId);

  @override
  void reactivate(String pluginId) => host.reactivate(pluginId);

  @override
  void deactivate(String pluginId) => host.deactivate(pluginId);

  @override
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) => host.search(
    pluginId,
    query: query,
    kind: kind,
    limit: limit,
    universe: universe,
    locale: locale,
  );

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      host.resolve(pluginId, id: id, preferredClient: preferredClient);

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) => host.lyrics(
    pluginId,
    title: title,
    artist: artist,
    artists: artists,
    album: album,
    durationMs: durationMs,
    isrc: isrc,
  );

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) => host.lyricsSearch(pluginId, lyricQuery: lyricQuery, limit: limit);

  @override
  ProviderCatalogHomeResult catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) => host.catalogHome(pluginId, universe: universe, locale: locale, continuation: continuation);

  @override
  ProviderCatalogAlbumResult catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => host.catalogAlbum(pluginId, providerId: providerId, locale: locale);

  @override
  ProviderCatalogArtistResult catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => host.catalogArtist(pluginId, providerId: providerId, locale: locale);

  @override
  ProviderCatalogPlaylistResult catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  }) => host.catalogPlaylist(
    pluginId,
    providerId: providerId,
    locale: locale,
    continuation: continuation,
  );

  @override
  ProviderArtworkBytes fetchArtwork(String token) => host.fetchArtwork(token);

  @override
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) =>
      host.catalogExplore(pluginId, hl: hl, gl: gl);

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) =>
      host.catalogMoodsGenres(pluginId, hl: hl, gl: gl);

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) => host.catalogCategory(
    pluginId,
    params: params,
    hl: hl,
    gl: gl,
    continuation: continuation,
  );

  @override
  bool close() => host.close();
}

/// Canonical track metadata held by [BloodCoreHost].
///
/// Security invariant: carries only opaque identifiers (`id`, `albumId`,
/// `artistId`, `artworkAsset`, `pluginId`, `providerId`) — never raw URLs or
/// local filesystem paths.
@immutable
final class BloodTrackMeta {
  const BloodTrackMeta({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.artistId,
    required this.durationMs,
    this.discNumber = 1,
    this.trackNumber = 1,
    this.artworkAsset,
    this.explicit = false,
    this.pluginId,
    this.providerId,
  });

  /// Canonical unsigned 64-bit decimal string matching Blood Core recording IDs.
  final String id;
  final String title;
  final String artist;
  final String album;
  final String albumId;
  final String artistId;
  final int durationMs;
  final int discNumber;
  final int trackNumber;
  final String? artworkAsset;
  final bool explicit;
  final String? pluginId;
  final String? providerId;
}

/// Default seed tracks aligned with the fresh Blood Core checkpoint fixture
/// (`42`, `43`) plus additional catalog tracks so desktop launches immediately
/// have browsable, playable music content.
const List<BloodTrackMeta> defaultBloodSeedCatalog = <BloodTrackMeta>[
  BloodTrackMeta(
    id: '42',
    title: 'Midnight Transit',
    artist: 'Nocturne Ensemble',
    album: 'City Signals',
    albumId: 'album:city-signals',
    artistId: 'artist:nocturne-ensemble',
    durationMs: 214000,
    discNumber: 1,
    trackNumber: 1,
  ),
  BloodTrackMeta(
    id: '43',
    title: 'Glass Harbor',
    artist: 'Nocturne Ensemble',
    album: 'City Signals',
    albumId: 'album:city-signals',
    artistId: 'artist:nocturne-ensemble',
    durationMs: 198000,
    discNumber: 1,
    trackNumber: 2,
  ),
  BloodTrackMeta(
    id: '44',
    title: 'Velvet Orbit',
    artist: 'Lumen Drift',
    album: 'Parallel Tides',
    albumId: 'album:parallel-tides',
    artistId: 'artist:lumen-drift',
    durationMs: 236000,
    discNumber: 1,
    trackNumber: 1,
  ),
  BloodTrackMeta(
    id: '45',
    title: 'Quiet Meridian',
    artist: 'Lumen Drift',
    album: 'Parallel Tides',
    albumId: 'album:parallel-tides',
    artistId: 'artist:lumen-drift',
    durationMs: 184000,
    discNumber: 1,
    trackNumber: 2,
  ),
];

/// Exception thrown when native Blood SDK libraries cannot be located or opened.
final class BloodHostUnavailableException implements Exception {
  const BloodHostUnavailableException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? 'BloodHostUnavailableException: $message' : '$message ($cause)';
}

/// Unified production Blood Core + Provider + Audio host for Flutter.
///
/// Coordinates a 28-op Blood API v1 [BridgeClient] (over [WireOwner] or an
/// injectable [BloodTransport]), an optional Wasm [BloodProviderAdapter] (YTM +
/// LRCLIB), and a [BloodAudioPort] (`org.vehicoule/blood_audio`), exposing
/// Flutter's [PlaybackApi], [SearchBackend], [HomeCatalogGateway],
/// [HostExploreGateway], [PluginsController], and [PlayerActionsController].
final class BloodCoreHost {
  BloodCoreHost({
    required this._transport,
    required this.sessionId,
    this._providers,
    BloodAudioPort? audioBridge,
    List<BloodTrackMeta>? seedCatalog,
    String? supportDirectory,
    Duration timeout = const Duration(seconds: 10),
    this._positionTickInterval = const Duration(milliseconds: 500),
    this.includeSeedWhenLibraryEmpty = true,
  }) : _audioBridge = audioBridge ?? NoopBloodAudioBridge(),
       _supportDirectory = supportDirectory {
    if (sessionId <= 0) {
      throw ArgumentError.value(sessionId, 'sessionId', 'must be positive');
    }
    _client = BridgeClient(_transport.exchange, timeout: timeout, onEvent: _onBridgeEvent);
    final seeds = seedCatalog ?? defaultBloodSeedCatalog;
    for (final meta in seeds) {
      _catalog[meta.id] = meta;
      _seedOrder.add(meta.id);
    }
    _playbackApi = _BloodPlaybackApi(this);
    _searchBackend = _BloodSearchBackend(this);
    _homeGateway = _BloodHomeGateway(this);
    _exploreGateway = _BloodExploreGateway(this);
    if (_providers != null) {
      _artworkStore = ArtworkStore(_BloodArtworkSource(this));
    }
  }

  /// Locates native `libvehicoule_owner` and optional `libvehicoule_providers`
  /// libraries, opens a durable SQLite v5 checkpoint, and constructs a ready-to-
  /// start [BloodCoreHost].
  factory BloodCoreHost.openNative({
    int? sessionId,
    String? ownerLibraryPath,
    String? providerLibraryPath,
    String? supportDirectory,
    String? checkpointPath,
    String? providerTrustDir,
    String checkpointNamespace = 'blood-v1',
    bool providerLiveMode = false,
    bool cleanApp = false,
    BloodAudioPort? audioBridge,
    List<BloodTrackMeta>? seedCatalog,
    Duration? positionTickInterval = const Duration(milliseconds: 500),
  }) {
    final resolvedOwnerPath = _resolveNativeLibraryPath(
      explicitPath: ownerLibraryPath,
      macosFileName: 'libvehicoule_owner.dylib',
      posixFileName: 'libvehicoule_owner.so',
    );
    if (resolvedOwnerPath == null) {
      throw const BloodHostUnavailableException(
        'Unable to locate libvehicoule_owner native library. '
        'Stage the Blood SDK into Contents/Frameworks or set VEHICOULE_BLOOD_SDK_DIR.',
      );
    }

    final DynamicLibrary ownerLib;
    try {
      ownerLib = DynamicLibrary.open(resolvedOwnerPath);
    } catch (error) {
      throw BloodHostUnavailableException(
        'Failed to load Blood owner library at $resolvedOwnerPath',
        error,
      );
    }

    final String resolvedCheckpoint;
    final String? resolvedTrustDir;
    final String resolvedSupportDir = (supportDirectory != null && supportDirectory.isNotEmpty)
        ? supportDirectory
        : _resolveSupportDirectory();
    if (checkpointPath != null && checkpointPath.isNotEmpty) {
      resolvedCheckpoint = checkpointPath;
      resolvedTrustDir = providerTrustDir;
    } else {
      resolvedCheckpoint = selectShellPath(resolvedSupportDir, checkpointNamespace);
      resolvedTrustDir =
          providerTrustDir ??
          '$resolvedSupportDir${Platform.pathSeparator}$checkpointNamespace-providers';
    }

    final effectiveSessionId = sessionId ?? DateTime.now().millisecondsSinceEpoch;
    final WireOwner owner;
    try {
      owner = WireOwner(
        ownerLib,
        effectiveSessionId,
        checkpoint: resolvedCheckpoint,
        cleanApp: cleanApp,
      );
    } catch (error) {
      throw BloodHostUnavailableException(
        'Failed to start Blood WireOwner with checkpoint $resolvedCheckpoint',
        error,
      );
    }

    BloodProviderAdapter? providerAdapter;
    final resolvedProviderPath = _resolveNativeLibraryPath(
      explicitPath: providerLibraryPath,
      macosFileName: 'libvehicoule_providers.dylib',
      posixFileName: 'libvehicoule_providers.so',
    );
    if (resolvedProviderPath != null) {
      try {
        final providerLib = DynamicLibrary.open(resolvedProviderPath);
        final providerHost = _openProviderHost(
          providerLib,
          trustDir: resolvedTrustDir,
          liveMode: providerLiveMode,
        );
        providerAdapter = NativeBloodProviderAdapter(
          providerHost,
          libraryPath: resolvedProviderPath,
        );
      } catch (_) {
        // Provider host is optional; continue cleanly with Blood Core alone.
      }
    }

    final effectiveAudio =
        audioBridge ??
        ((Platform.isMacOS || Platform.isAndroid) ? BloodAudioBridge() : NoopBloodAudioBridge());

    return BloodCoreHost(
      transport: WireOwnerBloodTransport(owner),
      sessionId: effectiveSessionId,
      providers: providerAdapter,
      audioBridge: effectiveAudio,
      seedCatalog: seedCatalog ?? (cleanApp ? const <BloodTrackMeta>[] : null),
      supportDirectory: resolvedSupportDir,
      includeSeedWhenLibraryEmpty: !cleanApp,
      positionTickInterval: positionTickInterval,
    );
  }

  static ProviderHost _openProviderHost(
    DynamicLibrary lib, {
    String? trustDir,
    required bool liveMode,
  }) {
    if (liveMode) {
      try {
        return ProviderHost.open(lib, trustDir: trustDir, liveMode: true);
      } on ProviderHostException {
        // Fall back to offline signed-catalogue mode when live egress is not compiled in.
      }
    }
    return ProviderHost.open(lib, trustDir: trustDir, liveMode: false);
  }

  static String? _resolveNativeLibraryPath({
    String? explicitPath,
    required String macosFileName,
    required String posixFileName,
  }) {
    if (explicitPath != null && explicitPath.isNotEmpty) {
      return explicitPath;
    }
    if (Platform.isAndroid) {
      return posixFileName;
    }
    final fileName = Platform.isMacOS ? macosFileName : posixFileName;
    final candidates = <String>[];

    // 1. Inside macOS app bundle: Contents/MacOS/<exe> -> Contents/Frameworks/<dylib>
    final exeDir = File(Platform.resolvedExecutable).parent;
    if (Platform.isMacOS) {
      candidates.add('${exeDir.parent.path}/Frameworks/$fileName');
      candidates.add('${exeDir.path}/$fileName');
    }

    // 2. Explicit VEHICOULE_BLOOD_SDK_DIR environment override.
    final sdkDir = Platform.environment['VEHICOULE_BLOOD_SDK_DIR'];
    if (sdkDir != null && sdkDir.isNotEmpty) {
      final sub = Platform.isMacOS ? 'macos' : 'linux';
      candidates.add('$sdkDir/$sub/$fileName');
      candidates.add('$sdkDir/$fileName');
    }

    // 3. Development monorepo sibling checkout relative to cwd or executable.
    final sub = Platform.isMacOS ? 'macos' : 'linux';
    final cwd = Directory.current.path;
    candidates.addAll(<String>[
      '$cwd/../../../vehicoule-blood/sdk/dist/$sub/$fileName',
      '$cwd/../../vehicoule-blood/sdk/dist/$sub/$fileName',
      '$cwd/../vehicoule-blood/sdk/dist/$sub/$fileName',
      '${exeDir.path}/../../../../../../../vehicoule-blood/sdk/dist/$sub/$fileName',
    ]);

    for (final path in candidates) {
      final normalized = File(path).absolute.path;
      if (File(normalized).existsSync()) return normalized;
    }
    return null;
  }

  static String _resolveSupportDirectory() {
    final override = Platform.environment['VEHICOULE_BLOOD_DATA_DIR'];
    if (override != null && override.isNotEmpty) {
      final dir = Directory(override);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return dir.path;
    }
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory('$home/Library/Application Support/org.vehicoule.vehicoule');
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir.path;
      }
    }
    if (Platform.isAndroid) {
      final dir = Directory('/data/data/org.vehicoule.flutter.blood/no_backup/vehicoule-blood');
      try {
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir.path;
      } on FileSystemException {
        // Fall through to systemTemp if sandbox path differs.
      }
    }
    final fallback = Directory('${Directory.systemTemp.path}/vehicoule-blood-support');
    if (!fallback.existsSync()) fallback.createSync(recursive: true);
    return fallback.path;
  }

  final int sessionId;
  final BloodTransport _transport;
  final BloodProviderAdapter? _providers;
  final BloodAudioPort _audioBridge;
  final Duration? _positionTickInterval;
  final bool includeSeedWhenLibraryEmpty;

  late final BridgeClient _client;
  late final _BloodPlaybackApi _playbackApi;
  final String? _supportDirectory;
  late final SearchHistoryStore _searchHistory = SearchHistoryStore(
    file: _supportDirectory == null
        ? null
        : File('$_supportDirectory${Platform.pathSeparator}search_history.json'),
  );
  late final _BloodSearchBackend _searchBackend;
  late final _BloodHomeGateway _homeGateway;
  late final _BloodExploreGateway _exploreGateway;
  ArtworkStore? _artworkStore;

  final StreamController<PlaybackEvent> _eventController =
      StreamController<PlaybackEvent>.broadcast();

  StreamSubscription<BloodAudioRemoteCommand>? _audioRemoteSub;
  Timer? _positionTimer;

  Future<void> _serialTail = Future<void>.value();
  bool _started = false;
  bool _disposed = false;

  // Canonical metadata & discovery registry (zero URLs / zero file paths).
  final Map<String, BloodTrackMeta> _catalog = <String, BloodTrackMeta>{};
  final List<String> _seedOrder = <String>[];
  final Map<String, String> _remoteKeyToTrackId = <String, String>{};
  final Map<String, ProviderSearchItem> _remoteSearchItems = <String, ProviderSearchItem>{};
  final Map<String, bool> _destinationFavorites = <String, bool>{};

  // Blood state mirrors.
  final Map<LoadRef, int> _loadRefToInt = <LoadRef, int>{};
  final Map<int, LoadRef> _intToLoadRef = <int, LoadRef>{};
  int _nextLoadIntId = 1;

  List<QueueRow> _queueRows = const <QueueRow>[];
  LoadRef? _selectedEntry;
  LoadRef? _activeLoad;
  String? _currentTrackId;
  bool _playing = false;
  int _positionMs = 0;
  int _pausedPositionMs = 0;
  bool _shuffle = false;
  PlaybackRepeatMode _repeatMode = PlaybackRepeatMode.off;

  final List<String> _savedTrackOrder = <String>[];
  final Set<String> _favoriteTrackIds = <String>{};
  final List<({String trackId, int startedAtMs})> _history =
      <({String trackId, int startedAtMs})>[];
  final Map<String, int> _playCounts = <String, int>{};
  int _libraryRevision = 1;
  int _queueRevision = 1;
  int _homeVersion = 1;
  SettingsSnapshot _settingsSnapshot = SettingsSnapshot(
    language: 'en',
    theme: 'system',
    region: 'world',
    disabledProviders: const <String>[],
  );
  List<AttributedHomeShelf> _cachedHomeShelves = const <AttributedHomeShelf>[];

  // Latest replayed events for late subscribers (e.g. PlaybackShell mounting after start()).
  Connection? _lastConnection;
  Player? _lastPlayer;
  QueueChanged? _lastQueueChanged;
  Position? _lastPosition;

  bool get isStarted => _started;
  bool get isDisposed => _disposed;
  BridgeClient get client => _client;
  BloodAudioPort get audioBridge => _audioBridge;
  int get libraryRevision => _libraryRevision;
  int get queueRevision => _queueRevision;

  PlaybackApi get playbackApi => _playbackApi;
  SearchBackend get searchBackend => _searchBackend;
  SearchHistoryStore get searchHistory => _searchHistory;
  HomeCatalogGateway get homeGateway => _homeGateway;
  HostExploreGateway get exploreGateway => _exploreGateway;
  ArtworkStore? get artworkStore => _artworkStore;

  /// Broadcast playback event stream that replays the latest connection,
  /// player, queue, and position snapshots to newly attached subscribers.
  late final Stream<PlaybackEvent> events = Stream<PlaybackEvent>.multi((controller) {
    if (_disposed) {
      controller.close();
      return;
    }
    if (_lastConnection case final conn?) controller.add(conn);
    if (_lastPlayer case final player?) controller.add(player);
    if (_lastQueueChanged case final queueChanged?) controller.add(queueChanged);
    if (_lastPosition case final position?) controller.add(position);
    final sub = _eventController.stream.listen(
      controller.addSync,
      onError: controller.addErrorSync,
      onDone: controller.closeSync,
    );
    controller.onCancel = sub.cancel;
  }, isBroadcast: true);

  /// Creates a [PluginsController] wired to [BloodProviderAdapter] and Blood
  /// API v1 `settings.set` provider opt-out persistence.
  PluginsController createPluginsController() {
    final controller = PluginsController(
      readState: _readPluginState,
      completeFirstRunCallback: _completePluginFirstRun,
      setCatalogSourceCallback: _setPluginCatalogSource,
      checkUpdatesCallback: _checkPluginCatalogUpdates,
      installPluginCallback: (id) => _setPluginEnabled(id, true),
      updatePluginCallback: (id) => _setPluginEnabled(id, true),
      dismissUpdateCallback: (_) => _readPluginState(),
      setPluginEnabledCallback: _setPluginEnabled,
      uninstallPluginCallback: (id) async {
        final res = await _setPluginEnabled(id, false);
        return PluginStateResult(state: res.state, problem: res.problem);
      },
    );
    return controller;
  }

  /// Creates a [PlayerActionsController] backed by Blood Core playlists.
  PlayerActionsController createPlayerActionsController() =>
      PlayerActionsController(gateway: _BloodPlayerActionsGateway(this));

  /// Registers or updates metadata for a track in the host catalog.
  void registerTrackMeta(BloodTrackMeta meta) {
    _catalog[meta.id] = meta;
    if (meta.pluginId != null && meta.providerId != null) {
      _remoteKeyToTrackId['${meta.pluginId}/${meta.providerId}'] = meta.id;
    }
  }

  /// Looks up canonical metadata for [trackId], synthesizing a safe fallback if
  /// the recording came from a prior persisted checkpoint without local metadata.
  BloodTrackMeta metaForTrackId(String trackId) {
    return _catalog[trackId] ??
        BloodTrackMeta(
          id: trackId,
          title: 'Track #$trackId',
          artist: 'Vehicoule Library',
          album: 'Saved Library',
          albumId: 'album:saved-library',
          artistId: 'artist:vehicoule-library',
          durationMs: 210000,
        );
  }

  /// Connects to Blood Core, attaches the session, syncs persisted queue,
  /// library, settings, and provider opt-outs, attaches OS audio remote
  /// commands, and broadcasts the initial UI snapshots.
  Future<void> start() {
    if (_started) return Future<void>.value();
    if (_disposed) throw StateError('BloodCoreHost already disposed');
    return _serialized(() async {
      if (_started || _disposed) return;
      await _client.connect('$sessionId');
      final attached = await _client.attach();
      await _syncAllFromAttach(attached);
      await _syncProvidersWithSettings();

      _audioBridge.startListening();
      _audioRemoteSub = _audioBridge.remoteCommands.listen(_handleAudioRemoteCommand);

      if (_currentTrackId case final trackId?) {
        final meta = metaForTrackId(trackId);
        if (_playing) {
          await _audioBridge.play(
            title: meta.title,
            artist: meta.artist,
            durationMs: meta.durationMs,
            positionMs: _positionMs,
            pluginId: meta.pluginId,
            providerId: meta.providerId,
            providerHandle: _providers?.nativeHandle,
          );
        } else {
          await _audioBridge.updateTrack(
            title: meta.title,
            artist: meta.artist,
            durationMs: meta.durationMs,
            positionMs: _positionMs,
          );
        }
      }

      _started = true;
      _emit(Connection(ready: true));
      _publishPlayerSnapshot();
      _publishQueueChanged();
      _publishPositionSnapshot();
      _startPositionTimer();
    });
  }

  /// Stops timers, unsubscribes OS remote commands, stops native audio, and
  /// closes the Blood wire client, provider host, and native [WireOwner].
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _positionTimer?.cancel();
    _positionTimer = null;
    await _audioRemoteSub?.cancel();
    _audioRemoteSub = null;
    try {
      await _audioBridge.stop();
    } catch (_) {
      // Best-effort native audio shutdown.
    }
    await _audioBridge.dispose();
    // Wait for any in-flight serialized command to settle before tearing down.
    await _serialTail;
    _artworkStore?.dispose();
    _providers?.close();
    await _client.close();
    _client.detach();
    await _transport.close();
    await _eventController.close();
  }

  /// Enqueues [trackId] via Blood API v1 `queue.enqueue` (optionally placing it
  /// immediately after the currently selected occurrence when [playNext] is
  /// true) and broadcasts [QueueChanged].
  Future<QueueEnqueueResult?> enqueueTrack(String trackId, {bool playNext = false}) {
    return _serialized(() async {
      final canonicalId = _canonicalTrackId(trackId);
      final enqueued = await _withReattach(() => _client.enqueueTrack(canonicalId));
      await _refreshQueueFromHost();
      if (playNext && _selectedEntry != null) {
        final selectedIdx = _queueRows.indexWhere((r) => r.entry == _selectedEntry);
        if (selectedIdx >= 0 && selectedIdx + 1 < _queueRows.length) {
          final afterSelected = _queueRows[selectedIdx + 1].entry;
          if (afterSelected != enqueued.entry) {
            await _withReattach(
              () => _client.moveQueueEntry(enqueued.entry, before: afterSelected),
            );
            await _refreshQueueFromHost();
          }
        }
      }
      _queueRevision++;
      _publishQueueChanged();
      _publishPlayerSnapshot();
      return enqueued;
    });
  }

  // ---------------------------------------------------------------------------
  // Internal serialized execution & Blood sync
  // ---------------------------------------------------------------------------

  Future<T> _serialized<T>(Future<T> Function() work) {
    if (_disposed) {
      return Future<T>.error(StateError('BloodCoreHost disposed'));
    }
    final completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      if (_disposed) {
        completer.completeError(StateError('BloodCoreHost disposed'));
        return;
      }
      try {
        completer.complete(await work());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<T> _withReattach<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on BridgeRefusedException catch (error) {
      if (error.refusal != 'stale_client') rethrow;
      await _client.reconnect('$sessionId');
      final attached = await _client.attach();
      _applyAttachActive(attached);
      return action();
    }
  }

  Future<void> _syncAllFromAttach(AttachSnapshot attached) async {
    _applyAttachActive(attached);
    await _refreshQueueFromHost();
    await _refreshSavedLibraryFromHost();
    if (attached.playing case final playing? when playing.kind == 'track') {
      if (attached.favorite) {
        _favoriteTrackIds.add(playing.id);
      } else {
        _favoriteTrackIds.remove(playing.id);
      }
    }
    _settingsSnapshot = await _withReattach(() => _client.getSettings());
  }

  void _applyAttachActive(AttachSnapshot attached) {
    final active = attached.active;
    if (active != null) {
      _activeLoad = active.load;
      _playing = true;
      _positionMs = int.tryParse(active.positionMs) ?? 0;
      _pausedPositionMs = _positionMs;
    } else {
      _activeLoad = null;
      _playing = false;
    }
    if (attached.playing case final playing? when playing.kind == 'track') {
      _currentTrackId = playing.id;
    }
  }

  Future<void> _refreshQueueFromHost() async {
    final list = await _withReattach(() => _client.queueList());
    _queueRows = list.entries;
    _selectedEntry = list.selected;
    if (list.active case final active?) {
      _activeLoad = active.load;
      _positionMs = int.tryParse(active.positionMs) ?? _positionMs;
    }
    if (_selectedEntry != null) {
      for (final row in _queueRows) {
        if (row.entry == _selectedEntry) {
          _currentTrackId = row.trackId;
          break;
        }
      }
    } else if (_queueRows.isNotEmpty && _currentTrackId == null) {
      _currentTrackId = _queueRows.first.trackId;
    }
  }

  Future<void> _refreshSavedLibraryFromHost() async {
    final saved = <String>[];
    final favs = <String>{};
    var offset = 0;
    String? rev;
    while (true) {
      final page = await _withReattach(
        () => _client.savedPage(start: '$offset', limit: '200', revision: rev),
      );
      rev ??= page.revision;
      for (final row in page.rows) {
        if (row.item.kind != 'track') continue;
        saved.add(row.item.id);
        if (row.favorite) favs.add(row.item.id);
      }
      if (!page.hasMore || page.rows.isEmpty) break;
      offset += page.rows.length;
    }
    _savedTrackOrder
      ..clear()
      ..addAll(saved);
    _favoriteTrackIds.addAll(favs);
    // Clear favorites for saved rows explicitly marked non-favorite.
    for (final id in saved) {
      if (!favs.contains(id)) _favoriteTrackIds.remove(id);
    }
  }

  Future<void> _syncProvidersWithSettings() async {
    final providers = _providers;
    if (providers == null) return;
    final disabled = _settingsSnapshot.disabledProviders.toSet();
    final status = providers.status();
    for (final plugin in status.plugins) {
      final numericId = _bloodProviderNumericId(plugin.id);
      final isOptedOut = disabled.contains(numericId);
      if (isOptedOut) {
        if (plugin.active) {
          try {
            providers.deactivate(plugin.id);
          } catch (_) {
            // Keep startup resilient if deactivation fails.
          }
        }
      } else if (!plugin.active) {
        try {
          if (plugin.installed) {
            providers.reactivate(plugin.id);
          } else {
            providers.activate(plugin.id);
          }
        } catch (_) {
          try {
            providers.activate(plugin.id);
          } catch (_) {
            // Leave plugin inactive if verification/activation fails.
          }
        }
      }
    }
  }

  void _onBridgeEvent(BridgeEvent event) {
    final kind = event.change['kind'];
    if (kind == 'settings') {
      final lang = event.change['language'] as String?;
      final theme = event.change['theme'] as String?;
      final region = event.change['region'] as String?;
      final disabled = event.change['disabled_providers'];
      if (lang != null && theme != null && region != null && disabled is List) {
        _settingsSnapshot = SettingsSnapshot(
          language: lang,
          theme: theme,
          region: region,
          disabledProviders: disabled.map((e) => e.toString()).toList(),
        );
      }
    }
  }

  int _intIdForLoad(LoadRef ref) {
    final existing = _loadRefToInt[ref];
    if (existing != null) return existing;
    final assigned = _nextLoadIntId++;
    _loadRefToInt[ref] = assigned;
    _intToLoadRef[assigned] = ref;
    return assigned;
  }

  int? get _displayLoadId {
    if (_activeLoad case final active?) return _intIdForLoad(active);
    if (_selectedEntry case final selected?) return _intIdForLoad(selected);
    return null;
  }

  Track _buildTrack(
    String trackId, {
    ListeningInfo? listening,
    String? parentId,
    String? playlistId,
    String? localOrigin,
    String? downloadId,
  }) {
    final meta = metaForTrackId(trackId);
    return Track(
      id: meta.id,
      title: meta.title,
      artist: meta.artist,
      liked: _favoriteTrackIds.contains(meta.id),
      artworkAsset: meta.artworkAsset,
      imported: false,
      listening: listening,
      discNumber: meta.discNumber,
      trackNumber: meta.trackNumber,
      parentId: parentId,
      playlistId: playlistId,
      localOrigin: localOrigin,
      downloadId: downloadId,
    );
  }

  List<String> _effectiveLibraryTrackIds() {
    if (_savedTrackOrder.isNotEmpty) return List<String>.unmodifiable(_savedTrackOrder);
    if (!includeSeedWhenLibraryEmpty) return const <String>[];
    final ids = <String>[];
    final seen = <String>{};
    for (final row in _queueRows) {
      if (seen.add(row.trackId)) ids.add(row.trackId);
    }
    for (final id in _seedOrder) {
      if (seen.add(id)) ids.add(id);
    }
    return ids;
  }

  List<Track> _buildChoices() {
    final ids = <String>[];
    final seen = <String>{};
    for (final row in _queueRows) {
      if (seen.add(row.trackId)) ids.add(row.trackId);
    }
    for (final id in _savedTrackOrder) {
      if (seen.add(id)) ids.add(id);
    }
    if (includeSeedWhenLibraryEmpty) {
      for (final id in _seedOrder) {
        if (seen.add(id)) ids.add(id);
      }
    }
    return [for (final id in ids) _buildTrack(id)];
  }

  void _emit(PlaybackEvent event) {
    if (_disposed || _eventController.isClosed) return;
    switch (event) {
      case Connection():
        _lastConnection = event;
      case Player():
        _lastPlayer = event;
      case QueueChanged():
        _lastQueueChanged = event;
      case Position():
        _lastPosition = event;
      case HomeChanged():
        break;
    }
    _eventController.add(event);
  }

  void _publishPlayerSnapshot({PlaybackProblem? problem}) {
    final selected = _selectedEntry != null || _activeLoad != null;
    final current = _currentTrackId != null ? _buildTrack(_currentTrackId!) : null;
    _emit(
      Player(
        track: current,
        loadId: selected ? _displayLoadId : null,
        playing: _playing,
        problem: problem,
        selected: selected && current != null,
        choices: _buildChoices(),
        seekable: selected && current != null,
        libraryRevision: _libraryRevision,
        repeatMode: _repeatMode,
        shuffle: _shuffle,
        queueRevision: _queueRevision,
      ),
    );
  }

  void _publishQueueChanged() {
    _emit(QueueChanged(revision: _queueRevision));
  }

  void _publishPositionSnapshot() {
    final trackId = _currentTrackId;
    if (trackId == null || (_selectedEntry == null && _activeLoad == null)) return;
    final meta = metaForTrackId(trackId);
    final clamped = _positionMs.clamp(0, meta.durationMs);
    _emit(
      Position(
        loadId: _displayLoadId,
        positionMs: clamped,
        durationMs: meta.durationMs,
        advancing: _playing,
      ),
    );
  }

  void _recordListening(String trackId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _history.insert(0, (trackId: trackId, startedAtMs: now));
    if (_history.length > 200) _history.removeLast();
    _playCounts[trackId] = (_playCounts[trackId] ?? 0) + 1;
    _homeVersion++;
    _emit(HomeChanged(version: _homeVersion));
  }

  void _startPositionTimer() {
    final interval = _positionTickInterval;
    if (interval == null || interval <= Duration.zero) return;
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(interval, (_) {
      if (_disposed || !_started || !_playing || _currentTrackId == null) return;
      if (Platform.isAndroid && _audioBridge is BloodAudioBridge) {
        unawaited(_syncPositionFromNative());
        return;
      }
      final duration = metaForTrackId(_currentTrackId!).durationMs;
      final nextPos = _positionMs + interval.inMilliseconds;
      if (duration > 0 && nextPos >= duration) {
        _positionMs = duration;
        _publishPositionSnapshot();
        unawaited(_handleTrackEnded());
      } else {
        _positionMs = nextPos;
        _publishPositionSnapshot();
      }
    });
  }

  Future<void> _syncPositionFromNative() async {
    final st = await _audioBridge.status();
    if (st == null || _disposed || !_started || !_playing) return;
    final nextPos = st.positionMs >= 0 ? st.positionMs : _positionMs;
    if (nextPos != _positionMs) {
      _positionMs = nextPos;
      _publishPositionSnapshot();
    }
  }

  void _handleAudioRemoteCommand(BloodAudioRemoteCommand command) {
    if (_disposed || !_started) return;
    switch (command.action) {
      case BloodAudioRemoteAction.play:
        if (!_playing) {
          unawaited(_togglePlayback());
        }
      case BloodAudioRemoteAction.pause:
        if (_playing) {
          unawaited(_togglePlayback());
        }
      case BloodAudioRemoteAction.seek:
        if (command.positionMs case final pos?) {
          unawaited(_seekTo(pos));
        }
      case BloodAudioRemoteAction.skipNext:
        unawaited(_playbackApi.sendQueue(QueueCommand(action: QueueAction.next)));
      case BloodAudioRemoteAction.skipPrevious:
        unawaited(_playbackApi.sendQueue(QueueCommand(action: QueueAction.previous)));
      case BloodAudioRemoteAction.ended:
        unawaited(_handleTrackEnded());
    }
  }

  Future<void> _handleTrackEnded() async {
    if (_disposed || !_started) return;
    if (_repeatMode == PlaybackRepeatMode.one) {
      await _seekTo(0);
      return;
    }
    await _serialized(() async {
      final active = _activeLoad;
      if (active == null) return;
      final result = await _withReattach(() => _client.next(active));
      if (result.changed && result.active != null) {
        await _adoptPlaybackTransition(result);
      } else {
        await _withReattach(() => _client.pause(active));
        _activeLoad = null;
        _playing = false;
        _pausedPositionMs = 0;
        _positionMs = 0;
        await _audioBridge.pause(positionMs: 0);
        _publishPlayerSnapshot();
        _publishPositionSnapshot();
      }
    });
  }

  Future<void> _adoptPlaybackTransition(PlaybackResult result) async {
    if (result.active case final active?) {
      _activeLoad = active.load;
      _positionMs = int.tryParse(active.positionMs) ?? 0;
      _pausedPositionMs = _positionMs;
      _playing = true;
    }
    if (result.playing case final playing? when playing.kind == 'track') {
      _currentTrackId = playing.id;
    }
    await _refreshQueueFromHost();
    _queueRevision++;
    if (_currentTrackId case final trackId?) {
      final meta = metaForTrackId(trackId);
      await _audioBridge.play(
        title: meta.title,
        artist: meta.artist,
        durationMs: meta.durationMs,
        positionMs: _positionMs,
        pluginId: meta.pluginId,
        providerId: meta.providerId,
        providerHandle: _providers?.nativeHandle,
      );
      _recordListening(trackId);
    }
    _publishPlayerSnapshot();
    _publishQueueChanged();
    _publishPositionSnapshot();
  }

  // ---------------------------------------------------------------------------
  // Playback & Queue command execution
  // ---------------------------------------------------------------------------

  Future<PlaybackProblem?> _handlePlaybackCommand(PlaybackCommand command) {
    return _serialized(() async {
      try {
        switch (command.action) {
          case PlaybackAction.start:
            await _startTrackInternal(command.mediaId);
            return null;
          case PlaybackAction.toggle:
            await _togglePlaybackInternal(fallbackMediaId: command.mediaId);
            return null;
          case PlaybackAction.favorite:
            await _setFavoriteInternal(command.mediaId, !command.liked);
            return null;
          case PlaybackAction.seek:
            await _seekInternal(command.positionMs ?? 0);
            return null;
        }
      } catch (error) {
        return _mapProblem(error);
      }
    });
  }

  Future<void> _startTrackInternal(String mediaId) async {
    final trackId = _canonicalTrackId(mediaId);
    LoadRef? entry;
    for (final row in _queueRows) {
      if (row.trackId == trackId) {
        entry = row.entry;
        break;
      }
    }
    if (entry == null) {
      final enqueued = await _withReattach(() => _client.enqueueTrack(trackId));
      entry = enqueued.entry;
    }
    final played = await _withReattach(() => _client.play(entry!));
    await _adoptPlaybackTransition(played);
  }

  Future<void> _togglePlayback() => _serialized(() => _togglePlaybackInternal());

  Future<void> _togglePlaybackInternal({String? fallbackMediaId}) async {
    if (_playing && _activeLoad != null) {
      final active = _activeLoad!;
      _pausedPositionMs = _positionMs;
      await _audioBridge.pause(positionMs: _pausedPositionMs);
      await _withReattach(() => _client.pause(active));
      _activeLoad = null;
      _playing = false;
      _publishPlayerSnapshot();
      _publishPositionSnapshot();
      return;
    }
    LoadRef? target = _selectedEntry;
    if (target == null && _queueRows.isNotEmpty) {
      target = _queueRows.first.entry;
    }
    if (target == null && fallbackMediaId != null && fallbackMediaId.isNotEmpty) {
      final enqueued = await _withReattach(
        () => _client.enqueueTrack(_canonicalTrackId(fallbackMediaId)),
      );
      target = enqueued.entry;
    }
    if (target == null) return;
    final played = await _withReattach(() => _client.play(target!));
    if (played.active case final active?) {
      _activeLoad = active.load;
      _playing = true;
      if (played.playing case final playing? when playing.kind == 'track') {
        _currentTrackId = playing.id;
      }
      if (_pausedPositionMs > 0) {
        await _withReattach(() => _client.seek(active.load, '$_pausedPositionMs'));
        _positionMs = _pausedPositionMs;
      } else {
        _positionMs = int.tryParse(active.positionMs) ?? 0;
      }
      await _refreshQueueFromHost();
      if (_currentTrackId case final trackId?) {
        final meta = metaForTrackId(trackId);
        await _audioBridge.play(
          title: meta.title,
          artist: meta.artist,
          durationMs: meta.durationMs,
          positionMs: _positionMs,
        );
      }
      _publishPlayerSnapshot();
      _publishPositionSnapshot();
    }
  }

  Future<void> _setFavoriteInternal(String mediaId, bool target) async {
    final trackId = _canonicalTrackId(mediaId);
    await _withReattach(() => _client.setFavorite(ItemRef('track', trackId), target));
    if (target) {
      _favoriteTrackIds.add(trackId);
    } else {
      _favoriteTrackIds.remove(trackId);
    }
    _libraryRevision++;
    _publishPlayerSnapshot();
  }

  Future<void> _seekTo(int targetMs) => _serialized(() => _seekInternal(targetMs));

  Future<void> _seekInternal(int rawTargetMs) async {
    final duration = _currentTrackId != null ? metaForTrackId(_currentTrackId!).durationMs : 0;
    final clamped = duration > 0
        ? rawTargetMs.clamp(0, duration)
        : (rawTargetMs < 0 ? 0 : rawTargetMs);
    final active = _activeLoad;
    if (active != null) {
      try {
        await _withReattach(() => _client.seek(active, '$clamped'));
      } on BridgeRefusedException catch (error) {
        if (error.refusal != 'stale_load') rethrow;
        final attached = await _client.attach();
        _applyAttachActive(attached);
        if (_activeLoad case final refreshed?) {
          await _client.seek(refreshed, '$clamped');
        }
      }
    }
    _positionMs = clamped;
    _pausedPositionMs = clamped;
    await _audioBridge.seek(clamped);
    _publishPositionSnapshot();
  }

  Future<PlaybackProblem?> _handleQueueCommand(QueueCommand command) {
    return _serialized(() async {
      try {
        switch (command.action) {
          case QueueAction.next:
            await _skipInternal(forward: true);
            return null;
          case QueueAction.previous:
            await _skipInternal(forward: false);
            return null;
          case QueueAction.toggleShuffle:
            final nextShuffle = !_shuffle;
            await _withReattach(() => _client.setQueueMode(shuffle: nextShuffle));
            _shuffle = nextShuffle;
            _queueRevision++;
            _publishPlayerSnapshot();
            _publishQueueChanged();
            return null;
          case QueueAction.cycleRepeat:
            final nextRepeat = switch (_repeatMode) {
              PlaybackRepeatMode.off => PlaybackRepeatMode.all,
              PlaybackRepeatMode.all => PlaybackRepeatMode.one,
              PlaybackRepeatMode.one => PlaybackRepeatMode.off,
            };
            await _withReattach(() => _client.setQueueMode(repeat: _repeatToWire(nextRepeat)));
            _repeatMode = nextRepeat;
            _publishPlayerSnapshot();
            return null;
          case QueueAction.jumpToEntry:
            final entryId = command.entryId;
            if (entryId == null) return PlaybackProblem.failed;
            final entry = _intToLoadRef[entryId];
            if (entry == null || !_queueRows.any((r) => r.entry == entry)) {
              return null;
            }
            final played = await _withReattach(() => _client.play(entry));
            await _adoptPlaybackTransition(played);
            return null;
          case QueueAction.removeEntry:
            final entryId = command.entryId;
            if (entryId == null) return PlaybackProblem.failed;
            final entry = _intToLoadRef[entryId];
            if (entry == null) return null;
            try {
              await _withReattach(() => _client.removeQueueEntry(entry));
            } on BridgeRefusedException catch (error) {
              if (error.refusal == 'stale_load') return null;
              rethrow;
            }
            await _refreshQueueFromHost();
            _queueRevision++;
            _publishQueueChanged();
            _publishPlayerSnapshot();
            return null;
          case QueueAction.moveEntry:
            final entryId = command.entryId;
            final toIndex = command.toIndex;
            if (entryId == null || toIndex == null) return PlaybackProblem.failed;
            final entry = _intToLoadRef[entryId];
            if (entry == null) return null;
            final remaining = [
              for (final row in _queueRows)
                if (row.entry != entry) row.entry,
            ];
            if (remaining.length == _queueRows.length) return null;
            final clampedIdx = toIndex.clamp(0, remaining.length);
            final before = clampedIdx < remaining.length ? remaining[clampedIdx] : null;
            await _withReattach(() => _client.moveQueueEntry(entry, before: before));
            await _refreshQueueFromHost();
            _queueRevision++;
            _publishQueueChanged();
            return null;
          case QueueAction.clearQueue:
            final entries = List<QueueRow>.of(_queueRows);
            for (final row in entries) {
              if (row.entry == _selectedEntry) continue;
              try {
                await _withReattach(() => _client.removeQueueEntry(row.entry));
              } on BridgeRefusedException {
                // Continue removing remaining entries cleanly.
              }
            }
            await _refreshQueueFromHost();
            _queueRevision++;
            _publishQueueChanged();
            _publishPlayerSnapshot();
            return null;
        }
      } catch (error) {
        return _mapProblem(error);
      }
    });
  }

  Future<void> _skipInternal({required bool forward}) async {
    final active = _activeLoad;
    if (active != null) {
      PlaybackResult result;
      try {
        result = await _withReattach(
          () => forward ? _client.next(active) : _client.previous(active),
        );
      } on BridgeRefusedException catch (error) {
        if (error.refusal != 'stale_load') rethrow;
        final attached = await _client.attach();
        _applyAttachActive(attached);
        if (_activeLoad == null) return;
        result = forward ? await _client.next(_activeLoad!) : await _client.previous(_activeLoad!);
      }
      if (result.changed && result.active != null) {
        await _adoptPlaybackTransition(result);
      }
      return;
    }

    // Paused skip: compute neighbor in queue and start playback on that occurrence.
    if (_queueRows.isEmpty) return;
    final currentIdx = _selectedEntry == null
        ? 0
        : _queueRows.indexWhere((r) => r.entry == _selectedEntry);
    if (currentIdx < 0) return;
    int targetIdx = forward ? currentIdx + 1 : currentIdx - 1;
    if (targetIdx < 0 || targetIdx >= _queueRows.length) {
      if (_repeatMode == PlaybackRepeatMode.all) {
        targetIdx = (targetIdx + _queueRows.length) % _queueRows.length;
      } else {
        return;
      }
    }
    final played = await _withReattach(() => _client.play(_queueRows[targetIdx].entry));
    await _adoptPlaybackTransition(played);
  }

  // ---------------------------------------------------------------------------
  // Plugin management (ProviderHost + Blood API v1 settings.set)
  // ---------------------------------------------------------------------------

  Future<PluginStateResult> _readPluginState() {
    return _serialized(() async {
      try {
        _settingsSnapshot = await _withReattach(() => _client.getSettings());
        return PluginStateResult(state: _buildPluginCatalogState());
      } catch (error) {
        return PluginStateResult(problem: _mapPluginProblem(error));
      }
    });
  }

  Future<PluginStateResult> _completePluginFirstRun(bool installAll) {
    return _serialized(() async {
      try {
        final providers = _providers;
        if (providers != null && installAll) {
          for (final plugin in providers.status().plugins) {
            if (!plugin.active) {
              providers.activate(plugin.id);
            }
            await _withReattach(
              () => _client.setSettings(
                providerId: _bloodProviderNumericId(plugin.id),
                disabled: false,
              ),
            );
          }
          _settingsSnapshot = await _withReattach(() => _client.getSettings());
        }
        return PluginStateResult(state: _buildPluginCatalogState());
      } catch (error) {
        return PluginStateResult(problem: _mapPluginProblem(error));
      }
    });
  }

  Future<PluginStateResult> _setPluginCatalogSource(String? url) {
    return _readPluginState();
  }

  Future<CatalogCheckResult> _checkPluginCatalogUpdates() {
    return _serialized(() async {
      try {
        final state = _buildPluginCatalogState();
        final entries = [
          for (final p in state.plugins)
            CatalogEntry(
              id: p.id,
              name: p.name,
              version: p.version,
              contractVersion: p.contractVersion,
              universes: p.universes,
              capabilities: p.capabilities,
              installedVersion: p.version,
              updateAvailable: false,
            ),
        ];
        return CatalogCheckResult(entries: entries, state: state);
      } catch (error) {
        return CatalogCheckResult(problem: _mapPluginProblem(error));
      }
    });
  }

  Future<PluginActionResult> _setPluginEnabled(String pluginId, bool enabled) {
    return _serialized(() async {
      try {
        final providers = _providers;
        if (providers != null) {
          final status = providers.status();
          final plugin = status.pluginById(pluginId);
          if (plugin == null) {
            return PluginActionResult(problem: PluginProblem.notFound);
          }
          if (enabled && !plugin.active) {
            providers.activate(pluginId);
          } else if (!enabled && plugin.active) {
            providers.deactivate(pluginId);
          }
        }
        final updated = await _withReattach(
          () => _client.setSettings(
            providerId: _bloodProviderNumericId(pluginId),
            disabled: !enabled,
          ),
        );
        if (updated.settings case final snapshot?) {
          _settingsSnapshot = snapshot;
        } else {
          _settingsSnapshot = await _withReattach(() => _client.getSettings());
        }
        final state = _buildPluginCatalogState();
        PluginInfo? match;
        for (final p in state.plugins) {
          if (p.id == pluginId) {
            match = p;
            break;
          }
        }
        return PluginActionResult(plugin: match, state: state);
      } catch (error) {
        return PluginActionResult(problem: _mapPluginProblem(error));
      }
    });
  }

  PluginCatalogState _buildPluginCatalogState() {
    final providers = _providers;
    final disabled = _settingsSnapshot.disabledProviders.toSet();
    final infos = <PluginInfo>[];
    if (providers != null) {
      final status = providers.status();
      for (final p in status.plugins) {
        final optedOut = disabled.contains(_bloodProviderNumericId(p.id));
        infos.add(
          PluginInfo(
            id: p.id,
            name: p.name,
            version: p.version,
            contractVersion: '1',
            universes: const <String>['music'],
            capabilities: p.capabilities,
            enabled: !optedOut,
            active: p.active && !optedOut,
          ),
        );
      }
    }
    return PluginCatalogState(
      firstRunComplete: true,
      catalogUrl: 'builtin://vehicoule-blood',
      defaultCatalogUrl: 'builtin://vehicoule-blood',
      plugins: infos,
      pendingUpdateCount: 0,
    );
  }

  // ---------------------------------------------------------------------------
  // Static wire/domain mapping helpers
  // ---------------------------------------------------------------------------

  static String _repeatToWire(PlaybackRepeatMode mode) => switch (mode) {
    PlaybackRepeatMode.off => 'off',
    PlaybackRepeatMode.all => 'all',
    PlaybackRepeatMode.one => 'one',
  };

  static String _themeToWire(AppThemeMode mode) => switch (mode) {
    AppThemeMode.system => 'system',
    AppThemeMode.zinc => 'zinc',
    AppThemeMode.graphite => 'graphite',
  };

  static AppThemeMode _themeFromWire(String theme) => switch (theme) {
    'zinc' => AppThemeMode.zinc,
    'graphite' => AppThemeMode.graphite,
    _ => AppThemeMode.system,
  };

  static String _languageToWire(AppLanguageMode mode) => switch (mode) {
    AppLanguageMode.fr => 'fr',
    AppLanguageMode.en || AppLanguageMode.system => 'en',
  };

  static AppLanguageMode _languageFromWire(String language) {
    final lower = language.toLowerCase();
    if (lower == 'fr' || lower.startsWith('fr-')) return AppLanguageMode.fr;
    if (lower == 'en' || lower.startsWith('en-')) return AppLanguageMode.en;
    return AppLanguageMode.system;
  }

  static String _bloodProviderNumericId(String pluginId) {
    if (pluginId == ProviderHost.ytmPluginId) return '1';
    if (pluginId == ProviderHost.lrclibPluginId) return '2';
    final hash = _fnv1a53(pluginId);
    return '${100 + hash}';
  }

  /// Derives a canonical u64 decimal track ID string for a remote
  /// `(pluginId, providerId)` pair or validates an existing canonical u64 ID.
  static String deriveTrackId(String pluginId, String providerId) {
    final hash = _fnv1a53('$pluginId/$providerId');
    return '${100000 + hash}';
  }

  static int _fnv1a53(String input) {
    // 53-bit positive FNV-1a hash: deterministic, JS/Dart int-safe, valid u64.
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x1fffffffffffff;
    }
    return hash;
  }

  static bool _isCanonicalU64(String value) {
    if (value.isEmpty) return false;
    if (value.length > 1 && value.startsWith('0')) return false;
    for (final unit in value.codeUnits) {
      if (unit < 48 || unit > 57) return false;
    }
    return BigInt.tryParse(value) != null;
  }

  String _canonicalTrackId(String rawId) {
    if (_isCanonicalU64(rawId)) return rawId;
    final mapped = _remoteKeyToTrackId[rawId];
    if (mapped != null) return mapped;
    return deriveTrackId('local', rawId);
  }

  static PlaybackProblem _mapProblem(Object error) {
    if (error is BridgeTransportException || error is BridgeRetiredException) {
      return PlaybackProblem.disconnected;
    }
    if (error is BridgeFailedException) {
      return error.code == 'storage' ? PlaybackProblem.storage : PlaybackProblem.failed;
    }
    if (error is ProviderHostException) {
      _logProviderErrorDetail('playback', error.operation, error);
      if (error.code == ProviderHostException.offline) return PlaybackProblem.offline;
      if (error.isRateLimited || error.isCoolingDown) return PlaybackProblem.unavailable;
      if (error.isNotActive || error.isRevoked) return PlaybackProblem.unavailable;
    }
    return PlaybackProblem.failed;
  }

  /// Logs a [ProviderHostException] with full typed detail (`errorCode`,
  /// `providerCode`, `retryAfterMs`) for diagnostics. Shared across search,
  /// lyrics, and playback error paths so `rate_limited` + `retryAfterMs` are
  /// always visible in logs, never flattened into opaque errors.
  static void _logProviderErrorDetail(
    String context,
    String operation,
    ProviderHostException e,
  ) {
    final buffer = StringBuffer(
      '[BloodProvider] $context/$operation failed: code=${e.code}',
    );
    if (e.errorCode != null) buffer.write(' errorCode=${e.errorCode}');
    if (e.providerCode != null) buffer.write(' providerCode=${e.providerCode}');
    if (e.retryAfterMs != null) buffer.write(' retryAfterMs=${e.retryAfterMs}');
    if (e.message.isNotEmpty) buffer.write(' message=${e.message}');
    debugPrint(buffer.toString());
  }

  static PluginProblem _mapPluginProblem(Object error) {
    if (error is BridgeTransportException || error is BridgeRetiredException) {
      return PluginProblem.disconnected;
    }
    if (error is ProviderHostException) {
      if (error.code == ProviderHostException.offline) return PluginProblem.offline;
      if (error.code == ProviderHostException.timeout) return PluginProblem.timeout;
      if (error.isTampered || error.isEvicted) return PluginProblem.verificationFailed;
      if (error.code == ProviderHostException.unsupported) return PluginProblem.notFound;
    }
    return PluginProblem.failed;
  }

  static String _artistBucket(String artist) {
    final trimmed = artist.trim();
    if (trimmed.isEmpty) return '#';
    final first = trimmed[0].toUpperCase();
    final code = first.codeUnitAt(0);
    if (code >= 65 && code <= 90) return first;
    return '#';
  }
}

// -----------------------------------------------------------------------------
// BloodPlaybackApi (implements PlaybackApi)
// -----------------------------------------------------------------------------

final class _BloodPlaybackApi implements PlaybackApi {
  _BloodPlaybackApi(this._host);

  final BloodCoreHost _host;

  @override
  // ignore: non_constant_identifier_names
  BinaryMessenger? get pigeonVar_binaryMessenger => null;

  @override
  // ignore: non_constant_identifier_names
  String get pigeonVar_messageChannelSuffix => '';

  @override
  Future<PlaybackProblem?> send(PlaybackCommand command) => _host._handlePlaybackCommand(command);

  @override
  Future<PlaybackProblem?> sendQueue(QueueCommand command) => _host._handleQueueCommand(command);

  @override
  Future<QueueSnapshot?> queueSnapshot(int queueRevision, int libraryRevision) {
    return _host._serialized(() async {
      if (queueRevision != _host._queueRevision || libraryRevision != _host._libraryRevision) {
        return null;
      }
      try {
        await _host._refreshQueueFromHost();
        final entries = <QueueEntry>[];
        int? currentIndex;
        int? currentEntryId;
        for (var i = 0; i < _host._queueRows.length; i++) {
          final row = _host._queueRows[i];
          final entryId = _host._intIdForLoad(row.entry);
          entries.add(QueueEntry(entryId: entryId, track: _host._buildTrack(row.trackId)));
          if (_host._selectedEntry == row.entry) {
            currentIndex = i;
            currentEntryId = entryId;
          }
        }
        return QueueSnapshot(
          entries: entries,
          currentIndex: currentIndex,
          currentEntryId: currentEntryId,
          version: _host._queueRevision,
        );
      } catch (error) {
        return QueueSnapshot(
          entries: const <QueueEntry>[],
          version: _host._queueRevision,
          problem: BloodCoreHost._mapProblem(error),
        );
      }
    });
  }

  @override
  Future<MusicPage?> musicPage(int revision, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        await _host._refreshSavedLibraryFromHost();
        final allIds = _host._effectiveLibraryTrackIds();
        final start = offset.clamp(0, allIds.length);
        final end = limit <= 0 ? start : (start + limit).clamp(start, allIds.length);
        final tracks = [for (var i = start; i < end; i++) _host._buildTrack(allIds[i])];
        final likedCount = allIds.where(_host._favoriteTrackIds.contains).length;
        final albums = {for (final id in allIds) _host.metaForTrackId(id).albumId};
        final artists = {for (final id in allIds) _host.metaForTrackId(id).artistId};
        return MusicPage(
          tracks: tracks,
          overview: MusicOverview(
            savedTracks: allIds.length,
            likedTracks: likedCount,
            hasHistory: _host._history.isNotEmpty,
            hasAlbums: albums.isNotEmpty,
            hasArtists: artists.isNotEmpty,
          ),
        );
      } catch (error) {
        return MusicPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<MusicPage?> listeningPage(
    int revision,
    int offset,
    int limit,
    ListeningView view,
    String? excluded,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final source = <Track>[];
      if (view == ListeningView.history || view == ListeningView.shuffleHistory) {
        for (var i = 0; i < _host._history.length; i++) {
          final item = _host._history[i];
          if (excluded != null && item.trackId == excluded) continue;
          source.add(
            _host._buildTrack(
              item.trackId,
              listening: ListeningInfo(
                occurrence: i,
                startedAtMs: item.startedAtMs,
                plays: _host._playCounts[item.trackId] ?? 1,
              ),
            ),
          );
        }
      } else {
        final ranked = _host._playCounts.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        for (final entry in ranked) {
          if (excluded != null && entry.key == excluded) continue;
          source.add(_host._buildTrack(entry.key, listening: ListeningInfo(plays: entry.value)));
        }
      }
      final start = offset.clamp(0, source.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, source.length);
      return MusicPage(tracks: source.sublist(start, end));
    });
  }

  @override
  Future<DirectoryPage?> directoryPage(
    int revision,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final destinations = _buildDestinations(artists: artists, favoritesOnly: favoritesOnly);
      final buckets = artists
          ? ({for (final d in destinations) BloodCoreHost._artistBucket(d.title)}.toList()..sort())
          : null;
      final start = offset.clamp(0, destinations.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, destinations.length);
      return DirectoryPage(items: destinations.sublist(start, end), artistIndex: buckets);
    });
  }

  @override
  Future<DirectoryPage?> artistPage(
    int revision,
    String bucket,
    bool favoritesOnly,
    int offset,
    int limit,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final destinations = _buildDestinations(
        artists: true,
        favoritesOnly: favoritesOnly,
      ).where((d) => BloodCoreHost._artistBucket(d.title) == bucket.toUpperCase()).toList();
      final start = offset.clamp(0, destinations.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, destinations.length);
      return DirectoryPage(items: destinations.sublist(start, end));
    });
  }

  List<MusicDestination> _buildDestinations({required bool artists, required bool favoritesOnly}) {
    final ids = _host._effectiveLibraryTrackIds();
    final map = <String, MusicDestination>{};
    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      final destId = artists ? meta.artistId : meta.albumId;
      if (map.containsKey(destId)) continue;
      final liked = _host._destinationFavorites[destId] ?? false;
      if (favoritesOnly && !liked) continue;
      map[destId] = MusicDestination(
        id: destId,
        title: artists ? meta.artist : meta.album,
        artist: artists,
        liked: liked,
        subtitle: artists ? null : meta.artist,
        artworkAsset: meta.artworkAsset,
      );
    }
    final list = map.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  List<BloodTrackMeta> _tracksForParent(String parentId) {
    final ids = _host._effectiveLibraryTrackIds();
    final matched = <BloodTrackMeta>[];
    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      if (meta.albumId == parentId || meta.artistId == parentId) {
        matched.add(meta);
      }
    }
    matched.sort((a, b) {
      final d = a.discNumber.compareTo(b.discNumber);
      if (d != 0) return d;
      return a.trackNumber.compareTo(b.trackNumber);
    });
    return matched;
  }

  @override
  Future<MusicPage?> detailPage(int revision, String parentId, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId);
      final discs = ({for (final m in matched) m.discNumber}.toList()..sort());
      final start = offset.clamp(0, matched.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, matched.length);
      return MusicPage(
        tracks: [
          for (var i = start; i < end; i++) _host._buildTrack(matched[i].id, parentId: parentId),
        ],
        discs: discs.length > 1 ? discs : null,
      );
    });
  }

  @override
  Future<MusicPage?> discPage(int revision, String parentId, int disc, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId).where((m) => m.discNumber == disc).toList();
      final start = offset.clamp(0, matched.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, matched.length);
      return MusicPage(
        tracks: [
          for (var i = start; i < end; i++) _host._buildTrack(matched[i].id, parentId: parentId),
        ],
      );
    });
  }

  @override
  Future<MusicPage?> shuffleDetail(int revision, String parentId, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId)
          .where((m) => excluded == null || m.id != excluded)
          .toList();
      return MusicPage(
        tracks: [for (final m in matched) _host._buildTrack(m.id, parentId: parentId)],
      );
    });
  }

  @override
  Future<MusicPage?> shuffleDisc(int revision, String parentId, int disc, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId)
          .where((m) => m.discNumber == disc && (excluded == null || m.id != excluded))
          .toList();
      return MusicPage(
        tracks: [for (final m in matched) _host._buildTrack(m.id, parentId: parentId)],
      );
    });
  }

  @override
  Future<PlaybackProblem?> favoriteDestination(int revision, String id, bool liked) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return PlaybackProblem.failed;
      _host._destinationFavorites[id] = liked;
      if (id.startsWith('album:')) {
        final numeric = BloodCoreHost.deriveTrackId('album', id);
        try {
          await _host._withReattach(
            () => _host._client.setFavorite(ItemRef('album', numeric), liked),
          );
        } catch (_) {
          // Keep destination favorite resilient even if album item is local-only.
        }
      }
      _host._libraryRevision++;
      _host._publishPlayerSnapshot();
      return null;
    });
  }

  @override
  Future<PlaylistDirectory?> playlists(int revision, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistList());
        final all = list.playlists;
        final start = offset.clamp(0, all.length);
        final end = limit <= 0 ? start : (start + limit).clamp(start, all.length);
        return PlaylistDirectory(
          items: [
            for (var i = start; i < end; i++)
              MusicPlaylist(
                id: all[i].id,
                title: all[i].name,
                version: all[i].revision,
                count: int.tryParse(all[i].count) ?? 0,
              ),
          ],
        );
      } catch (error) {
        return PlaylistDirectory(
          items: const <MusicPlaylist>[],
          problem: BloodCoreHost._mapProblem(error),
        );
      }
    });
  }

  @override
  Future<PlaylistPage?> playlistPage(int revision, String id, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistList());
        PlaylistSummary? summary;
        for (final p in list.playlists) {
          if (p.id == id) {
            summary = p;
            break;
          }
        }
        if (summary == null) {
          return PlaylistPage(tracks: const <Track>[], problem: PlaybackProblem.unavailable);
        }
        final page = await _host._withReattach(
          () => _host._client.playlistPage(
            playlist: summary!.id,
            revision: summary.revision,
            start: '${offset < 0 ? 0 : offset}',
            limit: '${limit <= 0 ? 50 : limit}',
          ),
        );
        return PlaylistPage(
          playlist: MusicPlaylist(
            id: summary.id,
            title: summary.name,
            version: summary.revision,
            count: int.tryParse(summary.count) ?? page.rows.length,
          ),
          tracks: [
            for (final row in page.rows) _host._buildTrack(row.trackId, playlistId: summary.id),
          ],
        );
      } catch (error) {
        return PlaylistPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<MusicPage?> playlistCandidates(int revision, int offset, int limit) =>
      musicPage(revision, offset, limit);

  @override
  Future<MusicPage?> shufflePlaylist(int revision, String id, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistList());
        PlaylistSummary? summary;
        for (final p in list.playlists) {
          if (p.id == id) {
            summary = p;
            break;
          }
        }
        if (summary == null) {
          return MusicPage(tracks: const <Track>[], problem: PlaybackProblem.unavailable);
        }
        final page = await _host._withReattach(
          () => _host._client.playlistPage(
            playlist: summary!.id,
            revision: summary.revision,
            start: '0',
            limit: '500',
          ),
        );
        return MusicPage(
          tracks: [
            for (final row in page.rows)
              if (excluded == null || row.trackId != excluded)
                _host._buildTrack(row.trackId, playlistId: summary.id),
          ],
        );
      } catch (error) {
        return MusicPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<PlaylistResult?> editPlaylist(int revision, PlaylistEdit edit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) {
        return PlaylistResult(stale: true);
      }
      try {
        switch (edit.action) {
          case PlaylistAction.create:
            final created = await _host._withReattach(
              () => _host._client.createPlaylist(edit.title ?? ''),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: created.playlist);
          case PlaylistAction.rename:
            final id = edit.id;
            final version = edit.version;
            final title = edit.title;
            if (id == null || version == null || title == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            await _host._withReattach(
              () => _host._client.renamePlaylist(playlist: id, name: title, revision: version),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.append:
            final id = edit.id;
            final version = edit.version;
            final trackId = edit.trackId;
            if (id == null || version == null || trackId == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            await _host._withReattach(
              () => _host._client.addPlaylistTrack(
                playlist: id,
                trackId: _host._canonicalTrackId(trackId),
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.remove:
            final id = edit.id;
            final version = edit.version;
            final position = edit.position;
            if (id == null || version == null || position == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            final page = await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '500',
              ),
            );
            if (position < 0 || position >= page.rows.length) {
              return PlaylistResult(stale: true);
            }
            await _host._withReattach(
              () => _host._client.removePlaylistEntry(
                playlist: id,
                entry: page.rows[position].entry,
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.move:
            final id = edit.id;
            final version = edit.version;
            final position = edit.position;
            final target = edit.target;
            if (id == null || version == null || position == null || target == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            final page = await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '500',
              ),
            );
            if (position < 0 || position >= page.rows.length) {
              return PlaylistResult(stale: true);
            }
            final moving = page.rows[position].entry;
            final remaining = [
              for (var i = 0; i < page.rows.length; i++)
                if (i != position) page.rows[i].entry,
            ];
            final clampedTarget = target.clamp(0, remaining.length);
            final before = clampedTarget < remaining.length ? remaining[clampedTarget] : null;
            await _host._withReattach(
              () => _host._client.movePlaylistEntry(
                playlist: id,
                entry: moving,
                before: before,
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.delete:
            final id = edit.id;
            final version = edit.version;
            if (id == null || version == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            // Verify revision freshness before surfacing unavailable for Blood API v1.
            await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '1',
              ),
            );
            return PlaylistResult(stale: false, problem: PlaybackProblem.unavailable);
        }
      } on BridgeRefusedException catch (error) {
        if (error.refusal == 'stale_revision' || error.refusal == 'missing_playlist') {
          return PlaylistResult(stale: true);
        }
        return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
      } catch (error) {
        return PlaylistResult(stale: false, problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<LyricsResult?> fetchLyrics(String mediaId) {
    return _host._serialized(() async {
      final providers = _host._providers;
      if (providers == null) {
        return LyricsResult(status: LyricsStatus.unavailable);
      }
      final status = providers.status();
      final lrclib = status.pluginById(ProviderHost.lrclibPluginId);
      if (lrclib == null || !lrclib.active) {
        return LyricsResult(status: LyricsStatus.unavailable);
      }
      final meta = _host.metaForTrackId(_host._canonicalTrackId(mediaId));
      try {
        final result = providers.lyrics(
          ProviderHost.lrclibPluginId,
          title: meta.title,
          artist: meta.artist,
          album: meta.album,
          durationMs: meta.durationMs,
        );
        if (result.instrumental) {
          return LyricsResult(status: LyricsStatus.instrumental);
        }
        if (result.hasSyncedLyrics || result.hasPlainLyrics) {
          return LyricsResult(
            status: LyricsStatus.text,
            plain: result.plainLyrics,
            synced: result.syncedLyrics,
          );
        }
        return LyricsResult(status: LyricsStatus.unavailable);
      } on ProviderHostException catch (error) {
        // Surface typed error detail in diagnostics; never flatten rate_limited
        // + retryAfterMs into a generic failure silently.
        BloodCoreHost._logProviderErrorDetail('fetchLyrics', error.operation, error);
        if (error.code == ProviderHostException.offline) {
          return LyricsResult(status: LyricsStatus.offline);
        }
        if (error.errorCode == 'no_match') {
          return LyricsResult(status: LyricsStatus.unavailable);
        }
        if (error.isRateLimited || error.isCoolingDown) {
          return LyricsResult(status: LyricsStatus.failed);
        }
        if (error.isNotActive ||
            error.isRevoked ||
            error.code == ProviderHostException.policyDenied ||
            error.code == ProviderHostException.unsupported) {
          return LyricsResult(status: LyricsStatus.unavailable);
        }
        return LyricsResult(status: LyricsStatus.failed);
      } catch (e) {
        debugPrint('[BloodLyrics] fetchLyrics unexpected error: $e');
        return LyricsResult(status: LyricsStatus.failed);
      }
    });
  }

  @override
  Future<AppSettingsResult?> appSettings() {
    return _host._serialized(() async {
      try {
        final snapshot = await _host._withReattach(() => _host._client.getSettings());
        _host._settingsSnapshot = snapshot;
        return AppSettingsResult(
          settings: AppSettings(
            theme: BloodCoreHost._themeFromWire(snapshot.theme),
            language: BloodCoreHost._languageFromWire(snapshot.language),
          ),
        );
      } catch (error) {
        return AppSettingsResult(problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<AppSettingsResult?> updateAppSettings(AppSettings settings) {
    return _host._serialized(() async {
      try {
        final wireTheme = BloodCoreHost._themeToWire(settings.theme);
        final wireLang = BloodCoreHost._languageToWire(settings.language);
        final result = await _host._withReattach(
          () => _host._client.setSettings(theme: wireTheme, language: wireLang),
        );
        final SettingsSnapshot effective =
            result.settings ?? await _host._withReattach(() => _host._client.getSettings());
        _host._settingsSnapshot = effective;
        return AppSettingsResult(
          settings: AppSettings(
            theme: BloodCoreHost._themeFromWire(effective.theme),
            language: BloodCoreHost._languageFromWire(effective.language),
          ),
        );
      } catch (error) {
        return AppSettingsResult(problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<FolderPage?> localFolders(int revision, int offset, int limit) async {
    if (revision != _host._libraryRevision) return null;
    return FolderPage(items: const <LocalFolder>[]);
  }

  @override
  Future<MusicPage?> localTracks(int revision, String? folderId, int offset, int limit) async {
    if (revision != _host._libraryRevision) return null;
    return MusicPage(tracks: const <Track>[]);
  }

  @override
  Future<OfflinePage?> offlinePage(int revision, bool transfers, int offset, int limit) async {
    if (revision != _host._libraryRevision) return null;
    return OfflinePage(items: const <OfflineEntry>[]);
  }

  @override
  Future<PlaybackProblem?> manageDownload(
    int revision,
    String id,
    String version,
    OfflineAction action,
  ) async {
    if (revision != _host._libraryRevision) return PlaybackProblem.failed;
    return PlaybackProblem.unavailable;
  }
}

// -----------------------------------------------------------------------------
// BloodSearchBackend (implements SearchBackend)
// -----------------------------------------------------------------------------

final class _BloodSearchBackend implements SearchBackend {
  _BloodSearchBackend(this._host);

  final BloodCoreHost _host;
  int _searchEpoch = 0;

  @override
  Future<void> cancelSearch() async {
    _searchEpoch++;
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    final epoch = ++_searchEpoch;
    final trimmed = query.trim();
    if (trimmed.isEmpty || universe != SearchUniverse.music) {
      return SearchResponse(query: query);
    }
    final hits = await _matchLocal(trimmed, kind);
    if (epoch != _searchEpoch) return SearchResponse(query: query);
    return SearchResponse(query: query, localHits: hits);
  }

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async {
    final epoch = ++_searchEpoch;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return SearchResponse(query: query);

    final localHits = universe == SearchUniverse.music
        ? await _matchLocal(trimmed, kind)
        : const <SearchHitItem>[];
    final remoteHits = <SearchHitItem>[];
    final lyricMatches = <SearchLyricMatch>[];
    final failedProviders = <String>[];

    final providers = _host._providers;
    if (universe == SearchUniverse.music && providers != null) {
      final status = providers.status();
      if (kind != SearchKind.lyrics) {
        final searchKind = _toProviderKind(kind);
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active || !plugin.capabilities.contains('search')) continue;
          try {
            final res = providers.search(
              plugin.id,
              query: trimmed,
              kind: searchKind,
              limit: 20,
              universe: 'music',
            );
            for (final item in res.items) {
              final mappedKind = _fromProviderKind(item.kind);
              if (kind != SearchKind.all && kind != SearchKind.lyrics && mappedKind != kind) {
                continue;
              }
              final key = '${item.pluginId}/${item.providerId}';
              _host._remoteSearchItems[key] = item;
              final trackId = BloodCoreHost.deriveTrackId(item.pluginId, item.providerId);
              final artistLine = item.artists.isEmpty ? plugin.name : item.artists.join(', ');
              final albumTitle = item.album ?? item.title;
              _host.registerTrackMeta(
                BloodTrackMeta(
                  id: trackId,
                  title: item.title,
                  artist: artistLine,
                  album: albumTitle,
                  albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, albumTitle)}',
                  artistId: 'artist:${BloodCoreHost.deriveTrackId(item.pluginId, artistLine)}',
                  durationMs: item.durationMs ?? 210000,
                  artworkAsset: item.artworkAsset,
                  pluginId: item.pluginId,
                  providerId: item.providerId,
                ),
              );
              remoteHits.add(
                SearchHitItem(
                  id: trackId,
                  providerId: item.providerId,
                  pluginId: item.pluginId,
                  providerName: plugin.name,
                  kind: mappedKind,
                  title: item.title,
                  subtitle: artistLine,
                  artists: artistLine,
                  album: item.album ?? '',
                  durationMs: item.durationMs,
                  artworkAsset: item.artworkAsset,
                  isLocal: false,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            // Treat unsupported non-track scopes as a capability gap, not a provider outage.
            final isKindGap =
                e.code == ProviderHostException.unsupported &&
                searchKind != null &&
                searchKind != 'tracks';
            if (!isKindGap) {
              failedProviders.add(plugin.name);
              BloodCoreHost._logProviderErrorDetail('search', plugin.id, e);
            }
          } catch (e) {
            failedProviders.add(plugin.name);
            debugPrint('[BloodSearch] provider ${plugin.id} search unexpected error: $e');
          }
        }
      }

      // --- Lyrics kind: dedicated lyricsSearch ABI with graceful fallback ---
      if (kind == SearchKind.lyrics) {
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active) continue;

          // Prefer `vcp_lyrics_search` (find tracks by lyric line) on every
          // active plugin — the native host rejects unsupported ones. Fall back
          // to legacy `vcp_lyrics` fetch ONLY when the symbol is missing from
          // an older dylib or the provider reports `unsupported_format`.
          var handled = false;
          try {
            final res = providers.lyricsSearch(
              plugin.id,
              lyricQuery: trimmed,
              limit: 20,
            );
            for (final candidate in res.candidates) {
              final artistLine = candidate.artists.isEmpty
                  ? plugin.name
                  : candidate.artists.join(', ');
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: candidate.providerId,
                  title: candidate.title,
                  artists: artistLine,
                  album: candidate.album ?? '',
                  durationMs: candidate.durationMs,
                ),
              );
            }
            handled = true;
          } on ProviderHostException catch (e) {
            final symbolMissing =
                e.code == ProviderHostException.unsupported &&
                e.operation == 'lyricsSearch';
            final unsupportedFormat = e.errorCode == 'unsupported_format';
            if (!symbolMissing && !unsupportedFormat) {
              // Real failure (rate_limited, offline, …): surface it, never
              // silently swallow into an empty result.
              if (!_isNoMatch(e)) {
                failedProviders.add(plugin.name);
              }
              BloodCoreHost._logProviderErrorDetail('lyricsSearch', plugin.id, e);
              continue;
            }
            BloodCoreHost._logProviderErrorDetail('lyricsSearch(fallback)', plugin.id, e);
            // Fall through to legacy lyrics() fetch below.
          } catch (e) {
            failedProviders.add(plugin.name);
            debugPrint('[BloodSearch] provider ${plugin.id} lyricsSearch unexpected: $e');
            continue;
          }
          if (handled) continue;

          // Fallback: legacy per-track lyrics fetch (older dylib or
          // unsupported_format from lyricsSearch).
          if (!plugin.capabilities.contains('lyrics')) continue;
          try {
            final res = providers.lyrics(
              plugin.id,
              title: trimmed,
              artist: trimmed,
            );
            if (!res.instrumental && (res.hasSyncedLyrics || res.hasPlainLyrics)) {
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: res.providerId,
                  title: res.trackName.isNotEmpty ? res.trackName : trimmed,
                  artists: res.artistName.isNotEmpty ? res.artistName : trimmed,
                  album: res.albumName ?? '',
                  durationMs: res.durationMs,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            if (!_isNoMatch(e)) {
              failedProviders.add(plugin.name);
            }
            BloodCoreHost._logProviderErrorDetail('lyrics', plugin.id, e);
          } catch (e) {
            debugPrint('[BloodSearch] provider ${plugin.id} lyrics unexpected: $e');
          }
        }
      } else if (includeLyrics) {
        // --- Lyrics enrichment for non-lyrics kinds: legacy fetch only ---
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active || !plugin.capabilities.contains('lyrics')) continue;
          try {
            final seed = remoteHits.isNotEmpty
                ? remoteHits.first
                : (localHits.isNotEmpty ? localHits.first : null);
            final lyricsTitle = seed?.title ?? trimmed;
            final lyricsArtist = seed != null && seed.artists.isNotEmpty ? seed.artists : trimmed;
            final res = providers.lyrics(
              plugin.id,
              title: lyricsTitle,
              artist: lyricsArtist,
              album: seed != null && seed.album.isNotEmpty ? seed.album : null,
              durationMs: seed?.durationMs,
            );
            if (!res.instrumental && (res.hasSyncedLyrics || res.hasPlainLyrics)) {
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: res.providerId,
                  title: res.trackName.isNotEmpty ? res.trackName : lyricsTitle,
                  artists: res.artistName.isNotEmpty ? res.artistName : lyricsArtist,
                  album: res.albumName ?? '',
                  durationMs: res.durationMs,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            // Lyrics enrichment is optional; omit on no_match, but surface
            // rate_limited/offline so the user sees why results are missing.
            if (!_isNoMatch(e)) {
              failedProviders.add(plugin.name);
            }
            BloodCoreHost._logProviderErrorDetail('lyrics', plugin.id, e);
          } catch (e) {
            debugPrint('[BloodSearch] provider ${plugin.id} lyrics unexpected: $e');
          }
        }
      }
    }

    if (epoch != _searchEpoch) return SearchResponse(query: query);
    return SearchResponse(
      query: query,
      localHits: localHits,
      remoteHits: remoteHits,
      lyricMatches: lyricMatches,
      failedProviders: failedProviders,
    );
  }

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) {
    return _host._serialized(() async {
      try {
        final trackId = hit.pluginId.isNotEmpty && hit.providerId.isNotEmpty
            ? BloodCoreHost.deriveTrackId(hit.pluginId, hit.providerId)
            : _host._canonicalTrackId(hit.id);
        final artist = hit.artists.isNotEmpty
            ? hit.artists
            : (hit.subtitle.isNotEmpty ? hit.subtitle : 'Unknown Artist');
        final album = hit.album.isNotEmpty ? hit.album : hit.title;
        _host.registerTrackMeta(
          BloodTrackMeta(
            id: trackId,
            title: hit.title,
            artist: artist,
            album: album,
            albumId: 'album:${BloodCoreHost.deriveTrackId(hit.pluginId, album)}',
            artistId: 'artist:${BloodCoreHost.deriveTrackId(hit.pluginId, artist)}',
            durationMs: hit.durationMs ?? 210000,
            artworkAsset: hit.artworkAsset,
            explicit: hit.explicit,
            pluginId: hit.pluginId.isEmpty ? null : hit.pluginId,
            providerId: hit.providerId.isEmpty ? null : hit.providerId,
          ),
        );
        await _host._withReattach(() => _host._client.setSaved(ItemRef('track', trackId), true));
        await _host._refreshSavedLibraryFromHost();
        _host._libraryRevision++;
        _host._homeVersion++;
        _host._publishPlayerSnapshot();
        _host._emit(HomeChanged(version: _host._homeVersion));
        return SaveSearchHitResult(savedId: trackId);
      } on BridgeTransportException {
        return const SaveSearchHitResult(problem: SearchProblem.disconnected);
      } catch (_) {
        return const SaveSearchHitResult(problem: SearchProblem.storage);
      }
    });
  }

  Future<List<SearchHitItem>> _matchLocal(String query, SearchKind kind) async {
    final needle = query.toLowerCase();
    final hits = <SearchHitItem>[];
    final seenAlbums = <String>{};
    final seenArtists = <String>{};
    final ids = _host._effectiveLibraryTrackIds();

    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      if (kind == SearchKind.all || kind == SearchKind.tracks) {
        if (meta.title.toLowerCase().contains(needle) ||
            meta.artist.toLowerCase().contains(needle) ||
            meta.album.toLowerCase().contains(needle)) {
          hits.add(
            SearchHitItem(
              id: meta.id,
              providerId: '',
              pluginId: '',
              providerName: 'Library',
              kind: SearchKind.tracks,
              title: meta.title,
              subtitle: meta.artist,
              artists: meta.artist,
              album: meta.album,
              durationMs: meta.durationMs,
              artworkAsset: meta.artworkAsset,
              explicit: meta.explicit,
              isLocal: true,
            ),
          );
        }
      }
      if ((kind == SearchKind.all || kind == SearchKind.albums) &&
          seenAlbums.add(meta.albumId) &&
          (meta.album.toLowerCase().contains(needle) ||
              meta.artist.toLowerCase().contains(needle))) {
        hits.add(
          SearchHitItem(
            id: meta.albumId,
            providerId: '',
            pluginId: '',
            providerName: 'Library',
            kind: SearchKind.albums,
            title: meta.album,
            subtitle: meta.artist,
            artists: meta.artist,
            album: meta.album,
            artworkAsset: meta.artworkAsset,
            isLocal: true,
          ),
        );
      }
      if ((kind == SearchKind.all || kind == SearchKind.artists) &&
          seenArtists.add(meta.artistId) &&
          meta.artist.toLowerCase().contains(needle)) {
        hits.add(
          SearchHitItem(
            id: meta.artistId,
            providerId: '',
            pluginId: '',
            providerName: 'Library',
            kind: SearchKind.artists,
            title: meta.artist,
            artists: meta.artist,
            isLocal: true,
          ),
        );
      }
    }
    if (kind == SearchKind.all || kind == SearchKind.playlists) {
      try {
        final list = await _host._withReattach(() => _host._client.playlistList());
        for (final p in list.playlists) {
          if (p.name.toLowerCase().contains(needle)) {
            hits.add(
              SearchHitItem(
                id: p.id,
                providerId: '',
                pluginId: '',
                providerName: 'Library',
                kind: SearchKind.playlists,
                title: p.name,
                isLocal: true,
              ),
            );
          }
        }
      } catch (_) {
        // Local playlist lookup is best-effort; return matched tracks/albums/artists.
      }
    }
    return hits;
  }

  static String? _toProviderKind(SearchKind kind) => switch (kind) {
    SearchKind.all => null,
    SearchKind.albums => 'albums',
    SearchKind.artists => 'artists',
    SearchKind.playlists => 'playlists',
    SearchKind.tracks || SearchKind.lyrics => 'tracks',
  };

  static SearchKind _fromProviderKind(String kind) => switch (kind) {
    'album' || 'albums' => SearchKind.albums,
    'artist' || 'artists' => SearchKind.artists,
    'playlist' || 'playlists' => SearchKind.playlists,
    _ => SearchKind.tracks,
  };

  /// Returns true when [e] represents a legitimate "no results" domain response
  /// (`no_match` errorCode) rather than a provider failure. These must not be
  /// surfaced as provider outages in [SearchResponse.failedProviders].
  static bool _isNoMatch(ProviderHostException e) => e.errorCode == 'no_match';
}

// -----------------------------------------------------------------------------
// BloodHomeGateway & BloodExploreGateway
// -----------------------------------------------------------------------------

final class _BloodHomeGateway implements HomeCatalogGateway {
  _BloodHomeGateway(this._host);

  final BloodCoreHost _host;

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() async {
    final ids = _host._effectiveLibraryTrackIds();
    final resume = <Track>[];
    final seen = <String>{};
    for (final entry in _host._history) {
      if (seen.add(entry.trackId)) resume.add(_host._buildTrack(entry.trackId));
      if (resume.length >= 8) break;
    }
    for (final row in _host._queueRows) {
      if (seen.add(row.trackId)) resume.add(_host._buildTrack(row.trackId));
      if (resume.length >= 8) break;
    }
    for (final id in ids) {
      if (seen.add(id)) resume.add(_host._buildTrack(id));
      if (resume.length >= 8) break;
    }
    final randomPick = ids.isNotEmpty ? _host._buildTrack(ids.first) : null;
    return HomeSnapshotData(
      version: _host._homeVersion,
      resumeItems: List<Track>.unmodifiable(resume),
      randomPick: randomPick,
      shelves: _host._cachedHomeShelves,
    );
  }

  @override
  Future<HomeSnapshotData?> refreshHome() async {
    final providers = _host._providers;
    if (providers == null) return readHomeSnapshot();
    final status = providers.status();
    final shelves = <AttributedHomeShelf>[];
    for (final plugin in status.plugins) {
      if (!plugin.active) continue;
      final catalog = await _host._fetchCatalogHomeAsync(plugin.id, universe: 'music');
      if (catalog != null && catalog.shelves.isNotEmpty) {
        for (var i = 0; i < catalog.shelves.length; i++) {
          final shelf = catalog.shelves[i];
          if (shelf.items.isEmpty) continue;
          final items = <HomeShelfItem>[];
          for (final item in shelf.items) {
            final itemKind = HomeItemKind.tryParse(item.kind) ?? HomeItemKind.track;
            if (itemKind == HomeItemKind.track) {
              final trackId = BloodCoreHost.deriveTrackId(item.pluginId, item.providerId);
              final artist = item.subtitle?.isNotEmpty == true ? item.subtitle! : plugin.name;
              _host.registerTrackMeta(
                BloodTrackMeta(
                  id: trackId,
                  title: item.title,
                  artist: artist,
                  album: item.title,
                  albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, item.title)}',
                  artistId: 'artist:${BloodCoreHost.deriveTrackId(item.pluginId, artist)}',
                  durationMs: 210000,
                  artworkAsset: item.artworkAsset,
                  explicit: item.explicit ?? false,
                  pluginId: item.pluginId,
                  providerId: item.providerId,
                ),
              );
            }
            items.add(
              HomeShelfItem(
                pluginId: item.pluginId,
                providerId: item.providerId,
                kind: itemKind,
                title: item.title,
                subtitle: item.subtitle,
                artworkAsset: item.artworkAsset,
                explicit: item.explicit ?? false,
              ),
            );
          }
          shelves.add(
            AttributedHomeShelf(
              id: shelf.id ?? 'shelf:${plugin.id}:$i',
              pluginId: plugin.id,
              providerName: plugin.name,
              title: shelf.title,
              subtitle: shelf.subtitle,
              items: List<HomeShelfItem>.unmodifiable(items),
            ),
          );
        }
        continue;
      }
      // Plugins without catalog_home contribute no shelves; empty stays empty.
    }
    _host._cachedHomeShelves = List<AttributedHomeShelf>.unmodifiable(shelves);
    _host._homeVersion++;
    return readHomeSnapshot();
  }

  @override
  Future<ShelfDetailData?> loadShelfDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final remote = await _host._fetchCatalogDetailAsync(pluginId, providerId, kind);
    if (remote != null) {
      return ShelfDetailData(
        pluginId: remote.pluginId,
        providerId: remote.providerId,
        providerName: remote.providerName,
        kind: kind,
        title: remote.title,
        subtitle: remote.subtitle,
        artworkAsset: remote.artworkAsset,
        tracks: [
          for (final t in remote.tracks)
            HomeShelfItem(
              pluginId: t.pluginId,
              providerId: t.providerId,
              kind: HomeItemKind.track,
              title: t.title,
              subtitle: t.subtitle,
              artworkAsset: t.artworkAsset,
              explicit: t.explicit,
            ),
        ],
      );
    }
    final matching = _host._catalog.values
        .where(
          (m) => m.albumId == providerId || m.artistId == providerId || m.providerId == providerId,
        )
        .toList();
    if (matching.isEmpty) return null;
    final first = matching.first;
    return ShelfDetailData(
      pluginId: pluginId,
      providerId: providerId,
      providerName: pluginId.isEmpty ? 'Library' : pluginId,
      kind: kind,
      title: kind == HomeItemKind.artist ? first.artist : first.album,
      subtitle: first.artist,
      artworkAsset: first.artworkAsset,
      tracks: [
        for (final m in matching)
          HomeShelfItem(
            pluginId: m.pluginId ?? pluginId,
            providerId: m.providerId ?? m.id,
            kind: HomeItemKind.track,
            title: m.title,
            subtitle: m.artist,
            artworkAsset: m.artworkAsset,
            explicit: m.explicit,
          ),
      ],
    );
  }

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) async {
    final trackId = item.pluginId.isNotEmpty && item.providerId.isNotEmpty
        ? BloodCoreHost.deriveTrackId(item.pluginId, item.providerId)
        : _host._canonicalTrackId(item.providerId);
    if (!_host._catalog.containsKey(trackId)) {
      _host.registerTrackMeta(
        BloodTrackMeta(
          id: trackId,
          title: item.title,
          artist: item.subtitle ?? 'Unknown Artist',
          album: item.title,
          albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, item.title)}',
          artistId:
              'artist:${BloodCoreHost.deriveTrackId(item.pluginId, item.subtitle ?? 'artist')}',
          durationMs: 210000,
          artworkAsset: item.artworkAsset,
          explicit: item.explicit,
          pluginId: item.pluginId.isEmpty ? null : item.pluginId,
          providerId: item.providerId.isEmpty ? null : item.providerId,
        ),
      );
    }
    final problem = await _host._handlePlaybackCommand(
      PlaybackCommand(action: PlaybackAction.start, mediaId: trackId, playing: false, liked: false),
    );
    return problem?.name;
  }
}

final class _BloodExploreGateway implements HostExploreCatalogGateway {
  _BloodExploreGateway(this._host);

  final BloodCoreHost _host;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async {
    final shelves = <HostCatalogShelf>[];
    // Only surface real user-saved library tracks as "Featured Tracks".
    // Seed catalog fallback is intentionally excluded: Explore must never
    // present demo seed data as the user's real library.
    final ids = _host._savedTrackOrder;
    if (ids.isNotEmpty) {
      shelves.add(
        HostCatalogShelf(
          pluginId: 'blood.library',
          providerId: 'shelf:library',
          providerName: 'Library',
          title: 'Featured Tracks',
          items: [
            for (final id in ids)
              () {
                final m = _host.metaForTrackId(id);
                return HostCatalogItem(
                  pluginId: m.pluginId ?? 'blood.library',
                  providerId: m.providerId ?? m.id,
                  providerName: 'Library',
                  title: m.title,
                  kind: HostCatalogItemKind.track,
                  subtitle: m.artist,
                  artworkAsset: m.artworkAsset,
                  explicit: m.explicit,
                );
              }(),
          ],
        ),
      );
    }
    final providers = _host._providers;
    if (providers != null) {
      final status = providers.status();
      for (final plugin in status.plugins) {
        if (!plugin.active) continue;
        final catalog = await _host._fetchCatalogHomeAsync(plugin.id, universe: 'music');
        if (catalog != null && catalog.shelves.isNotEmpty) {
          for (var i = 0; i < catalog.shelves.length; i++) {
            final shelf = catalog.shelves[i];
            if (shelf.items.isEmpty) continue;
            shelves.add(
              HostCatalogShelf(
                pluginId: plugin.id,
                providerId: shelf.id ?? 'shelf:${plugin.id}:$i',
                providerName: plugin.name,
                title: shelf.title,
                subtitle: shelf.subtitle,
                items: [
                  for (final item in shelf.items)
                    HostCatalogItem(
                      pluginId: item.pluginId,
                      providerId: item.providerId,
                      providerName: plugin.name,
                      title: item.title,
                      kind: switch (item.kind) {
                        'album' => HostCatalogItemKind.album,
                        'artist' => HostCatalogItemKind.artist,
                        'playlist' => HostCatalogItemKind.playlist,
                        _ => HostCatalogItemKind.track,
                      },
                      subtitle: item.subtitle,
                      artworkAsset: item.artworkAsset,
                      explicit: item.explicit ?? false,
                    ),
                ],
              ),
            );
          }
        }
        // Plugins without catalog_home contribute no shelves; empty stays empty.
      }
    }
    return List<HostCatalogShelf>.unmodifiable(shelves);
  }

  @override
  Future<List<HostCatalogShelf>> loadCatalogExplore() => _loadNavShelves(
    (pluginId) async => (await _host._fetchCatalogExploreAsync(pluginId)).shelves,
  );

  @override
  Future<List<HostCatalogShelf>> loadCatalogMoodsGenres() => _loadNavShelves(
    (pluginId) async => (await _host._fetchCatalogMoodsGenresAsync(pluginId)).shelves,
  );

  /// Fetches wire-1.2 browse shelves (Explore or Moods & Genres) from every
  /// active plugin, preserving real navigation buttons on the mapped shelves.
  ///
  /// Plugins or dylibs without wire-1.2 support (optional symbol missing →
  /// `unsupported`, or plugin-emitted `unsupported_format`) are absorbed
  /// silently and contribute no shelves — never fake fallback content.
  /// `rate_limited` and other domain errors propagate with typed detail.
  Future<List<HostCatalogShelf>> _loadNavShelves(
    Future<List<ProviderCatalogShelf>> Function(String pluginId) fetch,
  ) async {
    final providers = _host._providers;
    if (providers == null) return const <HostCatalogShelf>[];
    final status = providers.status();
    final shelves = <HostCatalogShelf>[];
    for (final plugin in status.plugins) {
      if (!plugin.active) continue;
      try {
        shelves.addAll(_mapNavShelves(plugin, plugin.id, await fetch(plugin.id)));
      } on ProviderHostException catch (e) {
        if (_isUnsupportedV12(e)) continue;
        rethrow;
      }
    }
    return List<HostCatalogShelf>.unmodifiable(shelves);
  }

  @override
  Future<HostCatalogCategoryPage?> loadCatalogCategory(
    String pluginId,
    String params, {
    String? continuation,
  }) async {
    if (params.isEmpty) return null;
    final providers = _host._providers;
    if (providers == null) return null;
    final plugin = providers.status().pluginById(pluginId);
    try {
      final result = await _host._fetchCatalogCategoryAsync(
        pluginId,
        params: params,
        continuation: continuation,
      );
      return HostCatalogCategoryPage(
        pluginId: pluginId,
        providerName: plugin?.name ?? pluginId,
        title: result.title,
        shelves: _mapNavShelves(plugin, pluginId, result.shelves),
        continuation: result.continuation,
      );
    } on ProviderHostException catch (e) {
      if (_isUnsupportedV12(e)) return null;
      rethrow;
    }
  }

  /// Maps sanitized provider shelves onto [HostCatalogShelf], preserving real
  /// wire-1.2 navigation buttons (label, ARGB color, browseId, params).
  /// Button-only shelves (empty `items`) are kept: they are the authentic
  /// moods & genres tiles, not empty content.
  List<HostCatalogShelf> _mapNavShelves(
    ProviderPluginStatus? plugin,
    String pluginId,
    List<ProviderCatalogShelf> shelves,
  ) {
    final providerName = plugin?.name ?? pluginId;
    return [
      for (final (i, shelf) in shelves.indexed)
        HostCatalogShelf(
          pluginId: pluginId,
          providerId: shelf.id ?? 'shelf:$pluginId:nav:$i',
          providerName: providerName,
          title: shelf.title,
          subtitle: shelf.subtitle,
          items: [
            for (final item in shelf.items)
              HostCatalogItem(
                pluginId: item.pluginId,
                providerId: item.providerId,
                providerName: providerName,
                title: item.title,
                kind: switch (item.kind) {
                  'album' => HostCatalogItemKind.album,
                  'artist' => HostCatalogItemKind.artist,
                  'playlist' => HostCatalogItemKind.playlist,
                  _ => HostCatalogItemKind.track,
                },
                subtitle: item.subtitle,
                artworkAsset: item.artworkAsset,
                explicit: item.explicit ?? false,
              ),
          ],
          buttons: [
            for (final button in shelf.buttons)
              HostCatalogNavButton(
                label: button.label,
                colorArgb: button.colorArgb,
                browseId: button.browseId,
                params: button.params,
              ),
          ],
        ),
    ];
  }

  /// Whether [e] means "this plugin or dylib does not support wire 1.2":
  /// the optional `vcp_catalog_*` symbol is missing from the loaded library
  /// (`unsupported`), or the plugin answered `unsupported_format` at the
  /// negotiated wire version.
  static bool _isUnsupportedV12(ProviderHostException e) =>
      e.code == ProviderHostException.unsupported || e.errorCode == 'unsupported_format';

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.album);

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.artist);

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.playlist);

  Future<HostCatalogDetail?> _loadDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final remote = await _host._fetchCatalogDetailAsync(pluginId, providerId, kind);
    if (remote != null) return remote;
    final matching = _host._catalog.values
        .where(
          (m) => m.albumId == providerId || m.artistId == providerId || m.providerId == providerId,
        )
        .toList();
    if (matching.isEmpty) return null;
    final first = matching.first;
    return HostCatalogDetail(
      pluginId: pluginId,
      providerId: providerId,
      providerName: pluginId,
      title: first.album,
      subtitle: first.artist,
      artworkAsset: first.artworkAsset,
      tracks: [
        for (final m in matching)
          HostCatalogItem(
            pluginId: m.pluginId ?? pluginId,
            providerId: m.providerId ?? m.id,
            providerName: pluginId,
            title: m.title,
            subtitle: m.artist,
            artworkAsset: m.artworkAsset,
            explicit: m.explicit,
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// BloodPlayerActionsGateway (implements PlayerActionsGateway)
// -----------------------------------------------------------------------------

final class _BloodPlayerActionsGateway implements PlayerActionsGateway {
  _BloodPlayerActionsGateway(this._host);

  final BloodCoreHost _host;
  Map<String, String> _rawVersions = const <String, String>{};

  @override
  Future<List<PlayerPlaylistSummary>> listPlaylists() async {
    final dir = await _host._playbackApi.playlists(_host._libraryRevision, 0, 200);
    if (dir == null || dir.problem != null) {
      throw StateError('Failed to list Blood playlists: ${dir?.problem}');
    }
    final nextVersions = <String, String>{};
    final result = <PlayerPlaylistSummary>[];
    for (final item in dir.items) {
      nextVersions[item.id] = item.version;
      result.add(
        PlayerPlaylistSummary(
          id: item.id,
          name: item.title,
          trackCount: item.count,
          version: int.tryParse(item.version) ?? 0,
          artworkAsset: item.artworkAsset,
        ),
      );
    }
    _rawVersions = nextVersions;
    return List<PlayerPlaylistSummary>.unmodifiable(result);
  }

  @override
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  }) async {
    Future<PlaylistResult?> attempt() async {
      var rawVersion = _rawVersions[playlistId];
      if (rawVersion == null) {
        await listPlaylists();
        rawVersion = _rawVersions[playlistId];
      }
      if (rawVersion == null) return null;
      return _host._playbackApi.editPlaylist(
        _host._libraryRevision,
        PlaylistEdit(
          action: PlaylistAction.append,
          id: playlistId,
          version: rawVersion,
          trackId: trackId,
        ),
      );
    }

    var res = await attempt();
    if (res == null || res.stale) {
      try {
        await listPlaylists();
      } catch (_) {
        return false;
      }
      res = await attempt();
    }
    return res != null && !res.stale && res.problem == null;
  }

  @override
  Future<PlayerDownloadState> readDownloadState(String mediaId) async => PlayerDownloadState.none;

  @override
  Future<PlayerDownloadState> startDownload(String mediaId) async => PlayerDownloadState.none;

  @override
  Future<PlayerDownloadState> cancelDownload(String downloadId, int version) async =>
      PlayerDownloadState.none;

  @override
  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version) async =>
      PlayerDownloadState.none;
}

// -----------------------------------------------------------------------------
// Background-isolate helpers for non-blocking live provider catalog & artwork
// -----------------------------------------------------------------------------

typedef _VcpInvokeNativeFn = Int64 Function(
  Uint64,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
);
typedef _VcpInvokeDartFn = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
);
typedef _VcpArtworkNativeFn = Int64 Function(Uint64, Pointer<Uint8>, Size, Pointer<Uint8>, Size);
typedef _VcpArtworkDartFn = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int);

final _hostMalloc = DynamicLibrary.process()
    .lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
final _hostFree = DynamicLibrary.process()
    .lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');

String? _isolateCallVcpJson(
  String libPath,
  int handle,
  String symbol,
  String pluginId,
  String inputJson,
) {
  final lib = DynamicLibrary.open(libPath);
  final fn = lib.lookupFunction<_VcpInvokeNativeFn, _VcpInvokeDartFn>(symbol);
  final pluginBytes = utf8.encode(pluginId);
  final inputBytes = utf8.encode(inputJson);
  final pluginPtr = _hostMalloc(pluginBytes.isEmpty ? 1 : pluginBytes.length);
  final inputPtr = _hostMalloc(inputBytes.isEmpty ? 1 : inputBytes.length);
  if (pluginPtr == nullptr || inputPtr == nullptr) {
    if (pluginPtr != nullptr) _hostFree(pluginPtr);
    if (inputPtr != nullptr) _hostFree(inputPtr);
    return null;
  }
  try {
    pluginPtr.asTypedList(pluginBytes.length).setAll(0, pluginBytes);
    inputPtr.asTypedList(inputBytes.length).setAll(0, inputBytes);
    var cap = 32768;
    while (cap <= 4 * 1024 * 1024) {
      final outPtr = _hostMalloc(cap);
      if (outPtr == nullptr) return null;
      try {
        final written = fn(
          handle,
          pluginPtr,
          pluginBytes.length,
          inputPtr,
          inputBytes.length,
          outPtr,
          cap,
        );
        if (written < 0) return null;
        if (written <= cap) {
          return utf8.decode(outPtr.asTypedList(written), allowMalformed: true);
        }
        cap = written;
      } finally {
        _hostFree(outPtr);
      }
    }
    return null;
  } finally {
    _hostFree(pluginPtr);
    _hostFree(inputPtr);
  }
}

typedef _VcpLastErrorNativeFn = Int64 Function(Uint64, Pointer<Uint8>, Size);
typedef _VcpLastErrorDartFn = int Function(int, Pointer<Uint8>, int);

/// Outcome of a detailed isolate `vcp_*` JSON invoke: either the raw JSON
/// payload ([json] non-null) or the structured failure — native [code] plus
/// the `vcp_last_error` detail (`errorCode`, `providerCode`, `retryAfterMs`)
/// when the host recorded one. Sendable across isolates.
typedef _VcpJsonCallResult = ({
  String? json,
  int code,
  String? errorCode,
  String? providerCode,
  int? retryAfterMs,
});

/// Detailed variant of [_isolateCallVcpJson] for optional wire-1.2 symbols.
///
/// Unlike [_isolateCallVcpJson], a missing symbol does not throw: it is
/// reported as `unsupported` so older dylibs degrade gracefully. Native
/// failures keep their code and fetch the recorded `vcp_last_error` detail
/// (best-effort) so `rate_limited` / `unsupported_format` / `BROWSE_TOO_LARGE`
/// survive the isolate boundary with typed fidelity.
_VcpJsonCallResult _isolateCallVcpJsonDetailed(
  String libPath,
  int handle,
  String symbol,
  String pluginId,
  String inputJson,
) {
  final lib = DynamicLibrary.open(libPath);
  final _VcpInvokeDartFn fn;
  try {
    fn = lib.lookupFunction<_VcpInvokeNativeFn, _VcpInvokeDartFn>(symbol);
  } on ArgumentError {
    // Optional symbol missing from an older dylib: report as unsupported.
    return (
      json: null,
      code: ProviderHostException.unsupported,
      errorCode: null,
      providerCode: null,
      retryAfterMs: null,
    );
  }
  final pluginBytes = utf8.encode(pluginId);
  final inputBytes = utf8.encode(inputJson);
  final pluginPtr = _hostMalloc(pluginBytes.isEmpty ? 1 : pluginBytes.length);
  final inputPtr = _hostMalloc(inputBytes.isEmpty ? 1 : inputBytes.length);
  if (pluginPtr == nullptr || inputPtr == nullptr) {
    if (pluginPtr != nullptr) _hostFree(pluginPtr);
    if (inputPtr != nullptr) _hostFree(inputPtr);
    return (
      json: null,
      code: ProviderHostException.hostError,
      errorCode: null,
      providerCode: null,
      retryAfterMs: null,
    );
  }

  /// Best-effort fetch of the host-recorded error detail for this session,
  /// correlated with [code] so a stale detail is never misattributed.
  (String?, String?, int?) fetchLastError(int code) {
    try {
      final le = lib.lookupFunction<_VcpLastErrorNativeFn, _VcpLastErrorDartFn>(
        'vcp_last_error',
      );
      final required = le(handle, nullptr, 0);
      if (required <= 0) return (null, null, null);
      final buf = _hostMalloc(required);
      if (buf == nullptr) return (null, null, null);
      try {
        final written = le(handle, buf, required);
        if (written <= 0) return (null, null, null);
        final detail =
            jsonDecode(utf8.decode(buf.asTypedList(written), allowMalformed: true))
                as Map<String, Object?>;
        if ((detail['code'] as num?)?.toInt() != code) return (null, null, null);
        return (
          detail['error_code'] as String?,
          detail['provider_code'] as String?,
          (detail['retry_after_ms'] as num?)?.toInt(),
        );
      } finally {
        _hostFree(buf);
      }
    } catch (_) {
      return (null, null, null);
    }
  }

  try {
    pluginPtr.asTypedList(pluginBytes.length).setAll(0, pluginBytes);
    inputPtr.asTypedList(inputBytes.length).setAll(0, inputBytes);
    var cap = 32768;
    while (cap <= 4 * 1024 * 1024) {
      final outPtr = _hostMalloc(cap);
      if (outPtr == nullptr) {
        return (
          json: null,
          code: ProviderHostException.hostError,
          errorCode: null,
          providerCode: null,
          retryAfterMs: null,
        );
      }
      try {
        final written = fn(
          handle,
          pluginPtr,
          pluginBytes.length,
          inputPtr,
          inputBytes.length,
          outPtr,
          cap,
        );
        if (written < 0) {
          final (errorCode, providerCode, retryAfterMs) = fetchLastError(written);
          return (
            json: null,
            code: written,
            errorCode: errorCode,
            providerCode: providerCode,
            retryAfterMs: retryAfterMs,
          );
        }
        if (written <= cap) {
          return (
            json: utf8.decode(outPtr.asTypedList(written), allowMalformed: true),
            code: 0,
            errorCode: null,
            providerCode: null,
            retryAfterMs: null,
          );
        }
        cap = written;
      } finally {
        _hostFree(outPtr);
      }
    }
    return (
      json: null,
      code: ProviderHostException.bufferTooSmall,
      errorCode: null,
      providerCode: null,
      retryAfterMs: null,
    );
  } finally {
    _hostFree(pluginPtr);
    _hostFree(inputPtr);
  }
}

Uint8List? _isolateCallVcpArtwork(String libPath, int handle, String token) {
  final lib = DynamicLibrary.open(libPath);
  final fn = lib.lookupFunction<_VcpArtworkNativeFn, _VcpArtworkDartFn>('vcp_artwork');
  final tokenBytes = utf8.encode(token);
  if (tokenBytes.isEmpty) return null;
  final tokenPtr = _hostMalloc(tokenBytes.length);
  if (tokenPtr == nullptr) return null;
  try {
    tokenPtr.asTypedList(tokenBytes.length).setAll(0, tokenBytes);
    var cap = 65536;
    while (cap <= 8 * 1024 * 1024) {
      final outPtr = _hostMalloc(cap);
      if (outPtr == nullptr) return null;
      try {
        final written = fn(handle, tokenPtr, tokenBytes.length, outPtr, cap);
        if (written < 4) return null;
        if (written <= cap) {
          return Uint8List.fromList(outPtr.asTypedList(written));
        }
        cap = written;
      } finally {
        _hostFree(outPtr);
      }
    }
    return null;
  } finally {
    _hostFree(tokenPtr);
  }
}

extension _BloodCatalogFetch on BloodCoreHost {
  Future<ProviderCatalogHomeResult?> _fetchCatalogHomeAsync(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) async {
    final providers = _providers;
    if (providers == null) return null;
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;
    if (libPath != null && handle != 0) {
      final payload = jsonEncode(<String, Object?>{
        'universe': ?universe,
        'locale': ?locale,
        'continuation': ?continuation,
      });
      final raw = await Isolate.run(
        () => _isolateCallVcpJson(libPath, handle, 'vcp_catalog_home', pluginId, payload),
      );
      if (raw == null) return null;
      try {
        return ProviderCatalogHomeResult.fromJson(jsonDecode(raw) as Map<String, Object?>);
      } catch (_) {
        return null;
      }
    }
    try {
      return providers.catalogHome(
        pluginId,
        universe: universe,
        locale: locale,
        continuation: continuation,
      );
    } catch (_) {
      return null;
    }
  }

  /// Invokes an optional wire-1.2 `vcp_catalog_*` symbol on a background
  /// isolate, reconstructing a [ProviderHostException] with full typed detail
  /// (errorCode / providerCode / retryAfterMs) on failure so the gateway can
  /// distinguish graceful-empty (`unsupported` / `unsupported_format`) from
  /// surfaced domain errors (`rate_limited`, `transient`/`BROWSE_TOO_LARGE`).
  Future<Map<String, Object?>> _invokeCatalogJsonIsolate(
    String operation,
    String symbol,
    String libPath,
    int handle,
    String pluginId,
    Map<String, Object?> payload,
  ) async {
    final result = await Isolate.run(
      () => _isolateCallVcpJsonDetailed(
        libPath,
        handle,
        symbol,
        pluginId,
        jsonEncode(payload),
      ),
    );
    if (result.json case final json?) {
      final decoded = jsonDecode(json);
      if (decoded is Map<String, Object?>) return decoded;
      throw ProviderHostException(
        ProviderHostException.hostError,
        operation,
        'malformed $operation response payload',
      );
    }
    throw ProviderHostException(
      result.code,
      operation,
      null,
      result.providerCode,
      result.retryAfterMs,
      result.errorCode,
    );
  }

  /// Fetches Explore page shelves via `vcp_catalog_explore` (wire 1.2+).
  ///
  /// Throws [ProviderHostException]: `unsupported` / `unsupported_format`
  /// for pre-1.2 plugins or dylibs (callers absorb as graceful empty),
  /// other domain errors propagate with typed detail.
  Future<ProviderCatalogExploreResult> _fetchCatalogExploreAsync(
    String pluginId, {
    String? hl,
    String? gl,
  }) async {
    final providers = _providers;
    if (providers == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogExplore',
        'no provider host session',
      );
    }
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;
    final payload = <String, Object?>{'hl': ?hl, 'gl': ?gl};
    if (libPath != null && handle != 0) {
      final json = await _invokeCatalogJsonIsolate(
        'catalogExplore',
        'vcp_catalog_explore',
        libPath,
        handle,
        pluginId,
        payload,
      );
      return ProviderCatalogExploreResult.fromJson(json);
    }
    return providers.catalogExplore(pluginId, hl: hl, gl: gl);
  }

  /// Fetches Moods & Genres shelves via `vcp_catalog_moods_genres` (wire 1.2+).
  /// Error semantics match [_fetchCatalogExploreAsync].
  Future<ProviderCatalogMoodsGenresResult> _fetchCatalogMoodsGenresAsync(
    String pluginId, {
    String? hl,
    String? gl,
  }) async {
    final providers = _providers;
    if (providers == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogMoodsGenres',
        'no provider host session',
      );
    }
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;
    final payload = <String, Object?>{'hl': ?hl, 'gl': ?gl};
    if (libPath != null && handle != 0) {
      final json = await _invokeCatalogJsonIsolate(
        'catalogMoodsGenres',
        'vcp_catalog_moods_genres',
        libPath,
        handle,
        pluginId,
        payload,
      );
      return ProviderCatalogMoodsGenresResult.fromJson(json);
    }
    return providers.catalogMoodsGenres(pluginId, hl: hl, gl: gl);
  }

  /// Fetches a single category page via `vcp_catalog_category` (wire 1.2+),
  /// drilling down with the [params] token from an originating nav button.
  /// Error semantics match [_fetchCatalogExploreAsync].
  Future<ProviderCatalogCategoryResult> _fetchCatalogCategoryAsync(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) async {
    final providers = _providers;
    if (providers == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogCategory',
        'no provider host session',
      );
    }
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;
    final payload = <String, Object?>{
      'params': params,
      'hl': ?hl,
      'gl': ?gl,
      'continuation': ?continuation,
    };
    if (libPath != null && handle != 0) {
      final json = await _invokeCatalogJsonIsolate(
        'catalogCategory',
        'vcp_catalog_category',
        libPath,
        handle,
        pluginId,
        payload,
      );
      return ProviderCatalogCategoryResult.fromJson(json);
    }
    return providers.catalogCategory(
      pluginId,
      params: params,
      hl: hl,
      gl: gl,
      continuation: continuation,
    );
  }

  Future<HostCatalogDetail?> _fetchCatalogDetailAsync(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final providers = _providers;
    if (providers == null) return null;
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;

    Future<Map<String, Object?>?> invokeJson(String symbol) async {
      final payload = jsonEncode(<String, Object?>{'provider_id': providerId});
      final raw = await Isolate.run(
        () => _isolateCallVcpJson(libPath!, handle, symbol, pluginId, payload),
      );
      if (raw == null) return null;
      try {
        return jsonDecode(raw) as Map<String, Object?>;
      } catch (_) {
        return null;
      }
    }

    List<HostCatalogItem> mapTracks(List<ProviderCatalogTrack> tracks, String fallbackAlbum) {
      final out = <HostCatalogItem>[];
      for (final t in tracks) {
        final trackId = BloodCoreHost.deriveTrackId(t.pluginId, t.providerId);
        final artistLine = t.artists.isEmpty ? pluginId : t.artists.join(', ');
        final albumTitle = (t.album != null && t.album!.isNotEmpty) ? t.album! : fallbackAlbum;
        registerTrackMeta(
          BloodTrackMeta(
            id: trackId,
            title: t.title,
            artist: artistLine,
            album: albumTitle,
            albumId: t.albumId ?? 'album:${BloodCoreHost.deriveTrackId(t.pluginId, albumTitle)}',
            artistId: 'artist:${BloodCoreHost.deriveTrackId(t.pluginId, artistLine)}',
            durationMs: t.durationMs ?? 210000,
            discNumber: t.discNumber ?? 1,
            trackNumber: t.trackNumber ?? 1,
            artworkAsset: t.artworkAsset,
            explicit: t.explicit ?? false,
            pluginId: t.pluginId,
            providerId: t.providerId,
          ),
        );
        out.add(
          HostCatalogItem(
            pluginId: t.pluginId,
            providerId: t.providerId,
            providerName: pluginId,
            title: t.title,
            kind: HostCatalogItemKind.track,
            subtitle: artistLine,
            artworkAsset: t.artworkAsset,
            explicit: t.explicit ?? false,
          ),
        );
      }
      return out;
    }

    try {
      if (kind == HomeItemKind.album) {
        final res = (libPath != null && handle != 0)
            ? () async {
                final m = await invokeJson('vcp_catalog_album');
                return m == null ? null : ProviderCatalogAlbumResult.fromJson(m);
              }()
            : Future<ProviderCatalogAlbumResult?>.value(
                providers.catalogAlbum(pluginId, providerId: providerId),
              );
        final album = await res;
        if (album == null) return null;
        return HostCatalogDetail(
          pluginId: album.pluginId,
          providerId: album.providerId,
          providerName: album.pluginId,
          title: album.title,
          subtitle: album.artists.isEmpty ? album.description : album.artists.join(', '),
          artworkAsset: album.artworkAsset,
          tracks: mapTracks(album.tracks, album.title),
        );
      }
      if (kind == HomeItemKind.artist) {
        final res = (libPath != null && handle != 0)
            ? () async {
                final m = await invokeJson('vcp_catalog_artist');
                return m == null ? null : ProviderCatalogArtistResult.fromJson(m);
              }()
            : Future<ProviderCatalogArtistResult?>.value(
                providers.catalogArtist(pluginId, providerId: providerId),
              );
        final artist = await res;
        if (artist == null) return null;
        return HostCatalogDetail(
          pluginId: artist.pluginId,
          providerId: artist.providerId,
          providerName: artist.pluginId,
          title: artist.name,
          subtitle: artist.description,
          artworkAsset: artist.artworkAsset,
          tracks: mapTracks(artist.topTracks, artist.name),
        );
      }
      if (kind == HomeItemKind.playlist) {
        final res = (libPath != null && handle != 0)
            ? () async {
                final m = await invokeJson('vcp_catalog_playlist');
                return m == null ? null : ProviderCatalogPlaylistResult.fromJson(m);
              }()
            : Future<ProviderCatalogPlaylistResult?>.value(
                providers.catalogPlaylist(pluginId, providerId: providerId),
              );
        final playlist = await res;
        if (playlist == null) return null;
        return HostCatalogDetail(
          pluginId: playlist.pluginId,
          providerId: playlist.providerId,
          providerName: playlist.pluginId,
          title: playlist.title,
          subtitle: playlist.author ?? playlist.description,
          artworkAsset: playlist.artworkAsset,
          tracks: mapTracks(playlist.tracks, playlist.title),
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

final class _BloodArtworkSource implements ArtworkByteSource {
  const _BloodArtworkSource(this._host);

  final BloodCoreHost _host;

  @override
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId) async {
    final providers = _host._providers;
    if (providers == null || mediaId.isEmpty) return null;
    final libPath = providers.libraryPath;
    final handle = providers.nativeHandle;
    if (libPath != null && handle != 0) {
      final packed = await Isolate.run(() => _isolateCallVcpArtwork(libPath, handle, mediaId));
      if (packed == null || packed.length <= 4) return null;
      return ArtworkPayload(
        bytes: Uint8List.fromList(packed.sublist(4)),
        accentR: packed[0],
        accentG: packed[1],
        accentB: packed[2],
        accentIsFallback: packed[3] != 0,
      );
    }
    try {
      final res = providers.fetchArtwork(mediaId);
      if (res == null || res.bytes.isEmpty) return null;
      return ArtworkPayload(
        bytes: res.bytes,
        accentR: res.r,
        accentG: res.g,
        accentB: res.b,
        accentIsFallback: res.isFallback,
      );
    } catch (_) {
      return null;
    }
  }
}
