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
import 'continuation_preference.dart';
import 'local_audio_import.dart';
import 'offline_store.dart';
import 'blood_owner.dart';
import 'blood_provider_client.dart';
import 'blood_shell_path.dart';
import 'blood_track_meta.dart';
import 'position_checkpoint.dart';
import 'recommendations.dart';
import 'queue_context.dart';

export 'blood_track_meta.dart';

part 'blood_playback_api.dart';
part 'blood_search_backend.dart';
part 'blood_gateways.dart';
part 'blood_ffi_helpers.dart';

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
  }) => host.catalogCategory(pluginId, params: params, hl: hl, gl: gl, continuation: continuation);

  @override
  bool close() => host.close();
}

/// Exception thrown when native Blood SDK libraries cannot be located or opened.
final class BloodHostUnavailableException implements Exception {
  const BloodHostUnavailableException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? 'BloodHostUnavailableException: $message' : '$message ($cause)';
}

/// Durable metadata for one verified user-picked local audio copy.
///
/// [fileId] is the canonical u64 job identity the native audio bridge uses to
/// resolve `offline-v1/files/<fileId>.bin`; [trackId] is the canonical u64
/// track identity exposed to Flutter. Only metadata and the opaque file ID are
/// stored here — never a path, URL, provider identity or credential.
final class _LocalAudioRecord {
  const _LocalAudioRecord({
    required this.trackId,
    required this.fileId,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.size,
    required this.sha256,
  });

  final String trackId;
  final String fileId;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int size;
  final String sha256;

  List<Object?> toJson() => <Object?>[
    trackId,
    fileId,
    title,
    artist,
    album,
    durationMs,
    size,
    sha256,
  ];

  static _LocalAudioRecord? fromJson(Object? raw) {
    if (raw is! List || raw.length < 8) return null;
    final trackId = raw[0];
    final fileId = raw[1];
    final title = raw[2];
    final artist = raw[3];
    final album = raw[4];
    final durationMs = raw[5];
    final size = raw[6];
    final sha256 = raw[7];
    if (trackId is! String || !BloodCoreHost._isCanonicalU64(trackId)) return null;
    if (fileId is! String || !BloodCoreHost._isCanonicalU64(fileId)) return null;
    if (title is! String || title.isEmpty) return null;
    if (artist is! String || album is! String) return null;
    if (durationMs is! int || durationMs <= 0) return null;
    if (size is! int || size <= 0 || size > BloodCoreHost._maxLocalAudioBytes) return null;
    if (sha256 is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) return null;
    return _LocalAudioRecord(
      trackId: trackId,
      fileId: fileId,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      size: size,
      sha256: sha256,
    );
  }
}

/// Unified production Blood Core + Provider + Audio host for Flutter.
///
/// Coordinates a Blood API v1 [BridgeClient] (over [WireOwner] or an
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
    bool? includeSeedWhenLibraryEmpty,
    bool continueWithSimilarTracks = false,
    this._monotonicNowMs,
    this._nativePositionPolling,
  }) : _audioBridge = audioBridge ?? NoopBloodAudioBridge(),
       includeSeedWhenLibraryEmpty =
           includeSeedWhenLibraryEmpty ?? (seedCatalog?.isNotEmpty ?? false),
       _supportDirectory = supportDirectory {
    if (sessionId <= 0) {
      throw ArgumentError.value(sessionId, 'sessionId', 'must be positive');
    }
    final preferenceStore = supportDirectory == null
        ? null
        : ContinuationPreferenceFileStore(supportDirectory: supportDirectory);
    continuationPreference = ContinuationPreference(
      capabilityPresent: _providers != null || _transport is CallbackBloodTransport,
      defaultEnabled: continueWithSimilarTracks,
      read: preferenceStore?.read,
      write: preferenceStore?.write,
    );
    _client = BridgeClient(_transport.exchange, timeout: timeout, onEvent: _onBridgeEvent);
    final seeds = seedCatalog ?? const <BloodTrackMeta>[];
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
      final audio = _audioBridge;
      if (audio is BloodAudioBridge) audio.artworkStore = _artworkStore;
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
    bool cleanApp = true,
    bool continueWithSimilarTracks = const bool.fromEnvironment('VEHICOULE_CONTINUE_SIMILAR'),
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
      seedCatalog: seedCatalog,
      supportDirectory: resolvedSupportDir,
      includeSeedWhenLibraryEmpty: !cleanApp,
      continueWithSimilarTracks: continueWithSimilarTracks,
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
    throw const BloodHostUnavailableException(
      'No durable application support directory is available.',
    );
  }

  final int sessionId;
  final BloodTransport _transport;
  final BloodProviderAdapter? _providers;
  final BloodAudioPort _audioBridge;
  final Duration? _positionTickInterval;
  final bool includeSeedWhenLibraryEmpty;
  late final ContinuationPreference continuationPreference;
  bool get continueWithSimilarTracks => continuationPreference.enabled;
  final int Function()? _monotonicNowMs;
  final bool? _nativePositionPolling;
  final Stopwatch _positionStopwatch = Stopwatch()..start();
  final PositionCheckpoint _positionCheckpoint = PositionCheckpoint();

  late final BridgeClient _client;
  late final _BloodPlaybackApi _playbackApi;
  final String? _supportDirectory;

  /// App-private support directory supplied by the host, or null in
  /// memory-only tests. Local imports store their verified copies under
  /// `offline-v1/files/`.
  String? get supportDirectory => _supportDirectory;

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
  Future<void>? _positionReportFuture;
  bool _seekRequestInFlight = false;
  bool _playbackTransitionInFlight = false;

  Future<void> _serialTail = Future<void>.value();
  bool _started = false;
  bool _disposed = false;

  // Canonical metadata & discovery registry (zero URLs / zero file paths).
  final Map<String, BloodTrackMeta> _catalog = <String, BloodTrackMeta>{};
  final List<String> _seedOrder = <String>[];

  // Verified local audio imports. Each published copy lives under
  // supportDirectory/offline-v1/files/<fileId>.bin and is played exclusively
  // through LocalAudioPort; provider IDs are never attached to these tracks.
  static const int _maxLocalAudioBytes = 256 * 1024 * 1024;
  static const int _localAudioQuotaBytes = 2 * 1024 * 1024 * 1024;
  static const int _maxLocalAudioCatalogEntries = 2000;
  final Map<String, _LocalAudioRecord> _localAudioByTrackId = <String, _LocalAudioRecord>{};
  final List<String> _localAudioOrder = <String>[];
  OfflineStore? _offlineStore;
  bool _localAudioLoaded = false;
  Future<void>? _localAudioLoading;
  final Map<String, String> _remoteKeyToTrackId = <String, String>{};
  final Map<String, ProviderSearchItem> _remoteSearchItems = <String, ProviderSearchItem>{};
  final Map<String, bool> _destinationFavorites = <String, bool>{};

  // Durable track-metadata persistence. Only metas registered via
  // [registerTrackMeta] are written; constructor seeds are re-created on every
  // launch and never touch disk.
  static const int _maxPersistedTrackMetaEntries = 2000;
  static const Duration _trackMetaPersistDebounce = Duration(milliseconds: 400);
  final List<String> _metaLru = <String>[];
  final Set<String> _metaRegisteredThisSession = <String>{};
  Timer? _trackMetaPersistTimer;
  Future<void> _trackMetaWriteChain = Future<void>.value();

  // Blood state mirrors.
  final Map<LoadRef, int> _loadRefToInt = <LoadRef, int>{};
  final Map<int, LoadRef> _intToLoadRef = <int, LoadRef>{};
  int _nextLoadIntId = 1;

  List<QueueRow> _queueRows = const <QueueRow>[];
  final List<String> _pendingContextTrackIds = <String>[];
  LoadRef? _selectedEntry;
  LoadRef? _activeLoad;
  LoadRef? _lastEndNotificationLoad;
  bool _endInProgress = false;
  String? _currentTrackId;
  bool _playing = false;
  int _positionMs = 0;
  int _pausedPositionMs = 0;
  bool _shuffle = false;
  PlaybackRepeatMode _repeatMode = PlaybackRepeatMode.off;

  final List<String> _savedTrackOrder = <String>[];
  final Set<String> _favoriteTrackIds = <String>{};
  final List<({String trackId, int? startedAtMs})> _history =
      <({String trackId, int? startedAtMs})>[];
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
  ///
  /// Registered metas are persisted durably (debounced) when a support
  /// directory is configured, so a cold restart rehydrates [_catalog] and
  /// [_remoteKeyToTrackId] instead of synthesizing fallback metadata.
  void registerTrackMeta(BloodTrackMeta meta) {
    _catalog[meta.id] = meta;
    _metaLru
      ..remove(meta.id)
      ..add(meta.id);
    _metaRegisteredThisSession.add(meta.id);
    if (meta.pluginId != null && meta.providerId != null) {
      _remoteKeyToTrackId['${meta.pluginId}/${meta.providerId}'] = meta.id;
    }
    _scheduleTrackMetaPersist();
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

  // ---------------------------------------------------------------------------
  // Durable track metadata persistence
  // ---------------------------------------------------------------------------

  /// Durable JSON file backing registered track metadata, or null when no
  /// support directory was configured (in-memory-only operation, e.g. tests
  /// that pass no `supportDirectory`).
  File? get _trackMetaFile {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}track_meta_catalog.json');
  }

  /// Compact JSON row layout for a persisted [BloodTrackMeta]:
  /// `[id, title, artist, album, albumId, artistId, durationMs, discNumber,
  /// trackNumber, artworkAsset, explicit, pluginId, providerId]`.
  static List<Object?> _trackMetaToJsonRow(BloodTrackMeta meta) => <Object?>[
    meta.id,
    meta.title,
    meta.artist,
    meta.album,
    meta.albumId,
    meta.artistId,
    meta.durationMs,
    meta.discNumber,
    meta.trackNumber,
    meta.artworkAsset,
    meta.explicit,
    meta.pluginId,
    meta.providerId,
  ];

  /// Parses one persisted row, returning null for malformed entries so a
  /// partially corrupt file never breaks rehydration of the remaining rows.
  static BloodTrackMeta? _trackMetaFromJsonRow(Object? raw) {
    if (raw is! List || raw.length < 6) return null;
    final id = raw[0];
    final title = raw[1];
    final artist = raw[2];
    final album = raw[3];
    final albumId = raw[4];
    final artistId = raw[5];
    if (id is! String ||
        id.isEmpty ||
        title is! String ||
        artist is! String ||
        album is! String ||
        albumId is! String ||
        artistId is! String) {
      return null;
    }
    final durationMs = raw.length > 6 ? raw[6] : null;
    final discNumber = raw.length > 7 ? raw[7] : null;
    final trackNumber = raw.length > 8 ? raw[8] : null;
    final artworkAsset = raw.length > 9 ? raw[9] : null;
    final explicit = raw.length > 10 ? raw[10] : null;
    final pluginId = raw.length > 11 ? raw[11] : null;
    final providerId = raw.length > 12 ? raw[12] : null;
    return BloodTrackMeta(
      id: id,
      title: title,
      artist: artist,
      album: album,
      albumId: albumId,
      artistId: artistId,
      durationMs: durationMs is num ? durationMs.toInt() : 210000,
      discNumber: discNumber is num ? discNumber.toInt() : 1,
      trackNumber: trackNumber is num ? trackNumber.toInt() : 1,
      artworkAsset: artworkAsset is String ? artworkAsset : null,
      explicit: explicit is bool ? explicit : false,
      pluginId: pluginId is String ? pluginId : null,
      providerId: providerId is String ? providerId : null,
    );
  }

  /// Snapshot of registered metas for persistence, capped at
  /// [_maxPersistedTrackMetaEntries]. Saved, queued, pending-context, and
  /// currently-playing tracks are protected; remaining slots go to the most
  /// recently registered.
  List<BloodTrackMeta> _trackMetaPersistenceSnapshot() {
    final protectedIds = <String>{
      ..._savedTrackOrder,
      for (final row in _queueRows) row.trackId,
      ..._pendingContextTrackIds,
      ?_currentTrackId,
    };
    final protected = <BloodTrackMeta>[];
    final recent = <BloodTrackMeta>[];
    for (final id in _metaLru.reversed) {
      final meta = _catalog[id];
      if (meta == null) continue;
      if (protectedIds.contains(id)) {
        protected.add(meta);
      } else {
        recent.add(meta);
      }
    }
    final cap = _maxPersistedTrackMetaEntries;
    return <BloodTrackMeta>[
      ...protected.take(cap),
      if (protected.length < cap) ...recent.take(cap - protected.length),
    ];
  }

  /// Schedules a debounced durable write of registered track metadata.
  /// No-op when no support directory is configured or the host is disposed.
  void _scheduleTrackMetaPersist() {
    if (_disposed || _trackMetaFile == null) return;
    _trackMetaPersistTimer?.cancel();
    _trackMetaPersistTimer = Timer(_trackMetaPersistDebounce, () {
      unawaited(_flushTrackMetaPersist());
    });
  }

  /// Immediately enqueues an atomic (temp file + rename) durable write of the
  /// registered track metadata and completes once the bytes are on disk.
  /// Best-effort: write failures are logged and never propagate.
  Future<void> _flushTrackMetaPersist() {
    _trackMetaPersistTimer?.cancel();
    _trackMetaPersistTimer = null;
    final file = _trackMetaFile;
    if (file == null) return Future<void>.value();
    _trackMetaWriteChain = _trackMetaWriteChain.then((_) async {
      try {
        final rows = <List<Object?>>[
          for (final meta in _trackMetaPersistenceSnapshot()) _trackMetaToJsonRow(meta),
        ];
        final payload = jsonEncode(<String, Object?>{'v': 1, 'tracks': rows});
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(file.path);
      } catch (error) {
        debugPrint('[BloodHost] track meta persist failed: $error');
      }
    });
    return _trackMetaWriteChain;
  }

  /// Rehydrates [_catalog], [_metaLru], and [_remoteKeyToTrackId] from the
  /// durable metadata file. Runs during [start] before the Blood attach sync
  /// so saved library rows resolve to real metadata after a cold restart.
  /// Missing or corrupt files are logged and skipped; metas registered earlier
  /// in this session always win over disk state.
  Future<void> _rehydrateTrackMetaCatalog() async {
    final file = _trackMetaFile;
    if (file == null) return;
    List<Object?>? rows;
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final tracks = decoded['tracks'];
          if (tracks is List) {
            rows = List<Object?>.from(tracks);
          }
        }
      }
    } catch (error) {
      debugPrint('[BloodHost] track meta rehydrate failed (starting empty): $error');
      return;
    }
    final persistedRows = rows;
    if (persistedRows == null) return;
    var restored = 0;
    for (final raw in persistedRows) {
      if (restored >= _maxPersistedTrackMetaEntries) break;
      final meta = _trackMetaFromJsonRow(raw);
      if (meta == null) continue;
      if (_metaRegisteredThisSession.contains(meta.id)) continue;
      _catalog[meta.id] = meta;
      _metaLru
        ..remove(meta.id)
        ..add(meta.id);
      if (meta.pluginId != null && meta.providerId != null) {
        _remoteKeyToTrackId['${meta.pluginId}/${meta.providerId}'] = meta.id;
      }
      restored++;
    }
    _metaRegisteredThisSession.clear();
    if (restored > 0) {
      debugPrint('[BloodHost] rehydrated $restored track meta entries from disk');
    }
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
      // Rehydrate durable track metadata before the attach sync so saved
      // library rows and the resume track resolve to real metadata.
      await continuationPreference.load();
      await _rehydrateTrackMetaCatalog();
      await _ensureLocalAudioLoaded();
      await _syncAllFromAttach(attached);
      if (_transport is WireOwnerBloodTransport) {
        try {
          final recent = await _withReattach(() => _client.recentHistory());
          _history
            ..clear()
            ..addAll([
              for (final item in recent)
                if (item.kind == 'track' && _catalog.containsKey(item.id))
                  (trackId: item.id, startedAtMs: null),
            ]);
        } on BridgeErrorException catch (error) {
          if (error.code != 'unknown_op') rethrow;
        }
      }
      await _syncProvidersWithSettings();

      _audioBridge.startListening();
      _audioRemoteSub = _audioBridge.remoteCommands.listen(_handleAudioRemoteCommand);

      PlaybackProblem? resumeProblem;
      if (_currentTrackId case final trackId?) {
        final meta = metaForTrackId(trackId);
        if (_playing) {
          final status = await _playTrackAudio(meta, _positionMs);
          resumeProblem = _audioPlayProblem(status);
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
      _publishPlayerSnapshot(problem: resumeProblem);
      _publishQueueChanged();
      _publishPositionSnapshot();
      _startPositionTimer();
    });
  }

  /// Stops timers, unsubscribes OS remote commands, stops native audio, and
  /// closes the Blood wire client, provider host, and native [WireOwner].
  Future<void> dispose() async {
    if (_disposed) return;
    _positionTimer?.cancel();
    _positionTimer = null;
    // Let adoption and seek transitions finish so their fence cannot suppress
    // the final position flush.
    await _serialTail;
    await _flushPositionCheckpoint();
    // Flush registered track metadata before teardown so a cold restart can
    // rehydrate the catalog (best-effort; never blocks disposal).
    await _flushTrackMetaPersist();
    final store = _offlineStore;
    _offlineStore = null;
    if (store != null) {
      try {
        await store.close();
      } catch (_) {
        // Best-effort offline store shutdown.
      }
    }
    _disposed = true;
    continuationPreference.dispose();
    _positionCheckpoint.dispose();
    _positionStopwatch.stop();
    await _audioRemoteSub?.cancel();
    _audioRemoteSub = null;
    try {
      await _audioBridge.stop();
    } catch (_) {
      // Best-effort native audio shutdown.
    }
    await _audioBridge.dispose();
    _artworkStore?.dispose();
    _providers?.close();
    _client.detach();
    final pendingReport = _positionReportFuture;
    if (pendingReport != null) await pendingReport;
    await _client.close();
    await _transport.close();
    await _eventController.close();
  }

  /// Imports one user-picked, host-staged audio file into the offline store.
  ///
  /// The host verifies the staged file's regular-file type and declared size,
  /// streams it through [OfflineStore] under a fresh canonical u64 job ID
  /// (which verifies the SHA-256 and publishes atomically to
  /// `offline-v1/files/<fileId>.bin`), then records durable metadata and the
  /// track in the local catalog. The staging file is owned by the caller and
  /// is not deleted here. Provider identities are never attached.
  Future<AudioImportResult> importLocalAudio(PickedLocalAudio picked) {
    return _serialized(() async {
      if (_disposed) return AudioImportResult.failed;
      final supportDir = _supportDirectory;
      if (supportDir == null || supportDir.isEmpty) return AudioImportResult.failed;
      if (picked.size <= 0 ||
          picked.size > _maxLocalAudioBytes ||
          picked.durationMs <= 0 ||
          picked.title.isEmpty ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(picked.sha256)) {
        return AudioImportResult.invalidAudio;
      }
      try {
        final type = await FileSystemEntity.type(picked.file.path, followLinks: false);
        if (type != FileSystemEntityType.file) return AudioImportResult.invalidAudio;
        if (await picked.file.length() != picked.size) return AudioImportResult.invalidAudio;
        await _ensureLocalAudioLoaded();
        final store = await _ensureOfflineStore();
        if (store == null) return AudioImportResult.failed;
        final fileId = _nextLocalFileId(store);
        final trackId = deriveTrackId('local', fileId);
        final attempt = await store.startTransfer(
          OfflineTransferRequest(
            jobId: fileId,
            expectedBytes: picked.size,
            expectedSha256Hex: picked.sha256,
            bytes: picked.file.openRead(),
          ),
        );
        final OfflineJobSnapshot snapshot;
        try {
          snapshot = await store.waitForTerminal(fileId).timeout(const Duration(minutes: 2));
        } on TimeoutException {
          try {
            await store.cancelTransfer(fileId, attempt: attempt.serial);
          } catch (_) {
            // Best-effort cleanup after an import timeout.
          }
          return AudioImportResult.failed;
        }
        if (snapshot.state != OfflineJobState.completed) {
          final invalid =
              snapshot.failureReason == 'digest mismatch' ||
              snapshot.failureReason == 'size mismatch' ||
              snapshot.failureReason?.startsWith('byte overflow') == true;
          try {
            await store.removeFile(fileId);
          } catch (_) {
            // The failed job is already terminal; stale manifest rows are
            // reconciled on the next open.
          }
          return invalid ? AudioImportResult.invalidAudio : AudioImportResult.failed;
        }
        final record = _LocalAudioRecord(
          trackId: trackId,
          fileId: fileId,
          title: picked.title,
          artist: picked.artist,
          album: picked.album,
          durationMs: picked.durationMs,
          size: picked.size,
          sha256: picked.sha256,
        );
        _registerLocalAudioRecord(record);
        try {
          await _writeLocalAudioCatalog();
        } catch (error) {
          _localAudioByTrackId.remove(trackId);
          _localAudioOrder.remove(trackId);
          _catalog.remove(trackId);
          try {
            await store.removeFile(fileId);
          } catch (_) {
            // Best-effort rollback of a published copy with no catalog row.
          }
          debugPrint('[BloodHost] local audio catalog persist failed: $error');
          return AudioImportResult.failed;
        }
        _libraryRevision++;
        _publishPlayerSnapshot();
        return AudioImportResult.imported;
      } on OfflineStoreException {
        return AudioImportResult.failed;
      } on FileSystemException {
        return AudioImportResult.failed;
      } catch (error) {
        debugPrint('[BloodHost] local audio import failed: $error');
        return AudioImportResult.failed;
      }
    });
  }

  Future<OfflineStore?> _ensureOfflineStore() async {
    final existing = _offlineStore;
    if (existing != null) return existing;
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return null;
    final store = OfflineStore(
      rootPath: '$dir${Platform.pathSeparator}offline-v1',
      quotaBytes: _localAudioQuotaBytes,
      maxFileBytes: _maxLocalAudioBytes,
    );
    await store.open();
    _offlineStore = store;
    return store;
  }

  String _nextLocalFileId(OfflineStore store) {
    var candidate = DateTime.now().microsecondsSinceEpoch;
    if (candidate <= 0) candidate = 1;
    while (true) {
      final id = '$candidate';
      final trackId = deriveTrackId('local', id);
      final published = File(
        '$_supportDirectory${Platform.pathSeparator}offline-v1'
        '${Platform.pathSeparator}files${Platform.pathSeparator}$id.bin',
      );
      if (store.job(id) == null &&
          !_localAudioByTrackId.containsKey(trackId) &&
          !_catalog.containsKey(trackId) &&
          !published.existsSync()) {
        return id;
      }
      candidate += 1;
    }
  }

  File? get _localAudioFile {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}local_audio_catalog.json');
  }

  Future<void> _ensureLocalAudioLoaded() {
    if (_localAudioLoaded) return Future<void>.value();
    return _localAudioLoading ??= _loadLocalAudioCatalog().whenComplete(() {
      _localAudioLoading = null;
    });
  }

  Future<void> _loadLocalAudioCatalog() async {
    final file = _localAudioFile;
    final records = <_LocalAudioRecord>[];
    if (file != null) {
      try {
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            final tracks = decoded['tracks'];
            if (tracks is List) {
              for (final raw in tracks) {
                final record = _LocalAudioRecord.fromJson(raw);
                if (record != null) records.add(record);
                if (records.length >= _maxLocalAudioCatalogEntries) break;
              }
            }
          }
        }
      } catch (error) {
        debugPrint('[BloodHost] local audio catalog rehydrate failed: $error');
        records.clear();
      }
    }
    for (final record in records.reversed) {
      _registerLocalAudioRecord(record);
    }
    _localAudioLoaded = true;
  }

  void _registerLocalAudioRecord(_LocalAudioRecord record) {
    _localAudioByTrackId[record.trackId] = record;
    _localAudioOrder
      ..remove(record.trackId)
      ..insert(0, record.trackId);
    _catalog[record.trackId] = BloodTrackMeta(
      id: record.trackId,
      title: record.title,
      artist: record.artist,
      album: record.album,
      albumId: 'album:local:${record.fileId}',
      artistId: 'artist:local:${record.fileId}',
      durationMs: record.durationMs,
    );
  }

  Future<void> _writeLocalAudioCatalog() async {
    final file = _localAudioFile;
    if (file == null) throw StateError('local audio catalog has no support directory');
    final rows = <Object?>[
      for (final trackId in _localAudioOrder)
        if (_localAudioByTrackId[trackId] case final record?) record.toJson(),
    ];
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(<String, Object?>{'v': 1, 'tracks': rows}), flush: true);
    await tmp.rename(file.path);
  }

  Future<List<String>> _publishedLocalAudioTrackIds() async {
    await _ensureLocalAudioLoaded();
    if (_localAudioOrder.isEmpty) return const <String>[];
    final store = await _ensureOfflineStore();
    if (store == null) return const <String>[];
    final ids = <String>[];
    for (final trackId in _localAudioOrder) {
      final record = _localAudioByTrackId[trackId];
      if (record == null) continue;
      final snapshot = store.job(record.fileId);
      if (snapshot != null && snapshot.isPublished) ids.add(trackId);
    }
    return ids;
  }

  /// Plays [meta] through the local-file port when it is a verified local
  /// import, otherwise through the existing remote audio bridge. Local tracks
  /// never fall back to provider playback.
  Future<BloodAudioStatus?> _playTrackAudio(BloodTrackMeta meta, int positionMs) {
    final local = _localAudioByTrackId[meta.id];
    if (local != null) {
      final bridge = _audioBridge;
      if (bridge is! LocalAudioPort) return Future<BloodAudioStatus?>.value();
      return (bridge as LocalAudioPort).playLocal(
        localFileId: local.fileId,
        title: meta.title,
        artist: meta.artist,
        durationMs: meta.durationMs,
        positionMs: positionMs,
        artworkAsset: meta.artworkAsset,
      );
    }
    return _audioBridge.play(
      title: meta.title,
      artist: meta.artist,
      durationMs: meta.durationMs,
      positionMs: positionMs,
      artworkAsset: meta.artworkAsset,
      pluginId: meta.pluginId,
      providerId: meta.providerId,
      providerHandle: _providers?.nativeHandle,
    );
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
      final previousTransition = _playbackTransitionInFlight;
      _playbackTransitionInFlight = true;
      try {
        await _client.reconnect('$sessionId');
        final attached = await _client.attach();
        _applyAttachActive(attached);
        return await action();
      } finally {
        _playbackTransitionInFlight = previousTransition;
      }
    }
  }

  int _monotonicNowMsValue() => _monotonicNowMs?.call() ?? _positionStopwatch.elapsedMilliseconds;

  bool get _pollsNativePosition =>
      _nativePositionPolling ?? (Platform.isAndroid && _audioBridge is BloodAudioBridge);

  void _ensurePositionLoad(LoadRef load) {
    if (_positionCheckpoint.activeLoad == load) return;
    _positionCheckpoint.beginLoad(load, nowMs: _monotonicNowMsValue());
  }

  void _pollPositionCheckpoint() {
    if (_disposed ||
        !_started ||
        !_playing ||
        _seekRequestInFlight ||
        _playbackTransitionInFlight ||
        _endInProgress) {
      return;
    }
    final load = _activeLoad;
    if (load == null || _positionCheckpoint.activeLoad != load || _positionCheckpoint.seekPending) {
      return;
    }
    final generation = _positionCheckpoint.generation;
    final report = _positionCheckpoint.poll(
      generation: generation,
      nowMs: _monotonicNowMsValue(),
      positionMs: _positionMs,
    );
    if (report != null) {
      unawaited(_trackPositionReport(report, generation));
    }
  }

  Future<void> _trackPositionReport(PositionReport report, int generation) {
    late final Future<void> tracked;
    tracked = _sendPositionReport(report, generation).whenComplete(() {
      if (identical(_positionReportFuture, tracked)) {
        _positionReportFuture = null;
      }
    });
    _positionReportFuture = tracked;
    return tracked;
  }

  Future<void> _sendPositionReport(PositionReport report, int generation) async {
    try {
      final result = await _client.reportPosition(
        report.load,
        '${report.positionMs}',
        seekSerial: report.seekSerial,
      );
      if (result.changed &&
          result.load == report.load &&
          _activeLoad == report.load &&
          _positionCheckpoint.activeLoad == report.load &&
          _positionCheckpoint.generation == generation) {
        _positionCheckpoint.acknowledge(
          generation: generation,
          nowMs: _monotonicNowMsValue(),
          positionMs: report.positionMs,
        );
      } else {
        _positionCheckpoint.release(generation: generation, nowMs: _monotonicNowMsValue());
      }
    } catch (error) {
      _positionCheckpoint.release(generation: generation, nowMs: _monotonicNowMsValue());
      if (!_disposed) {
        debugPrint('[BloodHost] position report failed: ${_sanitizeEngineError(error.toString())}');
      }
    }
  }

  Future<void> _flushPositionCheckpoint() async {
    final load = _activeLoad;
    if (load == null ||
        _seekRequestInFlight ||
        _playbackTransitionInFlight ||
        _positionCheckpoint.seekPending) {
      return;
    }
    final generation = _positionCheckpoint.generation;
    final pending = _positionReportFuture;
    if (pending != null) await pending;
    if (_disposed ||
        _activeLoad != load ||
        _positionCheckpoint.generation != generation ||
        _seekRequestInFlight ||
        _playbackTransitionInFlight ||
        _positionCheckpoint.seekPending) {
      return;
    }
    final report = _positionCheckpoint.flush(generation: generation, positionMs: _positionMs);
    if (report != null) await _trackPositionReport(report, generation);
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
      _ensurePositionLoad(active.load);
    } else {
      _activeLoad = null;
      _playing = false;
      _positionCheckpoint.clear();
    }
    if (attached.playing case final playing? when playing.kind == 'track') {
      _currentTrackId = playing.id;
    }
  }

  Future<void> _refreshQueueFromHost() async {
    final list = await _withReattach(() => _client.queueListPaged(includeMode: true));
    _queueRows = list.entries;
    _selectedEntry = list.selected;
    if (list.shuffle case final shuffle?) {
      _shuffle = shuffle;
    }
    if (list.repeat case final repeat?) {
      _repeatMode = _repeatFromWire(repeat);
    }
    if (list.active case final active?) {
      final loadChanged = _activeLoad != active.load;
      _activeLoad = active.load;
      _ensurePositionLoad(active.load);
      if (loadChanged) {
        _positionMs = int.tryParse(active.positionMs) ?? _positionMs;
      }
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
    final revision = _libraryRevision;
    final saved = <String>[];
    final favs = <String>{};
    var offset = 0;
    String? rev;
    while (true) {
      final page = await _withReattach(
        () => _client.savedPage(start: '$offset', limit: '200', revision: rev),
      );
      if (revision != _libraryRevision) return;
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
      imported: _localAudioByTrackId.containsKey(meta.id),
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
    for (final id in _localAudioOrder) {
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
      if (_disposed ||
          !_started ||
          !_playing ||
          _currentTrackId == null ||
          _seekRequestInFlight ||
          _playbackTransitionInFlight ||
          _positionCheckpoint.seekPending ||
          _endInProgress) {
        return;
      }
      if (_pollsNativePosition) {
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
        _pollPositionCheckpoint();
      }
    });
  }

  Future<void> _syncPositionFromNative() async {
    final load = _activeLoad;
    if (load == null) return;
    final generation = _positionCheckpoint.generation;
    final st = await _audioBridge.status();
    if (st == null ||
        _disposed ||
        !_started ||
        !_playing ||
        _seekRequestInFlight ||
        _playbackTransitionInFlight ||
        _positionCheckpoint.seekPending ||
        _endInProgress ||
        _activeLoad != load ||
        _positionCheckpoint.activeLoad != load ||
        _positionCheckpoint.generation != generation) {
      return;
    }
    final engineError = st.engineError;
    if (engineError != null) {
      // Delayed engine failure surfaced via status polling: mirror the native
      // stopped state and surface the problem once.
      _playing = false;
      _positionCheckpoint.clear();
      debugPrint('[BloodHost] audio engine error (status): ${_sanitizeEngineError(engineError)}');
      _publishPlayerSnapshot(problem: _playbackProblemForEngineError(engineError));
      _publishPositionSnapshot();
      return;
    }
    final nextPos = st.positionMs >= 0 ? st.positionMs : _positionMs;
    if (nextPos != _positionMs) {
      _positionMs = nextPos;
      _publishPositionSnapshot();
    }
    _pollPositionCheckpoint();
  }

  /// Inspects the [BloodAudioStatus] returned by `_audioBridge.play`. When the
  /// engine reports a failure (or never entered the playing state) while the
  /// host optimistically set [_playing], resets playback state and returns the
  /// user-facing [PlaybackProblem] for the caller to publish. Returns null when
  /// playback started cleanly or no status was available (noop bridge).
  PlaybackProblem? _audioPlayProblem(BloodAudioStatus? status) {
    if (status == null || !_playing) return null;
    final error = status.engineError;
    if (error == null && status.playing) return null;
    _playing = false;
    _activeLoad = null;
    _positionCheckpoint.clear();
    debugPrint(
      '[BloodHost] audio play failed: '
      '${error == null ? 'engine did not enter playing state' : _sanitizeEngineError(error)}',
    );
    return _playbackProblemForEngineError(error);
  }

  /// Maps a native engine error message onto a user-facing [PlaybackProblem].
  static PlaybackProblem _playbackProblemForEngineError(String? error) {
    if (error != null && error.contains('No playable provider stream')) {
      return PlaybackProblem.unavailable;
    }
    return PlaybackProblem.failed;
  }

  /// Redacts raw URLs from engine error messages before logging; stream URLs
  /// must never cross into Dart logs per the host security invariant.
  static String _sanitizeEngineError(String error) =>
      error.replaceAll(RegExp(r'https?://\S+'), '[redacted-url]');

  void _handleAudioRemoteCommand(BloodAudioRemoteCommand command) {
    if (_disposed || !_started) return;
    switch (command.action) {
      case BloodAudioRemoteAction.play:
        if (!_playing) {
          unawaited(_togglePlayback());
        }
      case BloodAudioRemoteAction.pause:
        final error = command.error;
        if (error != null) {
          // Async engine failure (e.g. ExoPlayer / stream-resolve error): the
          // native bridge already stopped playback. Mirror that state and
          // surface the problem instead of toggling.
          debugPrint('[BloodHost] audio engine error: ${_sanitizeEngineError(error)}');
          if (_playing) {
            _playing = false;
            _positionCheckpoint.clear();
            _publishPlayerSnapshot(problem: _playbackProblemForEngineError(error));
            _publishPositionSnapshot();
          }
        } else if (_playing) {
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
    final active = _activeLoad;
    if (active == null || _endInProgress || active == _lastEndNotificationLoad) return;
    final generation = _positionCheckpoint.generation;
    _endInProgress = true;
    _lastEndNotificationLoad = active;
    try {
      await _serialized(() async {
        if (_disposed || _activeLoad != active || _positionCheckpoint.generation != generation) {
          return;
        }
        final result = await _endCapturedLoad(active);
        if (result == null ||
            _disposed ||
            _activeLoad != active ||
            _positionCheckpoint.generation != generation ||
            !result.changed) {
          return;
        }
        if (result.active == null) {
          _positionCheckpoint.clear();
          _activeLoad = null;
          _playing = false;
          _pausedPositionMs = 0;
          _positionMs = 0;
          if (continueWithSimilarTracks && _repeatMode == PlaybackRepeatMode.off) {
            final next = await _continueAfterQueue();
            if (_disposed) return;
            if (next != null && next.active != null) {
              await _adoptPlaybackTransition(next);
              return;
            }
          }
          await _audioBridge.pause(positionMs: 0);
          _publishPlayerSnapshot();
          _publishPositionSnapshot();
          return;
        }
        await _adoptPlaybackTransition(result);
      });
    } catch (error) {
      // A later timer/native notification may retry the same captured load.
      // Blood still fences a request whose reply was lost after applying it.
      if (_lastEndNotificationLoad == active) _lastEndNotificationLoad = null;
      if (!_disposed) {
        debugPrint('[BloodHost] natural end failed: ${_sanitizeEngineError(error.toString())}');
      }
    } finally {
      _endInProgress = false;
    }
  }

  // Called inside the serialized natural-end transition.
  // The core has already accepted the end and confirmed there is no next
  // occurrence. Never retry a lost append reply or advance a stale load.
  Future<PlaybackResult?> _continueAfterQueue() async {
    final seed = _currentTrackId;
    if (seed == null || _disposed) return null;
    final eligible = <String>{
      ..._savedTrackOrder,
      ..._seedOrder,
      for (final item in _remoteSearchItems.values)
        if (item.kind == 'track') deriveTrackId(item.pluginId, item.providerId),
    };
    final ids = selectNaturalEndRecommendations(
      seedTrackId: seed,
      catalog: [
        for (final meta in _catalog.values)
          if (meta.id == seed ||
              (eligible.contains(meta.id) &&
                  (_seedOrder.contains(meta.id) ||
                      ((meta.providerId?.isNotEmpty ?? false) &&
                          (meta.pluginId?.isNotEmpty ?? false)))))
            meta,
      ],
      queueTrackIds: [for (final row in _queueRows) row.trackId, ..._pendingContextTrackIds],
      recentTrackIds: [for (final entry in _history) entry.trackId],
      maxRecommendations: 10,
    );
    if (ids.isEmpty) return null;
    final pendingStart = _pendingContextTrackIds.length;
    _pendingContextTrackIds.addAll(ids);
    try {
      final appended = await _client.enqueueMany(ids);
      if (_disposed) return null;
      return await _client.play(appended.entry);
    } catch (error) {
      debugPrint(
        '[BloodHost] queue continuation failed: ${_sanitizeEngineError(error.toString())}',
      );
      if (!_disposed) {
        try {
          await _refreshQueueFromHost();
          _queueRevision++;
        } catch (_) {
          // A disconnected owner will refresh the queue on the next attach.
        }
      }
      return null;
    } finally {
      _pendingContextTrackIds.removeRange(pendingStart, pendingStart + ids.length);
    }
  }

  /// Ends exactly [active], retrying only a stale client attachment when the
  /// fresh attach still reports that same load. Stale loads are never retried.
  Future<PlaybackResult?> _endCapturedLoad(LoadRef active) async {
    try {
      return await _client.ended(active);
    } on BridgeRefusedException catch (error) {
      if (error.refusal == 'stale_load') return null;
      if (error.refusal != 'stale_client') rethrow;
    }
    await _client.reconnect('$sessionId');
    final attached = await _client.attach();
    _applyAttachActive(attached);
    if (_activeLoad != active) return null;
    try {
      return await _client.ended(active);
    } on BridgeRefusedException catch (error) {
      if (error.refusal == 'stale_load') return null;
      rethrow;
    }
  }

  Future<void> _adoptPlaybackTransition(PlaybackResult result) {
    final previousTransition = _playbackTransitionInFlight;
    _playbackTransitionInFlight = true;
    return _adoptPlaybackTransitionInner(result).whenComplete(() {
      _playbackTransitionInFlight = previousTransition;
    });
  }

  Future<void> _adoptPlaybackTransitionInner(PlaybackResult result) async {
    if (result.active case final active?) {
      _activeLoad = active.load;
      _ensurePositionLoad(active.load);
      _positionMs = int.tryParse(active.positionMs) ?? 0;
      _pausedPositionMs = _positionMs;
      _playing = true;
    }
    if (result.playing case final playing? when playing.kind == 'track') {
      _currentTrackId = playing.id;
    }
    await _refreshQueueFromHost();
    _queueRevision++;
    PlaybackProblem? playProblem;
    if (_currentTrackId case final trackId?) {
      final meta = metaForTrackId(trackId);
      final status = await _playTrackAudio(meta, _positionMs);
      playProblem = _audioPlayProblem(status);
      if (playProblem == null) {
        _recordListening(trackId);
      }
      // Persist promptly so an immediate force-stop keeps the now-playing
      // track's metadata on disk.
      await _flushTrackMetaPersist();
    }
    _publishPlayerSnapshot(problem: playProblem);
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
            await _startTrackInternal(command);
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

  ({List<String> suffix, LoadRef? entry}) _contextPlan(PlaybackCommand command, String trackId) {
    final received = command.queueIds;
    if (received == null || received.isEmpty) {
      return (suffix: const <String>[], entry: null);
    }
    final contextIds = <String>[for (final id in received) _canonicalTrackId(id)];
    final startsAtTapped = contextIds.first == trackId;
    var tappedIndex = contextIds.indexOf(trackId);
    if (startsAtTapped) tappedIndex = 0;
    if (tappedIndex < 0) {
      return (suffix: const <String>[], entry: null);
    }
    final missingMetadata = <String>{
      for (final id in contextIds)
        if (!_catalog.containsKey(id)) id,
    };

    LoadRef? matchedEntry;
    var matchedLength = 0;
    if (startsAtTapped && contextIds.length > 1) {
      var bestLength = 0;
      var bestIndex = -1;
      for (var i = 0; i < _queueRows.length; i++) {
        if (_queueRows[i].trackId != trackId) continue;
        var length = 1;
        while (length < contextIds.length &&
            i + length < _queueRows.length &&
            _queueRows[i + length].trackId == contextIds[length]) {
          length++;
        }
        if (length > bestLength) {
          bestLength = length;
          bestIndex = i;
        }
      }
      if (bestLength >= 2) {
        matchedLength = bestLength;
        matchedEntry = _queueRows[bestIndex].entry;
      }
    }
    var queuedPrefix = 0;
    for (var i = 1; i < matchedLength; i++) {
      if (!missingMetadata.contains(contextIds[i])) queuedPrefix++;
    }
    final suffix = computeQueueContextSuffix(
      contextTrackIds: contextIds,
      tappedIndex: tappedIndex,
      existingQueueTrackIds: <String>[
        for (final row in _queueRows) row.trackId,
        ..._pendingContextTrackIds,
      ],
      unplayableTrackIds: missingMetadata,
      queuedPrefix: queuedPrefix,
    );
    return (suffix: suffix, entry: matchedEntry);
  }

  Future<void> _startTrackInternal(PlaybackCommand command) async {
    final trackId = _canonicalTrackId(command.mediaId);
    final plan = _contextPlan(command, trackId);
    final contextSuffix = plan.suffix;
    _pendingContextTrackIds.addAll(contextSuffix);
    var preserveContextMetadata = false;
    try {
      LoadRef? entry = plan.entry;
      if (entry == null) {
        final selected = _selectedEntry;
        if (selected != null) {
          for (final row in _queueRows) {
            if (row.entry == selected && row.trackId == trackId) {
              entry = row.entry;
              break;
            }
          }
        }
        if (entry == null) {
          for (final row in _queueRows) {
            if (row.trackId == trackId) {
              entry = row.entry;
              break;
            }
          }
        }
      }
      if (entry == null) {
        final enqueued = await _withReattach(() => _client.enqueueTrack(trackId));
        entry = enqueued.entry;
      }
      final played = await _withReattach(() => _client.play(entry!));
      await _adoptPlaybackTransition(played);

      if (contextSuffix.isNotEmpty) {
        try {
          await _withReattach(() => _client.enqueueMany(contextSuffix));
        } catch (error) {
          if (!_disposed) {
            debugPrint(
              '[BloodHost] context enqueue failed: ${_sanitizeEngineError(error.toString())}',
            );
          }
        }
        try {
          final previousRows = _queueRows;
          await _refreshQueueFromHost();
          var changed = previousRows.length != _queueRows.length;
          if (!changed) {
            for (var i = 0; i < previousRows.length; i++) {
              if (previousRows[i] != _queueRows[i]) {
                changed = true;
                break;
              }
            }
          }
          if (changed) {
            _queueRevision++;
            _publishQueueChanged();
            _publishPlayerSnapshot();
          }
        } catch (error) {
          preserveContextMetadata = true;
          if (!_disposed) {
            debugPrint(
              '[BloodHost] context queue refresh failed: ${_sanitizeEngineError(error.toString())}',
            );
          }
        }
      }
    } finally {
      if (!preserveContextMetadata) {
        for (final id in contextSuffix) {
          _pendingContextTrackIds.remove(id);
        }
      }
    }
  }

  Future<void> _togglePlayback() => _serialized(() => _togglePlaybackInternal());

  Future<void> _togglePlaybackInternal({String? fallbackMediaId}) async {
    if (_playing && _activeLoad != null) {
      final active = _activeLoad!;
      _pausedPositionMs = _positionMs;
      await _flushPositionCheckpoint();
      _pausedPositionMs = _positionMs;
      await _audioBridge.pause(positionMs: _pausedPositionMs);
      await _withReattach(() => _client.pause(active));
      if (_activeLoad != active) return;
      _positionCheckpoint.clear();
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
      final previousTransition = _playbackTransitionInFlight;
      _playbackTransitionInFlight = true;
      await _resumePlaybackTransition(played, active).whenComplete(() {
        _playbackTransitionInFlight = previousTransition;
      });
      _pollPositionCheckpoint();
    }
  }

  Future<void> _resumePlaybackTransition(PlaybackResult played, ActivePlayback active) async {
    _activeLoad = active.load;
    _ensurePositionLoad(active.load);
    _playing = true;
    if (played.playing case final playing? when playing.kind == 'track') {
      _currentTrackId = playing.id;
    }
    if (_pausedPositionMs > 0) {
      _seekRequestInFlight = true;
      _positionCheckpoint.beginSeek();
      var serialRecorded = false;
      try {
        final sought = await _withReattach(() => _client.seek(active.load, '$_pausedPositionMs'));
        if (_disposed || _activeLoad != active.load) return;
        _positionCheckpoint.confirmSeek(sought.serial);
        serialRecorded = true;
        _positionMs = _pausedPositionMs;
      } finally {
        if (!serialRecorded &&
            _activeLoad == active.load &&
            _positionCheckpoint.activeLoad == active.load &&
            _positionCheckpoint.seekPending) {
          _positionCheckpoint.cancelSeek();
        }
        _seekRequestInFlight = false;
      }
    } else {
      _positionMs = int.tryParse(active.positionMs) ?? 0;
    }
    await _refreshQueueFromHost();
    PlaybackProblem? playProblem;
    if (_currentTrackId case final trackId?) {
      final meta = metaForTrackId(trackId);
      final status = await _playTrackAudio(meta, _positionMs);
      playProblem = _audioPlayProblem(status);
      // Persist promptly so an immediate force-stop keeps the now-playing
      // track's metadata on disk.
      await _flushTrackMetaPersist();
    }
    _publishPlayerSnapshot(problem: playProblem);
    _publishPositionSnapshot();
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
    if (active == null) {
      _positionCheckpoint.clear();
      _positionMs = clamped;
      _pausedPositionMs = clamped;
      await _audioBridge.seek(clamped);
      _publishPositionSnapshot();
      return;
    }

    _ensurePositionLoad(active);
    _positionCheckpoint.beginSeek();
    _seekRequestInFlight = true;
    var serialRecorded = false;
    var completed = false;
    var target = active;
    try {
      SeekResult sought;
      try {
        sought = await _withReattach(() => _client.seek(target, '$clamped'));
      } on BridgeRefusedException catch (error) {
        if (error.refusal != 'stale_load') rethrow;
        final attached = await _client.attach();
        _applyAttachActive(attached);
        final refreshed = _activeLoad;
        if (refreshed == null) return;
        if (refreshed != target) {
          target = refreshed;
          _positionCheckpoint.beginSeek();
        } else if (!_positionCheckpoint.seekPending) {
          _positionCheckpoint.beginSeek();
        }
        sought = await _client.seek(target, '$clamped');
      }
      if (_disposed || _activeLoad != target) return;
      _positionCheckpoint.confirmSeek(sought.serial);
      serialRecorded = true;
      _positionMs = clamped;
      _pausedPositionMs = clamped;
      await _audioBridge.seek(clamped);
      if (_disposed || _activeLoad != target) return;
      _publishPositionSnapshot();
      completed = true;
    } finally {
      if (!serialRecorded &&
          _activeLoad == target &&
          _positionCheckpoint.activeLoad == target &&
          _positionCheckpoint.seekPending) {
        _positionCheckpoint.cancelSeek();
      }
      _seekRequestInFlight = false;
    }
    if (completed) _pollPositionCheckpoint();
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

  static PlaybackRepeatMode _repeatFromWire(String mode) => switch (mode) {
    'all' => PlaybackRepeatMode.all,
    'one' => PlaybackRepeatMode.one,
    _ => PlaybackRepeatMode.off,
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
  static void _logProviderErrorDetail(String context, String operation, ProviderHostException e) {
    final buffer = StringBuffer('[BloodProvider] $context/$operation failed: code=${e.code}');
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
