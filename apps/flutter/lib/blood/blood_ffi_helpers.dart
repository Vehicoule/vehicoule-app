part of 'blood_host.dart';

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
      final result = await Isolate.run(
        () => _isolateCallVcpJsonDetailed(libPath!, handle, symbol, pluginId, payload),
      );
      if (result.json case final json?) {
        try {
          return jsonDecode(json) as Map<String, Object?>;
        } catch (error) {
          debugPrint(
            '[BloodCatalog] detail $symbol failed: pluginId=$pluginId '
            'providerId=$providerId kind=$kind malformed JSON payload: $error',
          );
          return null;
        }
      }
      // Surface the typed failure detail on-device so "Tracks unavailable"
      // reports are diagnosable immediately from logs.
      debugPrint(
        '[BloodCatalog] detail $symbol failed: pluginId=$pluginId '
        'providerId=$providerId kind=$kind status=${result.code} '
        'errorCode=${result.errorCode} providerCode=${result.providerCode} '
        'retryAfterMs=${result.retryAfterMs}',
      );
      return null;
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
    } catch (error) {
      debugPrint(
        '[BloodCatalog] detail fetch failed: pluginId=$pluginId '
        'providerId=$providerId kind=$kind error=$error',
      );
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

