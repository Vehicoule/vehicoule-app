import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha256;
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
import 'download_client.dart';
import 'local_audio_import.dart';
import 'local_folder_import.dart';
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
  _LocalAudioRecord({
    required this.trackId,
    required this.fileId,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.size,
    required this.sha256,
    this.origin = 'local-import',
    this.folderId,
    this.revoked = false,
  });

  final String trackId;
  final String fileId;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int size;
  final String sha256;

  /// `local-import` for an individual pick and `folder-import` for a copy
  /// first published by a folder scan. Membership is kept in the folder
  /// catalog because one digest can be shared by several folders.
  String origin;
  String? folderId;
  bool revoked;

  /// The original eight positions are the v1 row layout. V2 appends origin,
  /// folderId and revoked; readers accept a short v1 row as local-import.
  List<Object?> toJson() => <Object?>[
    trackId,
    fileId,
    title,
    artist,
    album,
    durationMs,
    size,
    sha256,
    origin,
    folderId,
    revoked,
  ];

  static _LocalAudioRecord? fromJson(Object? raw) {
    Object? value = raw;
    // Accept named rows as a courtesy to early v2 prototypes, while writing
    // the compact positional representation used by the existing catalog.
    if (value is Map) {
      value = <Object?>[
        value['trackId'] ?? value['track_id'],
        value['fileId'] ?? value['file_id'],
        value['title'],
        value['artist'],
        value['album'],
        value['durationMs'] ?? value['duration_ms'],
        value['size'],
        value['sha256'],
        value['origin'],
        value['folderId'] ?? value['folder_id'],
        value['revoked'],
      ];
    }
    if (value is! List || value.length < 8) return null;
    final trackId = value[0];
    final fileId = value[1];
    final title = value[2];
    final artist = value[3];
    final album = value[4];
    final durationMs = value[5];
    final size = value[6];
    final sha256 = value[7];
    final origin = value.length > 8 && value[8] != null ? value[8] : 'local-import';
    final folderId = value.length > 9 ? value[9] : null;
    final revoked = value.length > 10 && value[10] != null ? value[10] : false;
    if (trackId is! String || !BloodCoreHost._isCanonicalU64(trackId)) return null;
    if (fileId is! String || !BloodCoreHost._isCanonicalU64(fileId)) return null;
    if (title is! String || title.isEmpty) return null;
    if (artist is! String || album is! String) return null;
    if (durationMs is! int || durationMs <= 0) return null;
    if (size is! int || size <= 0 || size > BloodCoreHost._maxLocalAudioBytes) return null;
    if (sha256 is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) return null;
    if (origin is! String || (origin != 'local-import' && origin != 'folder-import')) {
      return null;
    }
    if (folderId != null && (folderId is! String || !BloodCoreHost._isCanonicalU64(folderId))) {
      return null;
    }
    if (revoked is! bool) return null;
    return _LocalAudioRecord(
      trackId: trackId,
      fileId: fileId,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      size: size,
      sha256: sha256,
      origin: origin,
      folderId: folderId as String?,
      revoked: revoked,
    );
  }
}

/// Durable host-side folder row. Grant material is deliberately absent:
/// native owns it and only the opaque folder identity crosses the channel.
final class _LocalFolderRecord {
  _LocalFolderRecord({
    required this.folderId,
    required this.title,
    this.revoked = false,
    this.failed = false,
    List<String>? fileIds,
  }) : fileIds = fileIds ?? <String>[];

  final String folderId;
  String title;
  bool revoked;
  bool failed;
  final List<String> fileIds;

  Map<String, Object?> toJson() => <String, Object?>{
    'folderId': folderId,
    'title': title,
    'revoked': revoked,
    'failed': failed,
    'fileIds': List<String>.of(fileIds),
  };

  static _LocalFolderRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final folderId = raw['folderId'];
    final title = raw['title'];
    final revoked = raw['revoked'] ?? false;
    final failed = raw['failed'] ?? false;
    final rawFileIds = raw['fileIds'] ?? const <Object?>[];
    if (folderId is! String || !BloodCoreHost._isCanonicalU64(folderId)) return null;
    if (title is! String || title.isEmpty || utf8.encode(title).length > 512) return null;
    if (revoked is! bool || failed is! bool || rawFileIds is! List) return null;
    final fileIds = <String>[];
    final seen = <String>{};
    for (final id in rawFileIds) {
      if (id is! String || !BloodCoreHost._isCanonicalU64(id)) return null;
      if (seen.add(id)) fileIds.add(id);
    }
    return _LocalFolderRecord(
      folderId: folderId,
      title: title,
      revoked: revoked,
      failed: failed,
      fileIds: fileIds,
    );
  }
}

/// Result of the shared single/folder staged-audio publish pipeline.
final class _LocalAudioPublishResult {
  const _LocalAudioPublishResult(this.result, {this.record, this.changed = false});

  final AudioImportResult result;
  final _LocalAudioRecord? record;
  final bool changed;
}

enum _LocalFileCheck { valid, invalid, unknown }

/// Live scan fencing and ordered event processing state.
final class _FolderScanState {
  _FolderScanState({
    required this.folderId,
    required this.scanId,
    required this.rescan,
    required Iterable<String> membershipSnapshot,
  }) : membershipSnapshot = Set<String>.of(membershipSnapshot);

  final String folderId;
  final String scanId;
  final bool rescan;
  final Set<String> membershipSnapshot;
  final Set<String> seenFileIds = <String>{};
  final Set<String> seenDigests = <String>{};
  final Completer<FolderResult> terminal = Completer<FolderResult>();
  Future<void> eventChain = Future<void>.value();
  bool finished = false;
  FolderResult? result;
  String? progressSeen;
  String? progressImported;
  String? progressSkipped;
  String? progressBytes;
}

/// Durable metadata for one host-minted provider download job.
///
/// [jobId] and [sourceId] are canonical u64 identities minted by the host and
/// shared with Blood (`download.*` ops) and the native download adapter;
/// [attempt] is the current attempt serial every native callback is fenced on
/// (D34). [phase] mirrors the Blood `DownloadPhase` names minus `idle`. Only
/// identities, phase and host-measured byte counts are stored — never a URL,
/// header, filesystem path or credential.
final class _DownloadRecord {
  _DownloadRecord({
    required this.jobId,
    required this.sourceId,
    required this.trackId,
    required this.pluginId,
    required this.providerId,
    required this.attempt,
    required this.phase,
    required this.bytes,
    this.totalBytes,
    this.sha256,
  });

  final String jobId;
  final String sourceId;
  final String trackId;
  final String pluginId;
  final String providerId;
  String attempt;
  String phase;
  String bytes;
  String? totalBytes;
  String? sha256;

  /// Every phase a catalog record may carry.
  static const Set<String> phases = <String>{
    'active',
    'paused',
    'verifying',
    'published',
    'cancelled',
    'failed',
    'revoked',
  };

  List<Object?> toJson() => <Object?>[
    jobId,
    sourceId,
    trackId,
    pluginId,
    providerId,
    attempt,
    phase,
    bytes,
    totalBytes,
    sha256,
  ];

  static bool _isProviderToken(Object? value) {
    if (value is! String || value.isEmpty) return false;
    if (utf8.encode(value).length > 256) return false;
    return !value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
  }

  static _DownloadRecord? fromJson(Object? raw) {
    if (raw is! List || raw.length < 8) return null;
    final jobId = raw[0];
    final sourceId = raw[1];
    final trackId = raw[2];
    final pluginId = raw[3];
    final providerId = raw[4];
    final attempt = raw[5];
    final phase = raw[6];
    final bytes = raw[7];
    final totalBytes = raw.length > 8 ? raw[8] : null;
    final sha256 = raw.length > 9 ? raw[9] : null;
    if (jobId is! String || !BloodCoreHost._isCanonicalU64(jobId)) return null;
    if (sourceId is! String || !BloodCoreHost._isCanonicalU64(sourceId)) return null;
    if (trackId is! String || !BloodCoreHost._isCanonicalU64(trackId)) return null;
    if (!_isProviderToken(pluginId) || !_isProviderToken(providerId)) return null;
    if (attempt is! String || !BloodCoreHost._isCanonicalU64(attempt)) return null;
    if (phase is! String || !phases.contains(phase)) return null;
    if (bytes is! String || !BloodCoreHost._isCanonicalU64(bytes)) return null;
    if (totalBytes != null &&
        (totalBytes is! String || !BloodCoreHost._isCanonicalU64(totalBytes))) {
      return null;
    }
    if (sha256 != null && (sha256 is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256))) {
      return null;
    }
    return _DownloadRecord(
      jobId: jobId,
      sourceId: sourceId,
      trackId: trackId,
      pluginId: pluginId,
      providerId: providerId,
      attempt: attempt,
      phase: phase,
      bytes: bytes,
      totalBytes: totalBytes as String?,
      sha256: sha256 as String?,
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
    BloodDownloadClient? downloadClient,
    BloodLocalFolderPicker? folderClient,
    BloodLocalFolderPicker? localFolderClient,
    List<BloodTrackMeta>? seedCatalog,
    String? supportDirectory,
    Duration timeout = const Duration(seconds: 10),
    Duration folderScanTimeout = const Duration(minutes: 10),
    this._positionTickInterval = const Duration(milliseconds: 500),
    bool? includeSeedWhenLibraryEmpty,
    bool continueWithSimilarTracks = false,
    this._monotonicNowMs,
    this._nativePositionPolling,
  }) : _audioBridge = audioBridge ?? NoopBloodAudioBridge(),
       _downloadClient = downloadClient,
       _ownsDownloadClient = downloadClient == null,
       _folderClient = folderClient ?? localFolderClient,
       _ownsFolderClient = (folderClient ?? localFolderClient) == null,
       _folderScanTimeout = folderScanTimeout,
       includeSeedWhenLibraryEmpty =
           includeSeedWhenLibraryEmpty ?? (seedCatalog?.isNotEmpty ?? false),
       _supportDirectory = supportDirectory {
    if (sessionId <= 0) {
      throw ArgumentError.value(sessionId, 'sessionId', 'must be positive');
    }
    if (folderScanTimeout <= Duration.zero) {
      throw ArgumentError.value(folderScanTimeout, 'folderScanTimeout', 'must be positive');
    }
    if (folderClient != null &&
        localFolderClient != null &&
        !identical(folderClient, localFolderClient)) {
      throw ArgumentError('pass only one of folderClient and localFolderClient');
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
  bool _disposing = false;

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
  final Map<String, _LocalAudioRecord> _localAudioBySha256 = <String, _LocalAudioRecord>{};
  final List<String> _localAudioOrder = <String>[];
  final Set<String> _usedLocalFileIds = <String>{};
  OfflineStore? _offlineStore;
  bool _localAudioLoaded = false;
  Future<void>? _localAudioLoading;
  Future<void> _localAudioCatalogWriteChain = Future<void>.value();

  // Durable folder catalog and native folder-client lifecycle. The client is
  // lazy for the same reason as downloads: headless hosts must not touch real
  // platform channels merely because start() was called.
  static const int _maxLocalFolderCatalogEntries = 500;
  final Map<String, _LocalFolderRecord> _localFoldersById = <String, _LocalFolderRecord>{};
  final List<String> _localFolderOrder = <String>[];
  final Set<String> _usedFolderIds = <String>{};
  final Set<String> _usedScanIds = <String>{};
  final Map<String, _FolderScanState> _activeFolderScans = <String, _FolderScanState>{};
  bool _localFoldersLoaded = false;
  Future<void>? _localFoldersLoading;
  Future<void> _localFolderCatalogWriteChain = Future<void>.value();
  BloodLocalFolderPicker? _folderClient;
  final bool _ownsFolderClient;
  final Duration _folderScanTimeout;
  StreamSubscription<BloodLocalFolderEvent>? _folderEventsSub;
  int _lastFolderId = 0;
  int _lastScanId = 0;

  // Provider download catalog. Durable metadata for host-minted download
  // jobs; the native adapter owns transfer bytes and the published files
  // under offline-v1/. Records never carry URLs, headers, paths or
  // credentials. Writes are atomic (tmp + rename) and serialized through
  // [_downloadCatalogWriteChain].
  static const int _maxDownloadCatalogEntries = 2000;
  final Map<String, _DownloadRecord> _downloadsByJobId = <String, _DownloadRecord>{};
  final List<String> _downloadOrder = <String>[];
  bool _downloadsLoaded = false;
  Future<void>? _downloadsLoading;
  BloodDownloadClient? _downloadClient;
  final bool _ownsDownloadClient;
  StreamSubscription<BloodDownloadEvent>? _downloadEventsSub;
  Future<void> _downloadCatalogWriteChain = Future<void>.value();
  final Map<String, int> _downloadLastPumpMs = <String, int>{};
  final Map<String, int> _downloadLastPublishMs = <String, int>{};
  final Map<String, int> _downloadLastPersistMs = <String, int>{};

  /// Set when a throttled progress persist was deferred; cleared by the next
  /// [_persistDownloadsCatalog] write and flushed on [dispose].
  bool _downloadCatalogDirty = false;

  /// Every job/source identity minted this session or loaded from disk.
  /// Blood identities are single-use per session, so minted IDs are never
  /// reused even after their catalog record is removed.
  final Set<String> _usedDownloadIds = <String>{};

  /// Per-job ordered chain of best-effort Blood `download.event` pumps so
  /// progress/complete/verified always reach the core in arrival order.
  final Map<String, Future<void>> _downloadPumpChains = <String, Future<void>>{};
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
      await _ensureLocalFoldersLoaded();
      await _ensureDownloadsLoaded();
      await _reconcileLocalAudioAndFolders();
      // The platform-channel download client is created lazily: at start only
      // when a client was injected or the durable catalog holds records to
      // reconcile (headless tests without native channels never touch real
      // channels), and otherwise on the first download flow, before any
      // native job can emit events.
      if (_downloadClient != null || _downloadsByJobId.isNotEmpty) {
        _ensureDownloadClient();
        await _reconcileDownloads();
      }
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
    if (_disposed || _disposing) return;
    _disposing = true;
    _positionTimer?.cancel();
    _positionTimer = null;
    // Fence folder waiters before waiting for the host serial chain. Native
    // cancellation is best-effort; late events are ignored by the scan fence.
    final activeFolderScans = List<_FolderScanState>.of(_activeFolderScans.values);
    for (final scan in activeFolderScans) {
      _completeFolderScan(scan, FolderResult.cancelled);
      final client = _folderClient;
      if (client != null) {
        unawaited(
          client.cancelScan(scan.folderId, scan.scanId).catchError((Object _) {
            return BloodLocalFolderReply(
              folderId: scan.folderId,
              scanId: scan.scanId,
              state: 'cancelled',
            );
          }),
        );
      }
    }
    try {
      await _folderEventsSub?.cancel();
    } catch (_) {}
    _folderEventsSub = null;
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
    try {
      await _downloadEventsSub?.cancel();
    } catch (_) {
      // Best-effort download event unsubscription.
    }
    _downloadEventsSub = null;
    if (_ownsDownloadClient) {
      try {
        await _downloadClient?.dispose();
      } catch (_) {
        // Best-effort download client shutdown.
      }
    }
    _downloadClient = null;
    if (_ownsFolderClient) {
      try {
        await _folderClient?.dispose();
      } catch (_) {
        // Best-effort folder client shutdown.
      }
    }
    _folderClient = null;
    // Flush any progress bytes deferred by the persist throttle (P3) before
    // awaiting the write chain, so a dispose never loses the latest counts.
    if (_downloadCatalogDirty) {
      await _persistDownloadsCatalog();
    }
    try {
      await _downloadCatalogWriteChain;
    } catch (_) {
      // Best-effort catalog flush before teardown.
    }
    try {
      await _localFolderCatalogWriteChain;
      await _localAudioCatalogWriteChain;
    } catch (_) {
      // Best-effort local catalog flush before teardown.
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
  /// The caller retains ownership of the single-pick staging file. Folder
  /// events use the same pipeline with `deleteStaged: true`.
  Future<AudioImportResult> importLocalAudio(PickedLocalAudio picked) {
    return _serialized(() async {
      final outcome = await _publishStagedAudio(picked, origin: 'local-import');
      if (outcome.changed) {
        _libraryRevision++;
        _publishPlayerSnapshot();
      }
      return outcome.result;
    });
  }

  /// Shared verified-publish path for individual picks and folder events.
  /// The staged digest is checked before digest dedup, so a duplicate event
  /// cannot launder unverified bytes into an existing membership.
  Future<_LocalAudioPublishResult> _publishStagedAudio(
    PickedLocalAudio picked, {
    required String origin,
    String? folderId,
    bool deleteStaged = false,
    void Function(String actualSha256)? onDigestVerified,
  }) async {
    try {
      if (_disposed) {
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }
      final supportDir = _supportDirectory;
      if (supportDir == null || supportDir.isEmpty) {
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }
      if ((origin != 'local-import' && origin != 'folder-import') ||
          (origin == 'folder-import' && (folderId == null || !_isCanonicalU64(folderId))) ||
          (origin == 'local-import' && folderId != null)) {
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }
      if (!await _validateStagedAudioFile(picked, supportDir)) {
        return const _LocalAudioPublishResult(AudioImportResult.invalidAudio);
      }
      final actualSha256 = await _hashLocalFile(picked.file).timeout(const Duration(seconds: 30));
      onDigestVerified?.call(actualSha256);
      final digestMatches = actualSha256 == picked.sha256;

      await _ensureLocalAudioLoaded();
      final store = await _ensureOfflineStore();
      if (store == null) {
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }

      // A mismatch still goes through OfflineStore so its terminal failure and
      // manifest cleanup retain the established single-import behavior. It is
      // never eligible for digest dedup.
      final existing = digestMatches ? _localAudioBySha256[actualSha256] : null;
      if (existing != null && !existing.revoked) {
        final check = await _checkLocalRecordPublishedFile(existing, store);
        if (check == _LocalFileCheck.unknown) {
          // A transient verification error must not revoke a good copy or
          // publish a duplicate under a new identity. Leave everything intact
          // and report failure so the caller can retry.
          return const _LocalAudioPublishResult(AudioImportResult.failed);
        }
        if (check == _LocalFileCheck.valid) {
          // Reuse is membership-only. In particular, a folder duplicate must
          // not erase the origin of an earlier individual import; folder rows
          // own the many-to-many membership relation.
          var metadataChanged = false;
          if (origin == 'folder-import' &&
              existing.origin == 'folder-import' &&
              existing.folderId == null) {
            existing.folderId = folderId;
            metadataChanged = true;
            await _writeLocalAudioCatalog();
          }
          return _LocalAudioPublishResult(
            AudioImportResult.imported,
            record: existing,
            changed: metadataChanged,
          );
        }
        // A catalog hit is not sufficient after tampering. Hide and unlink
        // the bad copy, then publish the newly verified staged bytes afresh.
        await _markLocalAudioRevoked(existing);
      }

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
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }
      if (snapshot.state != OfflineJobState.completed) {
        final invalid =
            snapshot.failureReason == 'digest mismatch' ||
            snapshot.failureReason == 'size mismatch' ||
            snapshot.failureReason?.startsWith('byte overflow') == true;
        try {
          await store.removeFile(fileId);
        } catch (_) {
          // Terminal failed jobs are reconciled on the next open.
        }
        return _LocalAudioPublishResult(
          invalid ? AudioImportResult.invalidAudio : AudioImportResult.failed,
        );
      }

      final record = _LocalAudioRecord(
        trackId: trackId,
        fileId: fileId,
        title: picked.title,
        artist: picked.artist,
        album: picked.album,
        durationMs: picked.durationMs,
        size: picked.size,
        sha256: actualSha256,
        origin: origin,
        folderId: folderId,
      );
      _registerLocalAudioRecord(record);
      try {
        await _writeLocalAudioCatalog();
      } catch (error) {
        _localAudioByTrackId.remove(trackId);
        _localAudioOrder.remove(trackId);
        _localAudioBySha256.remove(actualSha256);
        _catalog.remove(trackId);
        try {
          await store.removeFile(fileId);
        } catch (_) {
          // Best-effort rollback of a published copy with no catalog row.
        }
        debugPrint('[BloodHost] local audio catalog persist failed: $error');
        return const _LocalAudioPublishResult(AudioImportResult.failed);
      }
      await _beginAndVerifyLocalFile(record);
      return _LocalAudioPublishResult(AudioImportResult.imported, record: record, changed: true);
    } on TimeoutException {
      return const _LocalAudioPublishResult(AudioImportResult.invalidAudio);
    } on OfflineStoreException {
      return const _LocalAudioPublishResult(AudioImportResult.failed);
    } on FileSystemException {
      return const _LocalAudioPublishResult(AudioImportResult.failed);
    } catch (error) {
      debugPrint('[BloodHost] local audio import failed: $error');
      return const _LocalAudioPublishResult(AudioImportResult.failed);
    } finally {
      if (deleteStaged) await _deleteFolderStagedFile(picked.file);
    }
  }

  Future<bool> _validateStagedAudioFile(PickedLocalAudio picked, String supportDir) async {
    if (picked.size <= 0 ||
        picked.size > _maxLocalAudioBytes ||
        picked.durationMs <= 0 ||
        picked.title.isEmpty ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(picked.sha256)) {
      return false;
    }
    final fileName = picked.file.uri.pathSegments.last;
    if (!RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.part$',
    ).hasMatch(fileName)) {
      return false;
    }
    final incoming = Directory(
      '$supportDir${Platform.pathSeparator}offline-v1${Platform.pathSeparator}incoming',
    );
    if (picked.file.absolute.parent.path != incoming.absolute.path) return false;
    final type = await FileSystemEntity.type(picked.file.path, followLinks: false);
    if (type != FileSystemEntityType.file) return false;
    return await picked.file.length() == picked.size;
  }

  Future<String> _hashLocalFile(File file) async =>
      (await sha256.bind(file.openRead()).single).toString();

  Future<void> _deleteFolderStagedFile(File file) async {
    try {
      final supportDir = _supportDirectory;
      if (supportDir == null || supportDir.isEmpty) return;
      final fileName = file.uri.pathSegments.last;
      if (!RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.part$',
      ).hasMatch(fileName)) {
        return;
      }
      final incoming = Directory(
        '$supportDir${Platform.pathSeparator}offline-v1${Platform.pathSeparator}incoming',
      );
      if (file.absolute.parent.path != incoming.absolute.path) return;
      if (await FileSystemEntity.type(file.path, followLinks: false) == FileSystemEntityType.file) {
        await file.delete();
      }
    } catch (_) {
      // Staging cleanup is best-effort and never changes the import result.
    }
  }

  Future<_LocalFileCheck> _checkLocalRecordPublishedFile(
    _LocalAudioRecord record,
    OfflineStore store,
  ) async {
    try {
      final snapshot = store.job(record.fileId);
      if (snapshot == null || !snapshot.isPublished) return _LocalFileCheck.invalid;
      final file = _publishedLocalAudioFile(record.fileId);
      if (file == null) return _LocalFileCheck.invalid;
      final type = await FileSystemEntity.type(
        file.path,
        followLinks: false,
      ).timeout(const Duration(seconds: 10));
      if (type != FileSystemEntityType.file) return _LocalFileCheck.invalid;
      final length = await file.length().timeout(const Duration(seconds: 10));
      if (length != record.size) return _LocalFileCheck.invalid;
      final digest = await _hashLocalFile(file).timeout(const Duration(seconds: 30));
      return digest == record.sha256 ? _LocalFileCheck.valid : _LocalFileCheck.invalid;
    } on TimeoutException {
      return _LocalFileCheck.unknown;
    } on FileSystemException {
      return _LocalFileCheck.unknown;
    } catch (_) {
      return _LocalFileCheck.unknown;
    }
  }

  File? _publishedLocalAudioFile(String fileId) {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty || !_isCanonicalU64(fileId)) return null;
    return File(
      '$dir${Platform.pathSeparator}offline-v1${Platform.pathSeparator}files${Platform.pathSeparator}$fileId.bin',
    );
  }

  File? get _localFoldersFile {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}local_folders_catalog.json');
  }

  Future<void> _ensureLocalFoldersLoaded() {
    if (_localFoldersLoaded) return Future<void>.value();
    return _localFoldersLoading ??= _loadLocalFoldersCatalog().whenComplete(() {
      _localFoldersLoading = null;
    });
  }

  Future<void> _loadLocalFoldersCatalog() async {
    final file = _localFoldersFile;
    final records = <_LocalFolderRecord>[];
    final seenFolderIds = <String>{};
    if (file != null) {
      try {
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            final folders = decoded['folders'];
            if (folders is List) {
              for (final raw in folders) {
                final record = _LocalFolderRecord.fromJson(raw);
                if (record == null || !seenFolderIds.add(record.folderId)) continue;
                records.add(record);
                if (records.length >= _maxLocalFolderCatalogEntries) break;
              }
            }
          }
        }
      } catch (error) {
        debugPrint('[BloodHost] local folders catalog rehydrate failed: $error');
        records.clear();
      }
    }
    for (final record in records) {
      _localFoldersById[record.folderId] = record;
      _localFolderOrder.add(record.folderId);
      _usedFolderIds.add(record.folderId);
      final numeric = int.tryParse(record.folderId);
      if (numeric != null && numeric > _lastFolderId) _lastFolderId = numeric;
    }
    _localFoldersLoaded = true;
  }

  /// Atomic tmp+rename publication on a serialized chain. Errors propagate to
  /// the active operation so callers never report a durable change that did
  /// not reach disk; the chain itself stays usable for the next write.
  Future<void> _persistLocalFoldersCatalog() {
    final file = _localFoldersFile;
    if (file == null) return Future<void>.value();
    final next = _localFolderCatalogWriteChain.then((_) async {
      final order = _localFolderOrder.length > _maxLocalFolderCatalogEntries
          ? _localFolderOrder.sublist(_localFolderOrder.length - _maxLocalFolderCatalogEntries)
          : _localFolderOrder;
      final rows = <Object?>[
        for (final folderId in order)
          if (_localFoldersById[folderId] case final record?) record.toJson(),
      ];
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(<String, Object?>{'v': 1, 'folders': rows}), flush: true);
      await tmp.rename(file.path);
    });
    _localFolderCatalogWriteChain = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  void _putLocalFolderRecord(_LocalFolderRecord record) {
    final isNew = !_localFoldersById.containsKey(record.folderId);
    _localFoldersById[record.folderId] = record;
    if (isNew) _localFolderOrder.add(record.folderId);
    _usedFolderIds.add(record.folderId);
    final numeric = int.tryParse(record.folderId);
    if (numeric != null && numeric > _lastFolderId) _lastFolderId = numeric;
  }

  String _mintFolderId() {
    var candidate = DateTime.now().microsecondsSinceEpoch;
    if (candidate <= _lastFolderId) candidate = _lastFolderId + 1;
    if (candidate <= 0) candidate = 1;
    while (true) {
      final id = '$candidate';
      candidate += 1;
      if (!_isCanonicalU64(id) ||
          _usedFolderIds.contains(id) ||
          _usedScanIds.contains(id) ||
          _usedLocalFileIds.contains(id) ||
          _usedDownloadIds.contains(id) ||
          _localFoldersById.containsKey(id)) {
        continue;
      }
      _usedFolderIds.add(id);
      _lastFolderId = int.tryParse(id) ?? _lastFolderId;
      return id;
    }
  }

  String _mintScanId() {
    var candidate = DateTime.now().microsecondsSinceEpoch;
    if (candidate <= _lastScanId) candidate = _lastScanId + 1;
    if (candidate <= 0) candidate = 1;
    while (true) {
      final id = '$candidate';
      candidate += 1;
      if (!_isCanonicalU64(id) ||
          _usedScanIds.contains(id) ||
          _usedFolderIds.contains(id) ||
          _usedLocalFileIds.contains(id) ||
          _usedDownloadIds.contains(id) ||
          _activeFolderScans.values.any((scan) => scan.scanId == id)) {
        continue;
      }
      _usedScanIds.add(id);
      _lastScanId = int.tryParse(id) ?? _lastScanId;
      return id;
    }
  }

  BloodLocalFolderPicker? _ensureFolderClient() {
    final existing = _folderClient;
    if (existing != null) {
      final supportDir = _supportDirectory;
      if (supportDir != null && supportDir.isNotEmpty) {
        existing.attachSupportDirectory(supportDir);
      }
      _startFolderEventListening();
      return existing;
    }
    final supportDir = _supportDirectory;
    if (supportDir == null || supportDir.isEmpty) return null;
    final created = BloodLocalFolderPicker(supportDirectory: supportDir);
    _folderClient = created;
    _startFolderEventListening();
    return created;
  }

  void _startFolderEventListening() {
    if (_disposed || _folderEventsSub != null) return;
    final client = _folderClient;
    if (client == null) return;
    _folderEventsSub = client.events.listen(
      _handleLocalFolderEvent,
      onError: (Object error) {
        if (!_disposed) debugPrint('[BloodHost] folder event stream error: $error');
      },
    );
  }

  /// Picks a native folder grant and runs one fenced scan to its terminal
  /// state. The native picker may return an existing folderId for a regrant.
  Future<FolderResult> pickAndScanFolder() async {
    String? requestedFolderId;
    try {
      if (_disposed) return FolderResult.failed;
      await _ensureLocalAudioLoaded();
      await _ensureLocalFoldersLoaded();
      final client = _ensureFolderClient();
      if (client == null) return FolderResult.failed;
      requestedFolderId = _mintFolderId();
      final picked = await client.pickFolder(folderId: requestedFolderId);
      if (picked == null) return FolderResult.cancelled;
      // A native tree dedup may return an existing folderId with either pick
      // state; that identity is authoritative and is never path material.
      final folderId = picked.folderId;
      final scan = await _serialized(() async {
        if (_disposed) return null;
        final existing = _localFoldersById[folderId];
        if (existing == null && _localFolderOrder.length >= _maxLocalFolderCatalogEntries) {
          return null;
        }
        final row =
            existing ?? _LocalFolderRecord(folderId: folderId, title: picked.title ?? 'Folder');
        final folderChanged =
            existing == null ||
            row.title != (picked.title ?? row.title) ||
            row.revoked ||
            row.failed;
        final previousTitle = existing?.title;
        final previousRevoked = existing?.revoked;
        final previousFailed = existing?.failed;
        row.title = picked.title ?? row.title;
        if (existing == null) _putLocalFolderRecord(row);
        // Every successful pick is a fresh grant. Android reports `granted`
        // for a same-ID regrant, while macOS reports `regranted`; both clear
        // stale revocation/failure flags.
        row.revoked = false;
        row.failed = false;
        try {
          await _persistLocalFoldersCatalog();
        } catch (_) {
          if (existing == null) {
            _localFoldersById.remove(folderId);
            _localFolderOrder.remove(folderId);
            _usedFolderIds.remove(folderId);
          } else {
            existing.title = previousTitle!;
            existing.revoked = previousRevoked!;
            existing.failed = previousFailed!;
          }
          rethrow;
        }
        if (folderChanged) {
          // A granted row is visible before its first terminal scan event;
          // advance the revision now so existing page walks cannot observe it
          // under the previous library snapshot.
          _libraryRevision++;
          _publishPlayerSnapshot();
        }
        return _startFolderScanLocked(row, rescan: existing != null);
      });
      if (scan == null) {
        // Do not leave a native grant behind when the host catalog is full or
        // the host was disposed while the picker was open.
        try {
          await client.stopFolder(folderId);
        } catch (_) {}
        return FolderResult.failed;
      }
      return await _awaitFolderScan(scan);
    } on BloodLocalFolderException catch (error) {
      await _markFolderPickError(requestedFolderId, error);
      return _folderResultForError(error);
    } catch (error) {
      debugPrint('[BloodHost] folder pick failed: $error');
      return FolderResult.failed;
    }
  }

  Future<void> _markFolderPickError(String? folderId, BloodLocalFolderException error) async {
    if (folderId == null || (error.code != 'revoked' && error.code != 'failed')) return;
    try {
      await _serialized(() async {
        final row = _localFoldersById[folderId];
        if (row == null) return;
        if (error.code == 'revoked') {
          row.revoked = true;
        } else {
          row.failed = true;
        }
        await _persistLocalFoldersCatalog();
        _libraryRevision++;
        _publishPlayerSnapshot();
      });
    } catch (_) {
      // The original native result remains the primary outcome.
    }
  }

  /// Alias used by scope installers that mirror the legacy pickFolder name.
  Future<FolderResult> pickFolder() => pickAndScanFolder();

  Future<FolderResult> rescanFolder(String folderId) async {
    if (!_isCanonicalU64(folderId)) return FolderResult.failed;
    try {
      await _ensureLocalAudioLoaded();
      await _ensureLocalFoldersLoaded();
      final scan = await _serialized(() async {
        final row = _localFoldersById[folderId];
        if (row == null || _disposed) return null;
        return _startFolderScanLocked(row, rescan: true);
      });
      if (scan == null) return FolderResult.failed;
      return await _awaitFolderScan(scan);
    } on BloodLocalFolderException catch (error) {
      return _folderResultForError(error);
    } catch (error) {
      debugPrint('[BloodHost] folder rescan failed: $error');
      return FolderResult.failed;
    }
  }

  Future<FolderResult> stopFolder(String folderId) async {
    if (!_isCanonicalU64(folderId)) return FolderResult.failed;
    try {
      await _ensureLocalAudioLoaded();
      await _ensureLocalFoldersLoaded();
      return await _serialized(() async {
        final client = _ensureFolderClient();
        if (client == null || _disposed) return FolderResult.failed;
        final BloodLocalFolderReply reply;
        try {
          reply = await client.stopFolder(folderId);
        } on BloodLocalFolderException catch (error) {
          return _folderResultForError(error);
        }
        if (reply.folderId != folderId || reply.state != 'stopped') {
          return FolderResult.failed;
        }
        final active = _activeFolderScans[folderId];
        if (active != null) _completeFolderScan(active, FolderResult.cancelled);
        final row = _localFoldersById[folderId];
        if (row == null) return FolderResult.completed;

        final rowIndex = _localFolderOrder.indexOf(folderId);
        _localFoldersById.remove(folderId);
        _localFolderOrder.remove(folderId);
        var audioChanged = false;
        final changedFolderIds = <_LocalAudioRecord, String?>{};
        final affectedFileIds = Set<String>.of(row.fileIds);
        for (final record in _localAudioByTrackId.values) {
          if (!affectedFileIds.contains(record.fileId) && record.folderId != folderId) continue;
          _LocalFolderRecord? remaining;
          for (final otherId in _localFolderOrder) {
            final other = _localFoldersById[otherId];
            if (other != null && other.fileIds.contains(record.fileId)) {
              remaining = other;
              break;
            }
          }
          final nextFolderId = remaining?.folderId;
          if (record.folderId != nextFolderId) {
            changedFolderIds[record] = record.folderId;
            record.folderId = nextFolderId;
            audioChanged = true;
          }
        }
        try {
          await _persistLocalFoldersCatalog();
        } catch (error) {
          _localFoldersById[folderId] = row;
          _localFolderOrder.insert(rowIndex < 0 ? 0 : rowIndex, folderId);
          for (final entry in changedFolderIds.entries) {
            entry.key.folderId = entry.value;
          }
          rethrow;
        }
        if (audioChanged) {
          try {
            await _writeLocalAudioCatalog();
          } catch (error) {
            // The folder stop is already durable; the stale audio row only
            // affects metadata bookkeeping and is repaired on the next edit.
            debugPrint('[BloodHost] local audio catalog persist after stop failed: $error');
          }
        }
        _libraryRevision++;
        _publishPlayerSnapshot();
        // Published copies, tracks, favorites and history are intentionally
        // retained. With no remaining membership they resurface as individuals.
        return FolderResult.completed;
      });
    } catch (error) {
      debugPrint('[BloodHost] folder stop failed: $error');
      return FolderResult.failed;
    }
  }

  Future<FolderResult> cancelFolderScan(String folderId, String scanId) async {
    if (!_isCanonicalU64(folderId) || !_isCanonicalU64(scanId)) {
      return FolderResult.failed;
    }
    final scan = _activeFolderScans[folderId];
    if (scan == null || scan.scanId != scanId) return FolderResult.cancelled;
    try {
      final client = _ensureFolderClient();
      if (client == null) return FolderResult.failed;
      final reply = await client.cancelScan(folderId, scanId);
      if (reply.folderId != folderId || reply.scanId != scanId || reply.state != 'cancelled') {
        return FolderResult.failed;
      }
      // Native cancellation is idempotent and may not emit for an already
      // finished scan. Queue our own terminal transition as a safe fallback.
      _queueFolderTerminal(scan, 'cancelled');
      return await _awaitFolderScan(scan);
    } on BloodLocalFolderException catch (error) {
      return _folderResultForError(error);
    } catch (error) {
      debugPrint('[BloodHost] folder cancel failed: $error');
      return FolderResult.failed;
    }
  }

  Future<FolderResult> cancelScan(String folderId, String scanId) =>
      cancelFolderScan(folderId, scanId);

  FolderResult _folderResultForError(BloodLocalFolderException error) {
    switch (error.code) {
      case 'revoked':
        return FolderResult.revoked;
      case 'cancelled':
        return FolderResult.cancelled;
      default:
        return FolderResult.failed;
    }
  }

  String _folderTerminalForError(BloodLocalFolderException error) =>
      error.code == 'revoked' ? 'revoked' : 'failed';

  /// Starts a scan while the caller holds [_serialized]. Registering the scan
  /// before invoking native code ensures even an immediate fake/native event
  /// is fenced and queued rather than lost.
  Future<_FolderScanState> _startFolderScanLocked(
    _LocalFolderRecord row, {
    required bool rescan,
  }) async {
    final prior = _activeFolderScans[row.folderId];
    if (prior != null) _completeFolderScan(prior, FolderResult.cancelled);
    final scan = _FolderScanState(
      folderId: row.folderId,
      scanId: _mintScanId(),
      rescan: rescan,
      membershipSnapshot: row.fileIds,
    );
    _activeFolderScans[row.folderId] = scan;
    final client = _ensureFolderClient();
    if (client == null) {
      _queueFolderTerminal(scan, 'failed');
      return scan;
    }
    try {
      final reply = await client.scanFolder(row.folderId, scan.scanId);
      if (reply.folderId != row.folderId || reply.scanId != scan.scanId) {
        _queueFolderTerminal(scan, 'failed');
      } else if (reply.state == 'revoked') {
        // Android replies revoked as a successful value; macOS may instead
        // throw the same code. Both are terminal and idempotent with events.
        _queueFolderTerminal(scan, 'revoked');
      }
    } on BloodLocalFolderException catch (error) {
      _queueFolderTerminal(scan, _folderTerminalForError(error));
    } catch (error) {
      debugPrint('[BloodHost] native folder scan failed: $error');
      _queueFolderTerminal(scan, 'failed');
    }
    return scan;
  }

  Future<FolderResult> _awaitFolderScan(_FolderScanState scan) async {
    try {
      final result = await scan.terminal.future.timeout(_folderScanTimeout);
      // Terminal processing is chained after every earlier file event. During
      // teardown the fence already won, so do not wait behind disposal.
      if (!_disposed && !_disposing) await scan.eventChain;
      return result;
    } on TimeoutException {
      // Queue the timeout outcome before native cancellation can emit its own
      // terminal event, so a slow scan consistently settles as failed.
      _queueFolderTerminal(scan, 'failed');
      final client = _folderClient;
      if (client != null) {
        try {
          await client.cancelScan(scan.folderId, scan.scanId);
        } catch (_) {}
      }
      await scan.eventChain;
      _completeFolderScan(scan, FolderResult.failed);
      return FolderResult.failed;
    }
  }

  void _queueFolderTerminal(_FolderScanState scan, String state) {
    if (scan.finished) return;
    scan.eventChain = scan.eventChain.then((_) => _processFolderTerminal(scan, state));
  }

  void _completeFolderScan(_FolderScanState scan, FolderResult result) {
    if (scan.finished) return;
    scan.finished = true;
    scan.result = result;
    if (identical(_activeFolderScans[scan.folderId], scan)) {
      _activeFolderScans.remove(scan.folderId);
    }
    if (!scan.terminal.isCompleted) scan.terminal.complete(result);
  }

  bool _isCurrentFolderScan(_FolderScanState scan) =>
      !_disposed &&
      !_disposing &&
      !scan.finished &&
      identical(_activeFolderScans[scan.folderId], scan);

  Future<void> _discardFencedFolderEvent(BloodLocalFolderEvent event) async {
    final staged = event.staged;
    if (event.kind != 'fileStaged' || staged == null) return;
    // Native hands ownership of announced staging files to the host; fencing
    // drop paths must delete them or they linger outside the quota until the
    // next cold start.
    await _deleteFolderStagedFile(staged.file);
  }

  void _handleLocalFolderEvent(BloodLocalFolderEvent event) {
    final scan = _activeFolderScans[event.folderId];
    if (scan == null || scan.scanId != event.scanId || scan.finished) {
      // Stale and foreign events are dropped, including their staged files.
      unawaited(_discardFencedFolderEvent(event));
      return;
    }
    scan.eventChain = scan.eventChain
        .then((_) async {
          if (!_isCurrentFolderScan(scan)) {
            await _discardFencedFolderEvent(event);
            return;
          }
          if (event.kind == 'fileStaged') {
            await _processFolderFileEvent(scan, event);
          } else if (event.kind == 'scanProgress') {
            scan.progressSeen = event.seen;
            scan.progressImported = event.imported;
            scan.progressSkipped = event.skipped;
            scan.progressBytes = event.bytes;
          } else if (event.kind == 'scanComplete') {
            await _processFolderTerminal(scan, event.state ?? 'failed');
          }
        })
        .then(
          (_) {},
          onError: (Object error) {
            debugPrint('[BloodHost] folder event processing failed: $error');
            if (event.kind == 'scanComplete') {
              _completeFolderScan(scan, FolderResult.failed);
            }
          },
        );
  }

  Future<void> _processFolderFileEvent(_FolderScanState scan, BloodLocalFolderEvent event) async {
    final staged = event.staged;
    if (staged == null) return;
    try {
      await _serialized(() async {
        if (!_isCurrentFolderScan(scan)) {
          await _deleteFolderStagedFile(staged.file);
          return;
        }
        final outcome = await _publishStagedAudio(
          staged,
          origin: 'folder-import',
          folderId: scan.folderId,
          deleteStaged: true,
          onDigestVerified: (digest) {
            if (digest != staged.sha256) return;
            scan.seenDigests.add(digest);
            // Mark existing membership as seen as soon as the staged bytes
            // are authenticated, even if a later publish step fails.
            for (final candidate in _localAudioByTrackId.values) {
              if (candidate.sha256 == digest) scan.seenFileIds.add(candidate.fileId);
            }
          },
        );
        final record = outcome.record;
        if (outcome.result != AudioImportResult.imported || record == null) {
          // A bad file is skipped, not scan-fatal.
          debugPrint('[BloodHost] folder file skipped: ${outcome.result}');
          return;
        }
        if (!_isCurrentFolderScan(scan)) return;
        scan.seenFileIds.add(record.fileId);
        final row = _localFoldersById[scan.folderId];
        var membershipChanged = false;
        if (row != null && !row.fileIds.contains(record.fileId)) {
          row.fileIds.add(record.fileId);
          membershipChanged = true;
        }
        if (membershipChanged) {
          try {
            await _persistLocalFoldersCatalog();
          } catch (_) {
            row?.fileIds.remove(record.fileId);
            rethrow;
          }
        }
        if (outcome.changed || membershipChanged) {
          _libraryRevision++;
          _publishPlayerSnapshot();
        }
      });
    } catch (error) {
      // Import and persistence failures are isolated to this file. The
      // staging file is deleted either by the publish finally or here.
      await _deleteFolderStagedFile(staged.file);
      debugPrint('[BloodHost] folder file import failed: $error');
    }
  }

  Future<void> _processFolderTerminal(_FolderScanState scan, String state) async {
    final result = switch (state) {
      'completed' => FolderResult.completed,
      'revoked' => FolderResult.revoked,
      'cancelled' => FolderResult.cancelled,
      _ => FolderResult.failed,
    };
    try {
      await _serialized(() async {
        if (!_isCurrentFolderScan(scan)) return;
        final row = _localFoldersById[scan.folderId];
        if (row == null) return;
        if (scan.rescan && state == 'completed') {
          row.fileIds.removeWhere((fileId) {
            if (!scan.membershipSnapshot.contains(fileId) || scan.seenFileIds.contains(fileId)) {
              return false;
            }
            // Digest-level seen marking protects an existing membership when
            // its replacement publish fails after the bytes were verified.
            for (final record in _localAudioByTrackId.values) {
              if (record.fileId == fileId && scan.seenDigests.contains(record.sha256)) {
                return false;
              }
            }
            return true;
          });
        }
        switch (state) {
          case 'completed':
            row.revoked = false;
            row.failed = false;
          case 'revoked':
            row.revoked = true;
          case 'failed':
            row.failed = true;
          case 'cancelled':
            break;
        }
        await _persistLocalFoldersCatalog();
        _libraryRevision++;
        _publishPlayerSnapshot();
      });
    } catch (error) {
      debugPrint('[BloodHost] folder terminal processing failed: $error');
    } finally {
      _completeFolderScan(scan, result);
    }
  }

  /// Best-effort Blood registration for a newly published local copy. Older
  /// servers without local_file.* return unknown_op; that must not undo an
  /// otherwise verified host import or break unrelated host tests.
  Future<void> _beginAndVerifyLocalFile(_LocalAudioRecord record) async {
    try {
      final begun = await _withReattach(
        () => _client.beginLocalFile(record.fileId, ItemRef('track', record.trackId)),
      );
      await _withReattach(() => _client.verifyLocalFile(record.fileId, begun.verification));
    } on BridgeErrorException catch (error) {
      if (error.code != 'unknown_op') {
        debugPrint('[BloodHost] local_file begin/verify failed: ${error.code}');
      }
    } catch (error) {
      // Verification tickets are session-local and expire on reconnect. Do
      // not revoke a possibly conflicting existing owner after a failed verify.
      debugPrint(
        '[BloodHost] local_file begin/verify failed: ${_sanitizeEngineError(error.toString())}',
      );
    }
  }

  Future<void> _restoreLocalFile(_LocalAudioRecord record) async {
    try {
      await _withReattach(
        () => _client.restoreLocalFile(record.fileId, ItemRef('track', record.trackId)),
      );
    } on BridgeErrorException catch (error) {
      if (error.code != 'unknown_op') {
        debugPrint('[BloodHost] local_file restore failed: ${error.code}');
      }
    } catch (error) {
      debugPrint(
        '[BloodHost] local_file restore failed: ${_sanitizeEngineError(error.toString())}',
      );
    }
  }

  Future<void> _revokeLocalFileRegistration(_LocalAudioRecord record, {bool remove = false}) async {
    try {
      if (remove) {
        await _withReattach(() => _client.removeLocalFile(record.fileId));
      } else {
        await _withReattach(() => _client.revokeLocalFile(record.fileId));
      }
    } on BridgeErrorException catch (error) {
      if (error.code != 'unknown_op') {
        debugPrint('[BloodHost] local_file revoke failed: ${error.code}');
      }
    } catch (error) {
      debugPrint('[BloodHost] local_file revoke failed: ${_sanitizeEngineError(error.toString())}');
    }
  }

  Future<void> _markLocalAudioRevoked(_LocalAudioRecord record) async {
    if (record.revoked) return;
    record.revoked = true;
    _rebuildLocalAudioDigestIndex();
    try {
      await _writeLocalAudioCatalog();
    } catch (error) {
      debugPrint('[BloodHost] local audio revocation persist failed: $error');
    }
    await _revokeLocalFileRegistration(record);
    _libraryRevision++;
    _publishPlayerSnapshot();
  }

  /// Cold-start reconciliation of native grants and host-owned published
  /// bytes. Grant loss never deletes copies; missing/tampered copies are
  /// hidden and unlinked, while every surviving copy is restored in Blood.
  Future<void> _reconcileLocalAudioAndFolders() async {
    await _ensureLocalAudioLoaded();
    await _ensureLocalFoldersLoaded();
    if (_localAudioOrder.isEmpty && _localFolderOrder.isEmpty && _folderClient == null) {
      return;
    }
    final store = await _ensureOfflineStore();
    final client = (_folderClient != null || _localFolderOrder.isNotEmpty)
        ? _ensureFolderClient()
        : null;
    var foldersChanged = false;
    if (client != null) {
      try {
        final nativeRows = await client.listFolders();
        final byId = <String, BloodLocalFolderGrant>{
          for (final row in nativeRows) row.folderId: row,
        };
        for (final folderId in List<String>.of(_localFolderOrder)) {
          final row = _localFoldersById[folderId];
          if (row == null) continue;
          final native = byId[folderId];
          if ((native == null || !native.grantValid) && !row.revoked) {
            row.revoked = true;
            foldersChanged = true;
          }
        }
        // Release native grants with no host catalog row (for example after a
        // catalog persist failure or a corrupt catalog) so no path material
        // lingers without a user-visible folder.
        for (final native in nativeRows) {
          if (_localFoldersById.containsKey(native.folderId)) continue;
          try {
            await client.stopFolder(native.folderId);
          } catch (_) {
            // Best-effort orphan cleanup; retry on the next cold start.
          }
        }
      } on BloodLocalFolderException catch (error) {
        // An unavailable adapter cannot prove a grant is lost. Keep the last
        // durable state and retry on the next cold start.
        if (error.code != 'channel_unavailable') {
          debugPrint('[BloodHost] folder grant reconcile failed: ${error.code}');
        }
      } catch (error) {
        debugPrint('[BloodHost] folder grant reconcile failed: $error');
      }
    }
    if (foldersChanged) await _persistLocalFoldersCatalog();

    var audioChanged = false;
    if (store != null) {
      for (final record in List<_LocalAudioRecord>.of(_localAudioByTrackId.values)) {
        final check = await _checkLocalRecordPublishedFile(record, store);
        if (check == _LocalFileCheck.unknown) {
          // Transient verification failure: keep the durable state untouched
          // instead of hiding a good copy; the next cold start retries.
          continue;
        }
        if (check == _LocalFileCheck.invalid) {
          if (!record.revoked) {
            record.revoked = true;
            audioChanged = true;
          }
          await _revokeLocalFileRegistration(record);
        } else {
          if (record.revoked) {
            record.revoked = false;
            audioChanged = true;
          }
          await _restoreLocalFile(record);
        }
      }
    }
    if (audioChanged) {
      _rebuildLocalAudioDigestIndex();
      try {
        await _writeLocalAudioCatalog();
      } catch (error) {
        debugPrint('[BloodHost] local audio reconcile persist failed: $error');
      }
    }
    await _cleanupOrphanedFolderParts();
    if (foldersChanged || audioChanged) {
      _libraryRevision++;
      _publishPlayerSnapshot();
    }
  }

  Future<void> _cleanupOrphanedFolderParts() async {
    final supportDir = _supportDirectory;
    if (supportDir == null || supportDir.isEmpty) return;
    final incoming = Directory(
      '$supportDir${Platform.pathSeparator}offline-v1${Platform.pathSeparator}incoming',
    );
    try {
      if (!await incoming.exists()) return;
      await for (final entity in incoming.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.part')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {
      // Interrupted-scan cleanup is best-effort.
    }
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
      candidate += 1;
      if (!_isCanonicalU64(id) ||
          _usedLocalFileIds.contains(id) ||
          _usedFolderIds.contains(id) ||
          _usedScanIds.contains(id) ||
          _usedDownloadIds.contains(id)) {
        continue;
      }
      final trackId = deriveTrackId('local', id);
      final published = _publishedLocalAudioFile(id);
      if (store.job(id) == null &&
          !_localAudioByTrackId.containsKey(trackId) &&
          !_catalog.containsKey(trackId) &&
          !(published?.existsSync() ?? false)) {
        _usedLocalFileIds.add(id);
        return id;
      }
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
    _rebuildLocalAudioDigestIndex();
    _localAudioLoaded = true;
  }

  void _registerLocalAudioRecord(_LocalAudioRecord record) {
    _localAudioByTrackId[record.trackId] = record;
    _localAudioOrder
      ..remove(record.trackId)
      ..insert(0, record.trackId);
    _localAudioBySha256[record.sha256] = record;
    _usedLocalFileIds.add(record.fileId);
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

  void _rebuildLocalAudioDigestIndex() {
    _localAudioBySha256.clear();
    // _localAudioOrder is newest first. Only the newest live record wins a
    // digest; revoked rows remain as tombstones but never dedup new bytes.
    for (final trackId in _localAudioOrder.reversed) {
      final record = _localAudioByTrackId[trackId];
      if (record == null || record.revoked) continue;
      _localAudioBySha256[record.sha256] = record;
    }
  }

  Future<void> _writeLocalAudioCatalog() {
    final file = _localAudioFile;
    if (file == null) {
      return Future<void>.error(StateError('local audio catalog has no support directory'));
    }
    final next = _localAudioCatalogWriteChain.then((_) async {
      final rows = <Object?>[
        for (final trackId in _localAudioOrder)
          if (_localAudioByTrackId[trackId] case final record?) record.toJson(),
      ];
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(<String, Object?>{'v': 2, 'tracks': rows}), flush: true);
      await tmp.rename(file.path);
    });
    // Keep the chain usable after a failed write while returning the original
    // error to the import rollback path.
    _localAudioCatalogWriteChain = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<_LocalAudioRecord>> _publishedLocalAudioRecords() async {
    await _ensureLocalAudioLoaded();
    if (_localAudioOrder.isEmpty) return const <_LocalAudioRecord>[];
    final store = await _ensureOfflineStore();
    if (store == null) return const <_LocalAudioRecord>[];
    final records = <_LocalAudioRecord>[];
    for (final trackId in _localAudioOrder) {
      final record = _localAudioByTrackId[trackId];
      if (record == null || record.revoked) continue;
      final snapshot = store.job(record.fileId);
      if (snapshot == null || !snapshot.isPublished) continue;
      final file = _publishedLocalAudioFile(record.fileId);
      if (file == null ||
          await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file ||
          await file.length() != record.size) {
        continue;
      }
      records.add(record);
    }
    return records;
  }

  /// Plays [meta] through the local-file port when it is a verified local
  /// import or a published provider download, otherwise through the existing
  /// remote audio bridge. Local imports never fall back to provider playback;
  /// a published download whose native copy is missing or invalid is marked
  /// revoked in the catalog and falls back to the remote stream when the
  /// track carries a provider identity.
  Future<BloodAudioStatus?> _playTrackAudio(BloodTrackMeta meta, int positionMs) async {
    final local = _localAudioByTrackId[meta.id];
    if (local != null) {
      if (local.revoked) return null;
      final store = await _ensureOfflineStore();
      if (store == null) return null;
      // Play-time verification stays lightweight and never re-hashes the whole
      // file: the strict native resolver owns path/type checks and cold start
      // performs the full digest verification. A definite missing/mismatched
      // record is hidden; transient I/O failures are left to the resolver so
      // a good copy is never revoked for a timeout.
      final snapshot = store.job(local.fileId);
      final file = _publishedLocalAudioFile(local.fileId);
      if (snapshot == null || !snapshot.isPublished || file == null) {
        await _markLocalAudioRevoked(local);
        return null;
      }
      var invalid = false;
      try {
        final type = await FileSystemEntity.type(
          file.path,
          followLinks: false,
        ).timeout(const Duration(seconds: 10));
        if (type != FileSystemEntityType.file) {
          invalid = true;
        } else {
          try {
            final length = await file.length().timeout(const Duration(seconds: 10));
            if (length != local.size) invalid = true;
          } on TimeoutException {
            // Transient; let the native resolver decide.
          } on FileSystemException {
            // Transient; let the native resolver decide.
          }
        }
      } on TimeoutException {
        // Transient; let the native resolver decide.
      } on FileSystemException {
        // Transient; let the native resolver decide.
      }
      if (invalid) {
        // Local imports never fall back to a provider.
        await _markLocalAudioRevoked(local);
        return null;
      }
      final bridge = _audioBridge;
      if (bridge is! LocalAudioPort) return null;
      final status = await (bridge as LocalAudioPort).playLocal(
        localFileId: local.fileId,
        title: meta.title,
        artist: meta.artist,
        durationMs: meta.durationMs,
        positionMs: positionMs,
        artworkAsset: meta.artworkAsset,
      );
      final engineError = status?.engineError;
      if (engineError != null && _isMissingLocalFileError(engineError)) {
        await _markLocalAudioRevoked(local);
        return null;
      }
      return status;
    }
    final download = _publishedDownloadForTrack(meta.id);
    final bridge = _audioBridge;
    if (download != null && bridge is LocalAudioPort) {
      if (!_publishedDownloadFileExists(download.sourceId)) {
        // The published copy is gone: revoke the catalog link and fall back.
        await _markDownloadRevoked(download);
      } else {
        final status = await (bridge as LocalAudioPort).playLocal(
          localFileId: download.sourceId,
          title: meta.title,
          artist: meta.artist,
          durationMs: meta.durationMs,
          positionMs: positionMs,
          artworkAsset: meta.artworkAsset,
        );
        final engineError = status?.engineError;
        if (engineError == null || !_isMissingLocalFileError(engineError)) {
          return status;
        }
        // The native resolver refused the copy: revoke and fall back.
        await _markDownloadRevoked(download);
      }
    }
    return _playRemoteAudio(meta, positionMs);
  }

  Future<BloodAudioStatus?> _playRemoteAudio(BloodTrackMeta meta, int positionMs) {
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

  static bool _isMissingLocalFileError(String error) =>
      error.contains('invalid_local_file') || error.contains('missing');

  /// The most recent published download record for [trackId], if any.
  _DownloadRecord? _publishedDownloadForTrack(String trackId) {
    _DownloadRecord? found;
    for (final jobId in _downloadOrder) {
      final record = _downloadsByJobId[jobId];
      if (record != null && record.trackId == trackId && record.phase == 'published') {
        found = record;
      }
    }
    return found;
  }

  /// Host-side existence check mirroring the strict native resolver: a
  /// direct, non-symlink regular file under `offline-v1/files/`.
  bool _publishedDownloadFileExists(String sourceId) {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return false;
    final path =
        '$dir${Platform.pathSeparator}offline-v1'
        '${Platform.pathSeparator}files${Platform.pathSeparator}$sourceId.bin';
    return FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file;
  }

  Future<void> _markDownloadRevoked(_DownloadRecord record) async {
    if (record.phase != 'published') return;
    record.phase = 'revoked';
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
  }

  // ---------------------------------------------------------------------------
  // Provider downloads: durable catalog, orchestration and event pump
  // ---------------------------------------------------------------------------

  File? get _downloadsCatalogFile {
    final dir = _supportDirectory;
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}downloads_catalog.json');
  }

  Future<void> _ensureDownloadsLoaded() {
    if (_downloadsLoaded) return Future<void>.value();
    return _downloadsLoading ??= _loadDownloadsCatalog().whenComplete(() {
      _downloadsLoading = null;
    });
  }

  /// Loads `downloads_catalog.json` (version 1). Missing or corrupt files are
  /// tolerated: the catalog starts empty and every record is validated field
  /// by field so one bad row never breaks the rest.
  Future<void> _loadDownloadsCatalog() async {
    final file = _downloadsCatalogFile;
    final records = <_DownloadRecord>[];
    if (file != null) {
      try {
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            final downloads = decoded['downloads'];
            if (downloads is List) {
              for (final raw in downloads) {
                final record = _DownloadRecord.fromJson(raw);
                if (record != null) records.add(record);
                if (records.length >= _maxDownloadCatalogEntries) break;
              }
            }
          }
        }
      } catch (error) {
        debugPrint('[BloodHost] downloads catalog rehydrate failed: $error');
        records.clear();
      }
    }
    for (final record in records) {
      if (_downloadsByJobId.containsKey(record.jobId)) continue;
      _putDownloadRecord(record);
    }
    _downloadsLoaded = true;
  }

  /// Atomic (tmp + rename) durable write of the catalog, serialized through
  /// [_downloadCatalogWriteChain]. Best-effort: failures are logged and never
  /// propagate. Bounded to the most recent [_maxDownloadCatalogEntries] rows.
  /// Clears [_downloadCatalogDirty] because the write snapshots every
  /// in-memory record, including bytes deferred by the progress throttle.
  Future<void> _persistDownloadsCatalog() {
    final file = _downloadsCatalogFile;
    if (file == null) return Future<void>.value();
    _downloadCatalogDirty = false;
    _downloadCatalogWriteChain = _downloadCatalogWriteChain.then((_) async {
      try {
        final order = _downloadOrder.length > _maxDownloadCatalogEntries
            ? _downloadOrder.sublist(_downloadOrder.length - _maxDownloadCatalogEntries)
            : _downloadOrder;
        final rows = <Object?>[
          for (final jobId in order)
            if (_downloadsByJobId[jobId] case final record?) record.toJson(),
        ];
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode(<String, Object?>{'v': 1, 'downloads': rows}),
          flush: true,
        );
        await tmp.rename(file.path);
      } catch (error) {
        debugPrint('[BloodHost] downloads catalog persist failed: $error');
      }
    });
    return _downloadCatalogWriteChain;
  }

  /// Throttled durable persist for progress-only byte updates (P3): at most
  /// one catalog write per second per job. The in-memory record always carries
  /// the latest bytes, so a deferred write is picked up by the next throttled
  /// window, any phase-transition persist, or the [dispose] flush. Phase
  /// transitions, starts and terminal events keep immediate persists.
  void _persistDownloadProgressThrottled(String jobId) {
    _downloadCatalogDirty = true;
    final now = _monotonicNowMsValue();
    final lastPersist = _downloadLastPersistMs[jobId] ?? 0;
    if (now - lastPersist >= 1000) {
      _downloadLastPersistMs[jobId] = now;
      unawaited(_persistDownloadsCatalog());
    }
  }

  void _putDownloadRecord(_DownloadRecord record) {
    final isNew = !_downloadsByJobId.containsKey(record.jobId);
    _downloadsByJobId[record.jobId] = record;
    if (isNew) _downloadOrder.add(record.jobId);
    _usedDownloadIds.add(record.jobId);
    _usedDownloadIds.add(record.sourceId);
  }

  void _deleteDownloadRecord(String jobId) {
    _downloadsByJobId.remove(jobId);
    _downloadOrder.remove(jobId);
    _downloadLastPumpMs.remove(jobId);
    _downloadLastPublishMs.remove(jobId);
    _downloadLastPersistMs.remove(jobId);
    _downloadPumpChains.remove(jobId);
  }

  /// Mints a globally unique (jobId, sourceId) pair: microsecond timestamp
  /// plus increment, avoiding every catalog identity, local-audio catalog ID,
  /// session-used identity and native file under `offline-v1/`.
  ({String jobId, String sourceId}) _mintDownloadIds() {
    var candidate = DateTime.now().microsecondsSinceEpoch;
    if (candidate <= 0) candidate = 1;
    String? jobId;
    String? sourceId;
    while (jobId == null || sourceId == null) {
      final id = '$candidate';
      candidate += 1;
      if (!_downloadIdAvailable(id)) continue;
      if (jobId == null) {
        jobId = id;
      } else {
        sourceId = id;
      }
    }
    _usedDownloadIds.add(jobId);
    _usedDownloadIds.add(sourceId);
    return (jobId: jobId, sourceId: sourceId);
  }

  bool _downloadIdAvailable(String id) {
    if (_usedDownloadIds.contains(id)) return false;
    if (_downloadsByJobId.containsKey(id)) return false;
    for (final record in _downloadsByJobId.values) {
      if (record.sourceId == id) return false;
    }
    for (final record in _localAudioByTrackId.values) {
      if (record.fileId == id || record.trackId == id) return false;
    }
    if (_catalog.containsKey(id)) return false;
    final dir = _supportDirectory;
    if (dir != null && dir.isNotEmpty) {
      final sep = Platform.pathSeparator;
      if (File('$dir${sep}offline-v1${sep}files$sep$id.bin').existsSync()) return false;
      if (File('$dir${sep}offline-v1${sep}downloads$sep$id.part').existsSync()) return false;
      if (File('$dir${sep}offline-v1${sep}downloads$sep$id.json').existsSync()) return false;
    }
    return true;
  }

  /// Returns the download client, creating it lazily and starting native
  /// event listening on first use. Injected clients (tests) are reused.
  BloodDownloadClient _ensureDownloadClient() {
    final existing = _downloadClient;
    if (existing != null) {
      _startDownloadEventListening();
      return existing;
    }
    final created = BloodDownloadClient();
    _downloadClient = created;
    _startDownloadEventListening();
    return created;
  }

  void _startDownloadEventListening() {
    if (_disposed || _downloadEventsSub != null) return;
    final client = _downloadClient;
    if (client == null) return;
    _downloadEventsSub = client.events.listen(
      _handleDownloadEvent,
      onError: (Object error) {
        if (!_disposed) debugPrint('[BloodHost] download event stream error: $error');
      },
    );
  }

  /// Publishes a refresh for a download phase transition or catalog mutation:
  /// bumps [_libraryRevision] (fencing MusicLibrary readers) and emits a
  /// player snapshot. Only phase transitions, starts, terminal events, removes
  /// and restores may bump the revision.
  void _publishDownloadRefresh() {
    if (_disposed) return;
    _libraryRevision++;
    _publishPlayerSnapshot();
  }

  /// Publishes a player snapshot for a progress-only byte update WITHOUT
  /// bumping [_libraryRevision] (P2 revision fence race): progress bytes must
  /// not invalidate MusicLibrary readers or fence in-flight manageDownload
  /// cancel/retry/remove actions. The catalog record already carries the
  /// latest bytes, so offlinePage reads at the current revision see them.
  void _publishDownloadProgressRefresh() {
    if (_disposed) return;
    _publishPlayerSnapshot();
  }

  /// Maps a native error name onto a Blood `download.event` error name.
  /// Unknown names stay `transfer` so a native failure never loses its
  /// failure semantics.
  static String _bloodErrorForNative(String? nativeError) {
    final error = nativeError ?? '';
    if (error == 'cancelled') return 'cancelled';
    if (error == 'digest_mismatch' || error == 'publish_conflict' || error == 'checksum') {
      return 'corrupted';
    }
    if (error == 'unsupported_stream' || error == 'stream_expired' || error == 'invalid_stream') {
      return 'unsupported';
    }
    return 'transfer';
  }

  static String _bloodErrorForNativeException(BloodDownloadException error) {
    final token = error.message;
    if (token != null && token.isNotEmpty && !token.contains(' ')) {
      return _bloodErrorForNative(token);
    }
    return _bloodErrorForNative(error.code);
  }

  /// Canonical u64 wire identity for a catalogue plugin token. Blood
  /// validates `plugin_id`/`provider_id` as canonical u64 and discards them
  /// (app/wire_downloads.blood); the native adapter instead needs the
  /// catalogue tokens for stream re-resolution. The host derives stable wire
  /// identities so the same catalogue pair always maps to the same values,
  /// and persists the catalogue tokens in the catalog record for native
  /// retry. The plugin numbering matches the settings provider opt-out
  /// numbering; provider identities use a distinct hash namespace.
  static String _downloadWirePluginId(String pluginId) => _bloodProviderNumericId(pluginId);

  static String _downloadWireProviderId(String pluginId, String providerId) =>
      '${500000 + _fnv1a53('provider/$pluginId/$providerId')}';

  /// Enqueues one best-effort Blood pump on the per-job ordered chain so
  /// terminal transitions always apply after the progress that preceded them.
  Future<void> _enqueueDownloadPump(String jobId, Future<void> Function() pump) {
    final previous = _downloadPumpChains[jobId] ?? Future<void>.value();
    final next = previous.then((_) => pump()).then((_) {}, onError: (Object _) {});
    _downloadPumpChains[jobId] = next;
    return next;
  }

  Future<void> _pumpDownloadProgress(
    String jobId,
    String sourceId,
    String attempt,
    String bytes,
  ) async {
    try {
      await _client.pumpDownloadEvent(
        jobId,
        sourceId,
        DownloadAttemptRef(jobId, attempt),
        'progress',
        bytes: bytes,
      );
    } catch (_) {
      // Best-effort pump: stale attempts and transport errors are ignored.
    }
  }

  Future<void> _pumpDownloadComplete(
    String jobId,
    String sourceId,
    String attempt,
    String bytes,
  ) async {
    await _pumpDownloadProgress(jobId, sourceId, attempt, bytes);
    try {
      await _client.pumpDownloadEvent(
        jobId,
        sourceId,
        DownloadAttemptRef(jobId, attempt),
        'complete',
      );
    } catch (_) {}
  }

  Future<void> _pumpDownloadVerified(
    String jobId,
    String sourceId,
    String attempt,
    String bytes,
  ) async {
    await _pumpDownloadComplete(jobId, sourceId, attempt, bytes);
    try {
      await _client.pumpDownloadEvent(
        jobId,
        sourceId,
        DownloadAttemptRef(jobId, attempt),
        'verified',
      );
    } catch (_) {}
  }

  Future<void> _pumpDownloadFailed(
    String jobId,
    String sourceId,
    String attempt,
    String error,
  ) async {
    try {
      await _client.pumpDownloadEvent(
        jobId,
        sourceId,
        DownloadAttemptRef(jobId, attempt),
        'failed',
        error: error,
      );
    } catch (_) {}
  }

  Future<void> _bestEffortBloodPause(String jobId, String sourceId, String attempt) async {
    try {
      await _client.pauseDownload(jobId, sourceId, DownloadAttemptRef(jobId, attempt));
    } catch (_) {
      // Idempotent best-effort: stale or foreign tickets are ignored.
    }
  }

  Future<void> _bestEffortBloodCancel(String jobId, String sourceId, String attempt) async {
    try {
      await _client.cancelDownload(jobId, sourceId, DownloadAttemptRef(jobId, attempt));
    } catch (_) {}
  }

  /// Handles one validated native transfer event. Unknown jobs and stale
  /// attempt serials are fenced out (D34); catalog state is updated on every
  /// event, Blood pumps are best-effort and ordered, and UI refreshes are
  /// throttled to at most one per second per job for progress. Progress-only
  /// updates persist throttled (≤1/sec/job) and publish without bumping
  /// [_libraryRevision]; phase transitions persist immediately and bump the
  /// revision. A paused event carrying `rate_limited` maps to the failed
  /// phase so the row stays retryable through manageDownload (P3).
  void _handleDownloadEvent(BloodDownloadEvent event) {
    if (_disposed) return;
    final record = _downloadsByJobId[event.jobId];
    if (record == null) return;
    if (event.attempt != record.attempt) return;
    final jobId = record.jobId;
    final sourceId = record.sourceId;
    final attempt = record.attempt;
    switch (event.action) {
      case 'progress':
        record.bytes = event.bytes;
        if (event.totalBytes != null) record.totalBytes = event.totalBytes;
        // P3: throttle durable progress persists to ≤1/sec/job; the in-memory
        // record already carries the latest bytes for the next flush.
        _persistDownloadProgressThrottled(jobId);
        final now = _monotonicNowMsValue();
        final lastPump = _downloadLastPumpMs[jobId] ?? 0;
        if (now - lastPump >= 1000) {
          _downloadLastPumpMs[jobId] = now;
          unawaited(
            _enqueueDownloadPump(
              jobId,
              () => _pumpDownloadProgress(jobId, sourceId, attempt, event.bytes),
            ),
          );
        }
        final lastPublish = _downloadLastPublishMs[jobId] ?? 0;
        if (now - lastPublish >= 1000) {
          _downloadLastPublishMs[jobId] = now;
          // P2: progress-only updates must not bump _libraryRevision.
          _publishDownloadProgressRefresh();
        }
      case 'paused':
        // P3 429 recovery: a native pause carrying rate_limited (+retryAfterMs)
        // means the adapter honored a bounded Retry-After and stopped. The
        // Pigeon OfflineAction set has no resume, so the coherent recoverable
        // policy is to surface the row as failed (canRetry + canRemove) and
        // pump `failed` to Blood so download.retry mints a fresh attempt; the
        // user-driven retry then restarts the transfer (fresh identities when
        // the native side reports source_conflict). A plain pause without an
        // error keeps the paused phase and mirrors into Blood as before.
        final rateLimited = event.error == 'rate_limited';
        record.phase = rateLimited ? 'failed' : 'paused';
        record.bytes = event.bytes;
        if (event.totalBytes != null) record.totalBytes = event.totalBytes;
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
        if (rateLimited) {
          unawaited(
            _enqueueDownloadPump(
              jobId,
              () => _pumpDownloadFailed(jobId, sourceId, attempt, 'transfer'),
            ),
          );
        } else {
          // Spontaneous native pause: mirror into Blood.
          unawaited(
            _enqueueDownloadPump(jobId, () => _bestEffortBloodPause(jobId, sourceId, attempt)),
          );
        }
      case 'resumed':
        record.phase = 'active';
        record.bytes = event.bytes;
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
      case 'complete':
        record.phase = 'verifying';
        record.bytes = event.bytes;
        if (event.totalBytes != null) record.totalBytes = event.totalBytes;
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
        unawaited(
          _enqueueDownloadPump(
            jobId,
            () => _pumpDownloadComplete(jobId, sourceId, attempt, event.bytes),
          ),
        );
      case 'verified':
        record.phase = 'published';
        record.bytes = event.bytes;
        if (event.totalBytes != null) record.totalBytes = event.totalBytes;
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
        unawaited(
          _enqueueDownloadPump(jobId, () async {
            await _pumpDownloadVerified(jobId, sourceId, attempt, event.bytes);
            await _refreshPublishedDigest(record);
          }),
        );
      case 'failed':
        record.phase = 'failed';
        record.bytes = event.bytes;
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
        unawaited(
          _enqueueDownloadPump(
            jobId,
            () => _pumpDownloadFailed(jobId, sourceId, attempt, _bloodErrorForNative(event.error)),
          ),
        );
      case 'cancelled':
        record.phase = 'cancelled';
        unawaited(_persistDownloadsCatalog());
        _publishDownloadRefresh();
        unawaited(
          _enqueueDownloadPump(jobId, () => _bestEffortBloodCancel(jobId, sourceId, attempt)),
        );
    }
  }

  /// Best-effort digest/total refresh for a freshly published copy, taken
  /// from the native `listDownloads` row (the event itself carries no digest).
  Future<void> _refreshPublishedDigest(_DownloadRecord record) async {
    final client = _downloadClient;
    if (client == null || _disposed) return;
    try {
      final rows = await client.listDownloads();
      for (final row in rows) {
        if (row.jobId != record.jobId) continue;
        if (row.state == 'published') {
          if (row.sha256 != null) record.sha256 = row.sha256;
          if (row.totalBytes != null) record.totalBytes = row.totalBytes;
          record.bytes = row.bytes;
          unawaited(_persistDownloadsCatalog());
        }
        return;
      }
    } catch (_) {
      // Best-effort digest refresh; the cold-start reconcile re-fetches it.
    }
  }

  /// Cold-start reconciliation over the durable catalog and the native
  /// `listDownloads` snapshot. Published rows the native side re-hashed and
  /// verified are re-registered through Blood `download.restore`; unfinished
  /// rows from a prior process expire (D59): their partials are removed
  /// natively and the catalog marks them failed so a retry restarts fresh
  /// with new identities. When the native channel is unavailable the catalog
  /// state is kept unchanged.
  Future<void> _reconcileDownloads() async {
    if (_disposed || !_downloadsLoaded || _downloadsByJobId.isEmpty) return;
    final client = _downloadClient;
    if (client == null) return;
    final List<BloodDownloadRow> rows;
    try {
      rows = await client.listDownloads();
    } on BloodDownloadException {
      // Native adapter unavailable (e.g. headless tests): keep catalog state.
      return;
    } catch (error) {
      debugPrint('[BloodHost] download reconcile list failed: $error');
      return;
    }
    if (_disposed) return;
    final byJobId = <String, BloodDownloadRow>{for (final row in rows) row.jobId: row};
    var changed = false;
    for (final jobId in List<String>.of(_downloadOrder)) {
      final record = _downloadsByJobId[jobId];
      if (record == null) continue;
      final row = byJobId[jobId];
      switch (record.phase) {
        case 'published':
          if (row != null && row.state == 'published') {
            // Native re-hashed the copy against its sidecar digest.
            record.bytes = row.bytes;
            if (row.totalBytes != null) record.totalBytes = row.totalBytes;
            if (row.sha256 != null) record.sha256 = row.sha256;
            try {
              await _withReattach(
                () => _client.restoreDownload(
                  record.jobId,
                  record.sourceId,
                  ItemRef('track', record.trackId),
                ),
              );
            } on BridgeRefusedException catch (error) {
              if (error.refusal == 'download_conflict') {
                // Blood already links this source or item elsewhere.
                record.phase = 'failed';
              }
            } catch (error) {
              debugPrint(
                '[BloodHost] download.restore failed: ${_sanitizeEngineError(error.toString())}',
              );
            }
            changed = true;
          } else {
            // Missing, tampered or unverifiable copy: revoke the catalog link.
            record.phase = 'revoked';
            changed = true;
          }
        case 'active' || 'paused' || 'verifying':
          // D59: live jobs expire on restart; partials restart fresh on retry.
          try {
            await client.removeDownload(record.jobId, record.sourceId);
          } catch (_) {}
          record.phase = 'failed';
          changed = true;
        case 'failed' || 'cancelled' || 'revoked':
          if (row != null && (row.state == 'downloading' || row.state == 'paused')) {
            try {
              await client.removeDownload(record.jobId, record.sourceId);
            } catch (_) {}
            changed = true;
          }
      }
    }
    if (changed && !_disposed) {
      await _persistDownloadsCatalog();
      _publishDownloadRefresh();
    }
  }

  /// Retires a dead catalog record: Blood `download.remove` (revokes and
  /// retires the registration), native cleanup, then catalog deletion.
  Future<void> _retireDownloadRecord(_DownloadRecord record) async {
    try {
      await _withReattach(
        () => _client.removeDownload(
          record.jobId,
          record.sourceId,
          DownloadAttemptRef(record.jobId, record.attempt),
        ),
      );
    } catch (error) {
      debugPrint(
        '[BloodHost] download.remove (retire) failed: ${_sanitizeEngineError(error.toString())}',
      );
    }
    final client = _downloadClient;
    if (client != null) {
      try {
        await client.removeDownload(record.jobId, record.sourceId);
      } catch (_) {}
    }
    _deleteDownloadRecord(record.jobId);
    await _persistDownloadsCatalog();
  }

  /// Start flow for [trackId]: resolves the provider identity, mints fresh
  /// job/source identities, registers the job in Blood, then starts the
  /// native transfer. On native failure the Blood job is pumped `failed` and
  /// the catalog record marks the job failed.
  Future<bool> _flowStartDownload(String trackId) async {
    if (_disposed) return false;
    final meta = _catalog[trackId];
    final pluginId = meta?.pluginId;
    final providerId = meta?.providerId;
    if (meta == null ||
        pluginId == null ||
        pluginId.isEmpty ||
        providerId == null ||
        providerId.isEmpty) {
      return false;
    }
    final handle = _providers?.nativeHandle;
    if (handle == null || handle == 0) return false;
    await _ensureDownloadsLoaded();
    if (_disposed) return false;
    // One live or published registration per track; dead registrations are
    // retired first because Blood allows one job per item.
    for (final jobId in List<String>.of(_downloadOrder)) {
      final existing = _downloadsByJobId[jobId];
      if (existing == null || existing.trackId != trackId) continue;
      if (existing.phase == 'active' ||
          existing.phase == 'paused' ||
          existing.phase == 'verifying' ||
          existing.phase == 'published') {
        return false;
      }
      await _retireDownloadRecord(existing);
    }
    final client = _ensureDownloadClient();
    final ids = _mintDownloadIds();
    final jobId = ids.jobId;
    final sourceId = ids.sourceId;
    final DownloadStartResult started;
    try {
      started = await _withReattach(
        () => _client.startDownload(
          jobId,
          sourceId,
          ItemRef('track', trackId),
          _downloadWirePluginId(pluginId),
          _downloadWireProviderId(pluginId, providerId),
        ),
      );
    } on BridgeRefusedException catch (error) {
      debugPrint('[BloodHost] download.start refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.start failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    if (_disposed) return false;
    final attempt = started.attempt.serial;
    final record = _DownloadRecord(
      jobId: jobId,
      sourceId: sourceId,
      trackId: trackId,
      pluginId: pluginId,
      providerId: providerId,
      attempt: attempt,
      phase: 'active',
      bytes: '0',
    );
    _putDownloadRecord(record);
    await _persistDownloadsCatalog();
    try {
      await client.startDownload(
        jobId: jobId,
        attempt: attempt,
        sourceId: sourceId,
        pluginId: pluginId,
        providerId: providerId,
        providerHandle: handle,
      );
    } on BloodDownloadException catch (error) {
      debugPrint('[BloodHost] native startDownload failed: ${error.code}');
      await _enqueueDownloadPump(
        jobId,
        () => _pumpDownloadFailed(jobId, sourceId, attempt, _bloodErrorForNativeException(error)),
      );
      record.phase = 'failed';
      await _persistDownloadsCatalog();
      _publishDownloadRefresh();
      return false;
    }
    _publishDownloadRefresh();
    return true;
  }

  /// Pause flow: native pause first (keeping the partial), then Blood
  /// `download.pause` on the same attempt ticket.
  Future<bool> _flowPauseDownload(_DownloadRecord record) async {
    if (record.phase != 'active') return false;
    final client = _ensureDownloadClient();
    try {
      await client.pauseDownload(record.jobId, record.attempt);
    } on BloodDownloadException catch (error) {
      if (error.code != 'channel_unavailable') {
        debugPrint('[BloodHost] native pauseDownload failed: ${error.code}');
        return false;
      }
    }
    try {
      await _withReattach(
        () => _client.pauseDownload(
          record.jobId,
          record.sourceId,
          DownloadAttemptRef(record.jobId, record.attempt),
        ),
      );
    } on BridgeRefusedException catch (error) {
      debugPrint('[BloodHost] download.pause refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.pause failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    record.phase = 'paused';
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
    return true;
  }

  /// Resume flow: Blood `download.resume` mints a fresh attempt serial (D34),
  /// then the native transfer resumes under the new attempt.
  Future<bool> _flowResumeDownload(_DownloadRecord record) async {
    if (record.phase != 'paused') return false;
    final client = _ensureDownloadClient();
    final DownloadJobState resumed;
    try {
      resumed = await _withReattach(
        () => _client.resumeDownload(
          record.jobId,
          record.sourceId,
          DownloadAttemptRef(record.jobId, record.attempt),
        ),
      );
    } on BridgeRefusedException catch (error) {
      debugPrint('[BloodHost] download.resume refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.resume failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    final newAttempt = resumed.attempt;
    if (newAttempt == null) return false;
    try {
      await client.resumeDownload(record.jobId, newAttempt.serial);
    } on BloodDownloadException catch (error) {
      // Blood already minted the fresh attempt; fail the job on both sides.
      debugPrint('[BloodHost] native resumeDownload failed: ${error.code}');
      await _enqueueDownloadPump(
        record.jobId,
        () => _pumpDownloadFailed(
          record.jobId,
          record.sourceId,
          newAttempt.serial,
          _bloodErrorForNativeException(error),
        ),
      );
      record.attempt = newAttempt.serial;
      record.phase = 'failed';
      await _persistDownloadsCatalog();
      _publishDownloadRefresh();
      return false;
    }
    record.attempt = newAttempt.serial;
    record.phase = 'active';
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
    return true;
  }

  /// Cancel flow: native cancel first (deletes the partial), then Blood
  /// `download.cancel` on the same attempt ticket.
  Future<bool> _flowCancelDownload(_DownloadRecord record) async {
    if (record.phase == 'published' || record.phase == 'cancelled') return false;
    final client = _ensureDownloadClient();
    try {
      await client.cancelDownload(record.jobId, record.attempt);
    } on BloodDownloadException catch (error) {
      if (error.code != 'channel_unavailable') {
        debugPrint('[BloodHost] native cancelDownload failed: ${error.code}');
        return false;
      }
    }
    try {
      await _withReattach(
        () => _client.cancelDownload(
          record.jobId,
          record.sourceId,
          DownloadAttemptRef(record.jobId, record.attempt),
        ),
      );
    } on BridgeRefusedException catch (error) {
      debugPrint('[BloodHost] download.cancel refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.cancel failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    record.phase = 'cancelled';
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
    return true;
  }

  /// Remove flow: Blood `download.remove` first (revokes a published copy and
  /// retires the registration), then native `removeDownload` (deletes the
  /// published copy only when tied to the source), then catalog deletion.
  Future<bool> _flowRemoveDownload(_DownloadRecord record) async {
    try {
      await _withReattach(
        () => _client.removeDownload(
          record.jobId,
          record.sourceId,
          DownloadAttemptRef(record.jobId, record.attempt),
        ),
      );
    } on BridgeRefusedException catch (error) {
      debugPrint('[BloodHost] download.remove refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.remove failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    final client = _downloadClient;
    if (client != null) {
      try {
        await client.removeDownload(record.jobId, record.sourceId);
      } catch (error) {
        debugPrint('[BloodHost] native removeDownload failed: $error');
      }
    }
    _deleteDownloadRecord(record.jobId);
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
    return true;
  }

  /// Retry flow for a dead job: Blood `download.retry` mints a fresh attempt
  /// on the same identities, then the native transfer restarts under the new
  /// attempt with the persisted provider identities. When Blood lost the
  /// registration (D59 cold restart), the job restarts fresh with new
  /// identities; minted IDs are never reused.
  Future<bool> _flowRetryDownload(_DownloadRecord record) async {
    if (record.phase != 'failed' && record.phase != 'cancelled' && record.phase != 'revoked') {
      return false;
    }
    final DownloadStartResult restarted;
    try {
      restarted = await _withReattach(() => _client.retryDownload(record.jobId, record.sourceId));
    } on BridgeRefusedException catch (error) {
      if (error.refusal == 'missing_download' ||
          error.refusal == 'stale_attempt' ||
          error.refusal == 'download_conflict') {
        await _retireDownloadRecord(record);
        return _flowStartDownload(record.trackId);
      }
      debugPrint('[BloodHost] download.retry refused: ${error.refusal}');
      return false;
    } catch (error) {
      debugPrint('[BloodHost] download.retry failed: ${_sanitizeEngineError(error.toString())}');
      return false;
    }
    final newAttempt = restarted.attempt.serial;
    final client = _ensureDownloadClient();
    // Clear stale native registry state so startDownload is accepted on both
    // platforms; the fresh attempt restarts the transfer from zero.
    try {
      await client.removeDownload(record.jobId, record.sourceId);
    } catch (_) {}
    final handle = _providers?.nativeHandle;
    if (handle == null || handle == 0) {
      await _enqueueDownloadPump(
        record.jobId,
        () => _pumpDownloadFailed(record.jobId, record.sourceId, newAttempt, 'unsupported'),
      );
      record.attempt = newAttempt;
      record.phase = 'failed';
      await _persistDownloadsCatalog();
      _publishDownloadRefresh();
      return false;
    }
    try {
      await client.startDownload(
        jobId: record.jobId,
        attempt: newAttempt,
        sourceId: record.sourceId,
        pluginId: record.pluginId,
        providerId: record.providerId,
        providerHandle: handle,
      );
    } on BloodDownloadException catch (error) {
      debugPrint('[BloodHost] native retry startDownload failed: ${error.code}');
      // P3 source_conflict loop: the native side still holds the old source
      // identity (e.g. a published file exists at files/<sourceId>.bin or a
      // staging partial blocks the fresh attempt). Reusing the same identities
      // would loop failing forever, so retire the stale record — Blood remove
      // uses the fresh attempt serial minted above — and restart through the
      // start flow with freshly minted job/source IDs.
      if (error.code == 'source_conflict' ||
          error.code == 'download_conflict' ||
          error.code == 'publish_conflict') {
        await _enqueueDownloadPump(
          record.jobId,
          () => _pumpDownloadFailed(
            record.jobId,
            record.sourceId,
            newAttempt,
            _bloodErrorForNativeException(error),
          ),
        );
        record.attempt = newAttempt;
        record.phase = 'failed';
        await _retireDownloadRecord(record);
        return _flowStartDownload(record.trackId);
      }
      await _enqueueDownloadPump(
        record.jobId,
        () => _pumpDownloadFailed(
          record.jobId,
          record.sourceId,
          newAttempt,
          _bloodErrorForNativeException(error),
        ),
      );
      record.attempt = newAttempt;
      record.phase = 'failed';
      await _persistDownloadsCatalog();
      _publishDownloadRefresh();
      return false;
    }
    record.attempt = newAttempt;
    record.phase = 'active';
    record.bytes = '0';
    record.totalBytes = null;
    record.sha256 = null;
    await _persistDownloadsCatalog();
    _publishDownloadRefresh();
    return true;
  }

  /// Maps one Pigeon `manageDownload` action onto the orchestrated flows.
  /// Called inside [_serialized]; the version fence refuses stale entries.
  Future<bool> _manageDownloadAction(String jobId, String version, OfflineAction action) async {
    await _ensureDownloadsLoaded();
    final record = _downloadsByJobId[jobId];
    if (record == null || record.attempt != version) return false;
    switch (action) {
      case OfflineAction.cancel:
        return _flowCancelDownload(record);
      case OfflineAction.retry:
        return _flowRetryDownload(record);
      case OfflineAction.remove:
        return _flowRemoveDownload(record);
    }
  }

  /// Serialized entry points used by the player-actions gateway.
  Future<bool> startTrackDownload(String trackId) {
    return _serialized(() => _flowStartDownload(trackId));
  }

  Future<bool> cancelTrackDownload(String jobId, String version) {
    return _serialized(() async {
      await _ensureDownloadsLoaded();
      final record = _downloadsByJobId[jobId];
      if (record == null || record.attempt != version) return false;
      return _flowCancelDownload(record);
    });
  }

  Future<bool> removeTrackDownload(String jobId, String version) {
    return _serialized(() async {
      await _ensureDownloadsLoaded();
      final record = _downloadsByJobId[jobId];
      if (record == null || record.attempt != version) return false;
      return _flowRemoveDownload(record);
    });
  }

  Future<bool> retryTrackDownload(String jobId, String version) {
    return _serialized(() async {
      await _ensureDownloadsLoaded();
      final record = _downloadsByJobId[jobId];
      if (record == null || record.attempt != version) return false;
      return _flowRetryDownload(record);
    });
  }

  /// Serialized pause/resume entry points. No Pigeon action exposes them yet
  /// (OfflineAction carries cancel/retry/remove only); they are wired for the
  /// future pause/resume UI and exercise the same flows as the event pump.
  Future<bool> pauseTrackDownload(String jobId, String version) {
    return _serialized(() async {
      await _ensureDownloadsLoaded();
      final record = _downloadsByJobId[jobId];
      if (record == null || record.attempt != version) return false;
      return _flowPauseDownload(record);
    });
  }

  Future<bool> resumeTrackDownload(String jobId, String version) {
    return _serialized(() async {
      await _ensureDownloadsLoaded();
      final record = _downloadsByJobId[jobId];
      if (record == null || record.attempt != version) return false;
      return _flowResumeDownload(record);
    });
  }

  /// Catalog rows for the offline page: `transfers` lists every
  /// non-published row (unfinished, failed, cancelled, revoked), otherwise
  /// only published copies. Local imports stay in `localTracks`.
  List<_DownloadRecord> _downloadRecordsForOfflinePage(bool transfers) {
    final records = <_DownloadRecord>[];
    for (final jobId in _downloadOrder) {
      final record = _downloadsByJobId[jobId];
      if (record == null) continue;
      final published = record.phase == 'published';
      if (transfers == published) continue;
      records.add(record);
    }
    return records;
  }

  /// The record driving the player download state for [trackId]: a published
  /// copy wins over newer dead attempts, otherwise the most recent record.
  _DownloadRecord? _downloadStateRecordForTrack(String trackId) {
    _DownloadRecord? latest;
    _DownloadRecord? published;
    for (final jobId in _downloadOrder) {
      final record = _downloadsByJobId[jobId];
      if (record == null || record.trackId != trackId) continue;
      latest = record;
      if (record.phase == 'published') published = record;
    }
    return published ?? latest;
  }

  PlayerDownloadState _playerDownloadStateForRecord(_DownloadRecord record) {
    final phase = switch (record.phase) {
      'active' || 'verifying' => PlayerDownloadPhase.downloading,
      'paused' => PlayerDownloadPhase.queued,
      'published' => PlayerDownloadPhase.completed,
      'cancelled' => PlayerDownloadPhase.none,
      _ => PlayerDownloadPhase.failed,
    };
    if (phase == PlayerDownloadPhase.none) return PlayerDownloadState.none;
    final bytes = int.tryParse(record.bytes) ?? 0;
    final total = record.totalBytes == null ? null : int.tryParse(record.totalBytes!);
    return PlayerDownloadState(
      phase: phase,
      downloadId: record.jobId,
      version: int.tryParse(record.attempt) ?? 0,
      bytesDownloaded: bytes,
      totalBytes: total,
      reclaimableBytes: phase == PlayerDownloadPhase.completed ? bytes : 0,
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
      imported: _localAudioByTrackId[meta.id]?.revoked == false,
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

  static final BigInt _maxCanonicalU64 = BigInt.parse('18446744073709551615');

  static bool _isCanonicalU64(String value) {
    if (value.isEmpty || value.length > 20) return false;
    if (value.length > 1 && value.startsWith('0')) return false;
    for (final unit in value.codeUnits) {
      if (unit < 48 || unit > 57) return false;
    }
    final parsed = BigInt.tryParse(value);
    return parsed != null && parsed <= _maxCanonicalU64;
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
