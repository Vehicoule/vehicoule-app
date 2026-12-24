/// Unified Dart FFI client for the Vehicoule Provider Host C ABI (`vcp_*`).
///
/// Wraps `libvehicoule_providers.{dylib,so}` with typed models, caller-owned
/// buffer size-probing, and structured error reporting. Zero external pub
/// dependencies (pure `dart:ffi`, `dart:convert`, `dart:typed_data`).
///
/// This file is the single source of truth for the provider client. The
/// Flutter app (sibling `vehicoule` checkout) consumes a generated copy at
/// `apps/flutter/lib/blood/blood_provider_client.dart`: this file formatted
/// at page width 100. Keep the two in sync — `sdk/provider_shapes_test.dart`
/// runs the same JSON fixtures against both copies and fails on any
/// behavioral drift.
library vehicoule_provider_client;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// Native libc allocators (macOS / Linux / Android Bionic)
// ---------------------------------------------------------------------------

final DynamicLibrary _processLib = DynamicLibrary.process();

final Pointer<Uint8> Function(int) _malloc = _processLib
    .lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');

final void Function(Pointer<Uint8>) _free = _processLib
    .lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');

// ---------------------------------------------------------------------------
// Native `vcp_*` FFI signatures
// ---------------------------------------------------------------------------

typedef _VcpOpenNative = Uint64 Function(Pointer<Uint8>, Size, Bool);
typedef _VcpOpenDart = int Function(Pointer<Uint8>, int, bool);

typedef _VcpStatusNative = Int64 Function(Uint64, Pointer<Uint8>, Size);
typedef _VcpStatusDart = int Function(int, Pointer<Uint8>, int);

typedef _VcpLastErrorNative = Int64 Function(Uint64, Pointer<Uint8>, Size);
typedef _VcpLastErrorDart = int Function(int, Pointer<Uint8>, int);

typedef _VcpPluginOpNative = Int32 Function(Uint64, Pointer<Uint8>, Size);
typedef _VcpPluginOpDart = int Function(int, Pointer<Uint8>, int);

typedef _VcpInvokeNative = Int64 Function(
  Uint64,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
  Pointer<Uint8>,
  Size,
);
typedef _VcpInvokeDart = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
);

typedef _VcpArtworkNative = Int64 Function(Uint64, Pointer<Uint8>, Size, Pointer<Uint8>, Size);
typedef _VcpArtworkDart = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int);

typedef _VcpCloseNative = Bool Function(Uint64);
typedef _VcpCloseDart = bool Function(int);

// ---------------------------------------------------------------------------
// Typed error model
// ---------------------------------------------------------------------------

/// Exception thrown when a `vcp_*` provider host call fails.
class ProviderHostException implements Exception {
  const ProviderHostException(
    this.code,
    this.operation, [
    String? message,
    this.providerCode,
    this.retryAfterMs,
    this.errorCode,
  ]) : message = message ?? '';

  /// Invalid arguments, null pointer, invalid UTF-8/JSON, or unknown handle.
  static const int invalidArgs = -1;

  /// Output exceeded maximum ABI payload limit.
  static const int bufferTooSmall = -2;

  /// Generic host, runtime, serialization, or I/O failure.
  static const int hostError = -3;

  /// Caught panic across the FFI boundary.
  static const int panic = -4;

  /// Unsupported mode (e.g. live mode in non-live build) or unknown plugin.
  static const int unsupported = -5;

  /// Plugin is not installed or not currently active.
  static const int notActive = -7;

  /// Plugin grant was revoked mid-flight.
  static const int revoked = -8;

  /// Persisted trust state is missing, corrupt, or evicted.
  static const int evicted = -9;

  /// Cryptographic signature or digest verification failed.
  static const int tampered = -10;

  /// Plugin is currently in host-enforced rate-limit cooldown.
  static const int coolingDown = -11;

  /// Upstream returned HTTP 429 / RateLimited (which also armed cooldown).
  static const int rateLimited = -12;

  /// Host or transport is offline.
  static const int offline = -13;

  /// Invocation or upstream transport timed out.
  static const int timeout = -14;

  /// Security or egress policy denied the request.
  static const int policyDenied = -15;

  /// Raw negative C ABI error code (or 0 for failed `vcp_open`).
  final int code;

  /// Logical operation name (e.g. `open`, `activate`, `search`).
  final String operation;

  /// Optional contextual error detail.
  final String message;

  /// Vetted upstream provider code (e.g. `HTTP_429`, `TrackNotFound`) preserved
  /// by the host for this failure via `vcp_last_error`, when available.
  final String? providerCode;

  /// Upstream `Retry-After` hint in milliseconds, when present.
  final int? retryAfterMs;

  /// Contract error code (`rate_limited`, `no_match`, `unsupported_format`, ...)
  /// when the failure carried a typed domain error.
  final String? errorCode;

  bool get isInvalidArgs => code == invalidArgs;
  bool get isNotActive => code == notActive;
  bool get isRevoked => code == revoked;
  bool get isEvicted => code == evicted;
  bool get isTampered => code == tampered;
  bool get isCoolingDown => code == coolingDown;
  bool get isRateLimited => code == rateLimited;

  static String describeCode(int code) {
    switch (code) {
      case invalidArgs:
        return 'invalid arguments or handle';
      case bufferTooSmall:
        return 'output exceeds ABI buffer limit';
      case hostError:
        return 'host runtime error';
      case panic:
        return 'native panic caught at FFI boundary';
      case unsupported:
        return 'unsupported mode or unknown plugin';
      case notActive:
        return 'plugin is not active';
      case revoked:
        return 'plugin grant revoked';
      case evicted:
        return 'persisted trust state missing, corrupt, or evicted';
      case tampered:
        return 'digest or signature verification failed';
      case coolingDown:
        return 'plugin is cooling down after rate limit';
      case rateLimited:
        return 'upstream rate limited';
      case offline:
        return 'transport offline';
      case timeout:
        return 'request timed out';
      case policyDenied:
        return 'egress policy denied';
      default:
        return 'error code $code';
    }
  }

  @override
  String toString() {
    final detail = message.isNotEmpty ? message : describeCode(code);
    final buffer = StringBuffer('ProviderHostException($operation, code=$code): $detail');
    // Only host-vetted typed metadata is surfaced (the whitelisted
    // `vcp_last_error` fields copied by `_withErrorDetail`); raw host detail
    // such as URLs or tokens is never copied into the exception, so no secret
    // can leak through this string.
    if (errorCode != null) buffer.write(' errorCode=$errorCode');
    if (providerCode != null) buffer.write(' providerCode=$providerCode');
    if (retryAfterMs != null) buffer.write(' retryAfterMs=$retryAfterMs');
    return buffer.toString();
  }
}

// ---------------------------------------------------------------------------
// Typed response models
// ---------------------------------------------------------------------------
//
// Key-spelling convention: sanitized host payloads emit snake_case keys
// (`plugin_id`, `browse_id`, `color_argb`, `id`) while wire 1.2 plugin
// payloads use camelCase (`pluginId`, `browseId`, `colorArgb`, `shelfId`).
// Models accept both spellings through `??` alias fallbacks so either emitter
// parses identically.

/// Status of a single catalogue plugin reported by `vcp_status`.
class ProviderPluginStatus {
  const ProviderPluginStatus({
    required this.id,
    required this.name,
    required this.version,
    required this.installed,
    required this.active,
    required this.capabilities,
    required this.cooldownMs,
  });

  factory ProviderPluginStatus.fromJson(Map<String, Object?> json) {
    final rawCaps = json['capabilities'];
    return ProviderPluginStatus(
      id: json['id'] as String,
      name: json['name'] as String,
      version: json['version'] as String,
      installed: json['installed'] as bool,
      active: json['active'] as bool,
      capabilities: rawCaps is List
          ? rawCaps.map((e) => e.toString()).toList(growable: false)
          : const [],
      cooldownMs: (json['cooldown_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final String id;
  final String name;
  final String version;
  final bool installed;
  final bool active;
  final List<String> capabilities;
  final int cooldownMs;
}

/// Session and plugin status snapshot returned by `vcp_status`.
class ProviderStatus {
  const ProviderStatus({required this.liveMode, required this.plugins});

  factory ProviderStatus.fromJson(Map<String, Object?> json) {
    final rawPlugins = json['plugins'] as List<Object?>? ?? const [];
    return ProviderStatus(
      liveMode: json['live_mode'] as bool? ?? false,
      plugins: rawPlugins
          .map((e) => ProviderPluginStatus.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final bool liveMode;
  final List<ProviderPluginStatus> plugins;

  ProviderPluginStatus? pluginById(String id) {
    for (final plugin in plugins) {
      if (plugin.id == id) return plugin;
    }
    return null;
  }
}

/// Sanitized search item returned by `vcp_search` (zero raw URLs; opaque `artworkAsset`).
class ProviderSearchItem {
  const ProviderSearchItem({
    required this.providerId,
    required this.pluginId,
    required this.kind,
    required this.title,
    required this.artists,
    this.album,
    this.durationMs,
    this.artworkAsset,
  });

  factory ProviderSearchItem.fromJson(Map<String, Object?> json) {
    final rawArtists = json['artists'];
    return ProviderSearchItem(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      kind: json['kind'] as String,
      title: json['title'] as String,
      artists: rawArtists is List
          ? rawArtists.map((e) => e.toString()).toList(growable: false)
          : const [],
      album: json['album'] as String?,
      durationMs: (json['duration_ms'] as num?)?.toInt(),
      artworkAsset: json['artwork_asset'] as String?,
    );
  }

  final String providerId;
  final String pluginId;
  final String kind;
  final String title;
  final List<String> artists;
  final String? album;
  final int? durationMs;
  final String? artworkAsset;
}

/// Sanitized search response returned by `vcp_search`.
class ProviderSearchResult {
  const ProviderSearchResult({required this.query, required this.pluginId, required this.items});

  factory ProviderSearchResult.fromJson(Map<String, Object?> json) {
    final rawItems = json['items'] as List<Object?>? ?? const [];
    return ProviderSearchResult(
      query: json['query'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      items: rawItems
          .map((e) => ProviderSearchItem.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String query;
  final String pluginId;
  final List<ProviderSearchItem> items;
}

/// Sanitized stream resolution metadata returned by `vcp_resolve`.
///
/// Raw stream URLs are validated for HTTPS inside the native host and never
/// exposed across the FFI boundary to Dart.
class ProviderStreamResult {
  const ProviderStreamResult({
    required this.id,
    required this.pluginId,
    required this.streamCount,
    required this.mimeType,
    this.bitrateKbps,
    this.expiresAt,
  });

  factory ProviderStreamResult.fromJson(Map<String, Object?> json) {
    return ProviderStreamResult(
      id: json['id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      streamCount: (json['stream_count'] as num).toInt(),
      mimeType: json['mime_type'] as String,
      bitrateKbps: (json['bitrate_kbps'] as num?)?.toInt(),
      expiresAt: (json['expires_at'] as num?)?.toInt(),
    );
  }

  final String id;
  final String pluginId;
  final int streamCount;
  final String mimeType;
  final int? bitrateKbps;
  final int? expiresAt;
}

/// Lyrics response returned by `vcp_lyrics` (`LyricsOutput` contract JSON).
class ProviderLyricsResult {
  const ProviderLyricsResult({
    required this.providerId,
    required this.trackName,
    required this.artistName,
    this.albumName,
    this.durationMs,
    required this.instrumental,
    this.plainLyrics,
    this.syncedLyrics,
    this.hasWordSync,
  });

  factory ProviderLyricsResult.fromJson(Map<String, Object?> json) {
    return ProviderLyricsResult(
      providerId: (json['providerId'] ?? json['provider_id']) as String? ?? '',
      trackName: (json['trackName'] ?? json['track_name']) as String? ?? '',
      artistName: (json['artistName'] ?? json['artist_name']) as String? ?? '',
      albumName: (json['albumName'] ?? json['album_name']) as String?,
      durationMs: ((json['durationMs'] ?? json['duration_ms']) as num?)?.toInt(),
      instrumental: json['instrumental'] as bool? ?? false,
      plainLyrics: (json['plainLyrics'] ?? json['plain_lyrics']) as String?,
      syncedLyrics: (json['syncedLyrics'] ?? json['synced_lyrics']) as String?,
      hasWordSync: (json['hasWordSync'] ?? json['has_word_sync']) as bool?,
    );
  }

  final String providerId;
  final String trackName;
  final String artistName;
  final String? albumName;
  final int? durationMs;
  final bool instrumental;
  final String? plainLyrics;
  final String? syncedLyrics;
  final bool? hasWordSync;

  bool get hasSyncedLyrics => syncedLyrics != null && syncedLyrics!.isNotEmpty;
  bool get hasPlainLyrics => plainLyrics != null && plainLyrics!.isNotEmpty;
}

/// Sanitized lyrics-search candidate returned by `vcp_lyrics_search` (zero raw
/// URLs; opaque `artworkAsset`).
class ProviderLyricsSearchCandidate {
  const ProviderLyricsSearchCandidate({
    required this.providerId,
    required this.pluginId,
    required this.title,
    required this.artists,
    this.album,
    this.durationMs,
    this.isrc,
    this.explicit,
    this.artworkAsset,
  });

  factory ProviderLyricsSearchCandidate.fromJson(Map<String, Object?> json) {
    final rawArtists = json['artists'];
    return ProviderLyricsSearchCandidate(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      title: json['title'] as String,
      artists: rawArtists is List
          ? rawArtists.map((e) => e.toString()).toList(growable: false)
          : const [],
      album: json['album'] as String?,
      durationMs: (json['duration_ms'] as num?)?.toInt(),
      isrc: json['isrc'] as String?,
      explicit: json['explicit'] as bool?,
      artworkAsset: json['artwork_asset'] as String?,
    );
  }

  final String providerId;
  final String pluginId;
  final String title;
  final List<String> artists;
  final String? album;
  final int? durationMs;
  final String? isrc;
  final bool? explicit;
  final String? artworkAsset;
}

/// Sanitized lyrics-search response returned by `vcp_lyrics_search`.
class ProviderLyricsSearchResult {
  const ProviderLyricsSearchResult({
    required this.query,
    required this.pluginId,
    required this.candidates,
  });

  factory ProviderLyricsSearchResult.fromJson(Map<String, Object?> json) {
    final rawCandidates = json['candidates'] as List<Object?>? ?? const [];
    return ProviderLyricsSearchResult(
      query: json['query'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      candidates: rawCandidates
          .map((e) => ProviderLyricsSearchCandidate.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String query;
  final String pluginId;
  final List<ProviderLyricsSearchCandidate> candidates;
}

/// Opaque artwork bytes and accent header returned by `vcp_artwork`.
class ProviderArtworkBytes {
  const ProviderArtworkBytes(this.bytes, this.r, this.g, this.b, this.isFallback);

  final Uint8List bytes;
  final int r;
  final int g;
  final int b;
  final bool isFallback;
}

/// Sanitized catalog shelf item (opaque `artworkAsset`, zero raw URLs).
class ProviderCatalogItem {
  const ProviderCatalogItem({
    required this.providerId,
    required this.pluginId,
    required this.kind,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.explicit,
  });

  factory ProviderCatalogItem.fromJson(Map<String, Object?> json) {
    return ProviderCatalogItem(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      kind: json['kind'] as String,
      title: json['title'] as String,
      subtitle: json['subtitle'] as String?,
      artworkAsset: json['artwork_asset'] as String?,
      explicit: json['explicit'] as bool?,
    );
  }

  final String providerId;
  final String pluginId;
  final String kind;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final bool? explicit;
}

/// Reads a required string field from a provider payload, accepting the
/// alternate [alias] spelling when [key] is absent.
///
/// The real host schema (`SdkCatalogNavButton` in sdk_ffi.rs) marks `label`
/// and `browse_id` as required strings, so a missing or non-string value means
/// a malformed payload: throw a descriptive [FormatException] instead of
/// silently defaulting to '' and hiding the corruption.
String _requiredPayloadString(Map<String, Object?> json, String key, [String? alias]) {
  final value = json[key] ?? (alias == null ? null : json[alias]);
  if (value is String) return value;
  throw FormatException('provider payload missing required string "$key"');
}

/// Sanitized catalog navigation button returned on wire-1.2 shelves
/// (`CatalogNavButton`, from YTM `musicNavigationButtonRenderer` with
/// `clickCommand.browseEndpoint` and `solid.leftStripeColor`).
///
/// Carries the real display label, the optional YTM ARGB stripe color, the
/// target browse ID, and the Innertube browse `params` token used for
/// `catalogCategory` drill-down. `label` and `browseId` are required by the
/// host schema; the `colorArgb`/`color_argb` and `browseId`/`browse_id`
/// spellings are both accepted. No raw URLs ever cross the FFI boundary.
class ProviderCatalogNavButton {
  const ProviderCatalogNavButton({
    required this.label,
    this.colorArgb,
    required this.browseId,
    this.params,
  });

  factory ProviderCatalogNavButton.fromJson(Map<String, Object?> json) {
    return ProviderCatalogNavButton(
      label: _requiredPayloadString(json, 'label'),
      colorArgb: ((json['colorArgb'] ?? json['color_argb']) as num?)?.toInt(),
      browseId: _requiredPayloadString(json, 'browseId', 'browse_id'),
      params: json['params'] as String?,
    );
  }

  final String label;
  final int? colorArgb;
  final String browseId;
  final String? params;
}

/// Sanitized catalog shelf returned by `vcp_catalog_home` / `vcp_catalog_artist`
/// and the wire 1.2 explore endpoints. `buttons` is empty on wire 1.0/1.1
/// shelves and populated by `catalogExplore` / `catalogMoodsGenres` /
/// `catalogCategory` (wire 1.2+). The shelf id accepts both the sanitized
/// `id` and the wire 1.2 `shelfId` spellings.
class ProviderCatalogShelf {
  const ProviderCatalogShelf({
    this.id,
    required this.title,
    this.subtitle,
    required this.items,
    this.buttons = const [],
  });

  factory ProviderCatalogShelf.fromJson(Map<String, Object?> json) {
    final rawItems = json['items'] as List<Object?>? ?? const [];
    final rawButtons = json['buttons'] as List<Object?>? ?? const [];
    return ProviderCatalogShelf(
      id: (json['id'] ?? json['shelfId']) as String?,
      title: json['title'] as String,
      subtitle: json['subtitle'] as String?,
      items: rawItems
          .map((e) => ProviderCatalogItem.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
      buttons: rawButtons
          .map((e) => ProviderCatalogNavButton.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String? id;
  final String title;
  final String? subtitle;
  final List<ProviderCatalogItem> items;

  /// Real navigation buttons on this shelf (wire 1.2+). Empty when the
  /// plugin or host library predates wire 1.2.
  final List<ProviderCatalogNavButton> buttons;
}

/// Sanitized catalog track returned by album, artist, or playlist detail endpoints.
class ProviderCatalogTrack {
  const ProviderCatalogTrack({
    required this.providerId,
    required this.pluginId,
    required this.title,
    required this.artists,
    this.album,
    this.albumId,
    this.trackNumber,
    this.discNumber,
    this.durationMs,
    this.isrc,
    this.explicit,
    this.artworkAsset,
  });

  factory ProviderCatalogTrack.fromJson(Map<String, Object?> json) {
    final rawArtists = json['artists'];
    return ProviderCatalogTrack(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      title: json['title'] as String,
      artists: rawArtists is List
          ? rawArtists.map((e) => e.toString()).toList(growable: false)
          : const [],
      album: json['album'] as String?,
      albumId: json['album_id'] as String?,
      trackNumber: (json['track_number'] as num?)?.toInt(),
      discNumber: (json['disc_number'] as num?)?.toInt(),
      durationMs: (json['duration_ms'] as num?)?.toInt(),
      isrc: json['isrc'] as String?,
      explicit: json['explicit'] as bool?,
      artworkAsset: json['artwork_asset'] as String?,
    );
  }

  final String providerId;
  final String pluginId;
  final String title;
  final List<String> artists;
  final String? album;
  final String? albumId;
  final int? trackNumber;
  final int? discNumber;
  final int? durationMs;
  final String? isrc;
  final bool? explicit;
  final String? artworkAsset;
}

/// Sanitized Home/Explore browse result returned by `vcp_catalog_home`.
class ProviderCatalogHomeResult {
  const ProviderCatalogHomeResult({
    required this.pluginId,
    required this.shelves,
    this.continuation,
  });

  factory ProviderCatalogHomeResult.fromJson(Map<String, Object?> json) {
    final rawShelves = json['shelves'] as List<Object?>? ?? const [];
    return ProviderCatalogHomeResult(
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      shelves: rawShelves
          .map((e) => ProviderCatalogShelf.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
      continuation: json['continuation'] as String?,
    );
  }

  final String pluginId;
  final List<ProviderCatalogShelf> shelves;
  final String? continuation;
}

/// Sanitized Explore page result returned by `vcp_catalog_explore` (wire 1.2+).
///
/// Shelves may carry real navigation `buttons` (moods & genres entry points)
/// alongside or instead of items.
class ProviderCatalogExploreResult {
  const ProviderCatalogExploreResult({required this.pluginId, required this.shelves});

  factory ProviderCatalogExploreResult.fromJson(Map<String, Object?> json) {
    final rawShelves = json['shelves'] as List<Object?>? ?? const [];
    return ProviderCatalogExploreResult(
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String? ?? '',
      shelves: rawShelves
          .map((e) => ProviderCatalogShelf.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String pluginId;
  final List<ProviderCatalogShelf> shelves;
}

/// Sanitized Moods & Genres result returned by `vcp_catalog_moods_genres`
/// (wire 1.2+). Typically two button-only shelves ("Moods" and "Genres")
/// whose `buttons` carry the real category labels, ARGB colors, and
/// drill-down `params` consumed by `catalogCategory`.
class ProviderCatalogMoodsGenresResult {
  const ProviderCatalogMoodsGenresResult({required this.pluginId, required this.shelves});

  factory ProviderCatalogMoodsGenresResult.fromJson(Map<String, Object?> json) {
    final rawShelves = json['shelves'] as List<Object?>? ?? const [];
    return ProviderCatalogMoodsGenresResult(
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String? ?? '',
      shelves: rawShelves
          .map((e) => ProviderCatalogShelf.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String pluginId;
  final List<ProviderCatalogShelf> shelves;
}

/// Sanitized category page result returned by `vcp_catalog_category`
/// (wire 1.2+): the drill-down target of a `ProviderCatalogNavButton`.
class ProviderCatalogCategoryResult {
  const ProviderCatalogCategoryResult({
    required this.pluginId,
    required this.title,
    required this.shelves,
    this.continuation,
  });

  factory ProviderCatalogCategoryResult.fromJson(Map<String, Object?> json) {
    final rawShelves = json['shelves'] as List<Object?>? ?? const [];
    return ProviderCatalogCategoryResult(
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String? ?? '',
      title: json['title'] as String? ?? '',
      shelves: rawShelves
          .map((e) => ProviderCatalogShelf.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
      continuation: json['continuation'] as String?,
    );
  }

  final String pluginId;
  final String title;
  final List<ProviderCatalogShelf> shelves;
  final String? continuation;
}

/// Sanitized album detail result returned by `vcp_catalog_album`.
class ProviderCatalogAlbumResult {
  const ProviderCatalogAlbumResult({
    required this.providerId,
    required this.pluginId,
    required this.title,
    required this.artists,
    this.artistIds = const [],
    this.year,
    this.artworkAsset,
    this.description,
    required this.tracks,
  });

  factory ProviderCatalogAlbumResult.fromJson(Map<String, Object?> json) {
    final rawArtists = json['artists'];
    final rawArtistIds = json['artist_ids'];
    final rawTracks = json['tracks'] as List<Object?>? ?? const [];
    return ProviderCatalogAlbumResult(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      title: json['title'] as String,
      artists: rawArtists is List
          ? rawArtists.map((e) => e.toString()).toList(growable: false)
          : const [],
      artistIds: rawArtistIds is List
          ? rawArtistIds.map((e) => e.toString()).toList(growable: false)
          : const [],
      year: (json['year'] as num?)?.toInt(),
      artworkAsset: json['artwork_asset'] as String?,
      description: json['description'] as String?,
      tracks: rawTracks
          .map((e) => ProviderCatalogTrack.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String providerId;
  final String pluginId;
  final String title;
  final List<String> artists;
  final List<String> artistIds;
  final int? year;
  final String? artworkAsset;
  final String? description;
  final List<ProviderCatalogTrack> tracks;
}

/// Sanitized artist detail result returned by `vcp_catalog_artist`.
class ProviderCatalogArtistResult {
  const ProviderCatalogArtistResult({
    required this.providerId,
    required this.pluginId,
    required this.name,
    this.artworkAsset,
    this.description,
    required this.topTracks,
    required this.shelves,
  });

  factory ProviderCatalogArtistResult.fromJson(Map<String, Object?> json) {
    final rawTracks = json['top_tracks'] as List<Object?>? ?? const [];
    final rawShelves = json['shelves'] as List<Object?>? ?? const [];
    return ProviderCatalogArtistResult(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      name: json['name'] as String,
      artworkAsset: json['artwork_asset'] as String?,
      description: json['description'] as String?,
      topTracks: rawTracks
          .map((e) => ProviderCatalogTrack.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
      shelves: rawShelves
          .map((e) => ProviderCatalogShelf.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
    );
  }

  final String providerId;
  final String pluginId;
  final String name;
  final String? artworkAsset;
  final String? description;
  final List<ProviderCatalogTrack> topTracks;
  final List<ProviderCatalogShelf> shelves;
}

/// Sanitized playlist detail result returned by `vcp_catalog_playlist`.
class ProviderCatalogPlaylistResult {
  const ProviderCatalogPlaylistResult({
    required this.providerId,
    required this.pluginId,
    required this.title,
    this.author,
    this.artworkAsset,
    this.description,
    this.trackCount,
    required this.tracks,
    this.continuation,
  });

  factory ProviderCatalogPlaylistResult.fromJson(Map<String, Object?> json) {
    final rawTracks = json['tracks'] as List<Object?>? ?? const [];
    return ProviderCatalogPlaylistResult(
      providerId: json['provider_id'] as String,
      pluginId: (json['plugin_id'] ?? json['pluginId']) as String,
      title: json['title'] as String,
      author: json['author'] as String?,
      artworkAsset: json['artwork_asset'] as String?,
      description: json['description'] as String?,
      trackCount: (json['track_count'] as num?)?.toInt(),
      tracks: rawTracks
          .map((e) => ProviderCatalogTrack.fromJson((e as Map).cast<String, Object?>()))
          .toList(growable: false),
      continuation: json['continuation'] as String?,
    );
  }

  final String providerId;
  final String pluginId;
  final String title;
  final String? author;
  final String? artworkAsset;
  final String? description;
  final int? trackCount;
  final List<ProviderCatalogTrack> tracks;
  final String? continuation;
}

// ---------------------------------------------------------------------------
// ProviderHost FFI client
// ---------------------------------------------------------------------------

/// High-level Dart client backed by a `vcp_*` native provider host session.
///
/// Note: `vcp_resolve_playback_url` is intentionally NOT bound in Dart so raw
/// media stream URLs remain strictly inside native platform audio hosts.
class ProviderHost {
  ProviderHost._(DynamicLibrary lib, this._handle)
    : _vcpStatus = lib.lookupFunction<_VcpStatusNative, _VcpStatusDart>('vcp_status'),
      _vcpActivate = lib.lookupFunction<_VcpPluginOpNative, _VcpPluginOpDart>('vcp_activate'),
      _vcpReactivate = lib.lookupFunction<_VcpPluginOpNative, _VcpPluginOpDart>('vcp_reactivate'),
      _vcpDeactivate = lib.lookupFunction<_VcpPluginOpNative, _VcpPluginOpDart>('vcp_deactivate'),
      _vcpSearch = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>('vcp_search'),
      _vcpResolve = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>('vcp_resolve'),
      _vcpLyrics = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>('vcp_lyrics'),
      _vcpLyricsSearch = _lookupOptionalInvoke(lib, 'vcp_lyrics_search'),
      _vcpCatalogHome = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>('vcp_catalog_home'),
      _vcpCatalogAlbum = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>('vcp_catalog_album'),
      _vcpCatalogArtist = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>(
        'vcp_catalog_artist',
      ),
      _vcpCatalogPlaylist = lib.lookupFunction<_VcpInvokeNative, _VcpInvokeDart>(
        'vcp_catalog_playlist',
      ),
      _vcpCatalogExplore = _lookupOptionalInvoke(lib, 'vcp_catalog_explore'),
      _vcpCatalogMoodsGenres = _lookupOptionalInvoke(lib, 'vcp_catalog_moods_genres'),
      _vcpCatalogCategory = _lookupOptionalInvoke(lib, 'vcp_catalog_category'),
      _vcpArtwork = lib.lookupFunction<_VcpArtworkNative, _VcpArtworkDart>('vcp_artwork'),
      _vcpClose = lib.lookupFunction<_VcpCloseNative, _VcpCloseDart>('vcp_close'),
      _vcpLastError = _lookupOptionalLastError(lib, 'vcp_last_error');

  /// Looks up an optional `vcp_*` invoke symbol, returning null (instead of
  /// throwing) when the loaded library predates it so older host dylibs keep
  /// working with this SDK.
  ///
  /// Only the lookup itself is guarded: `DynamicLibrary.lookup` throws
  /// `ArgumentError` exactly when the symbol is missing (verified on Dart
  /// 3.14), so any other failure — including an `asFunction` signature
  /// mismatch — keeps surfacing instead of being swallowed as "absent".
  static _VcpInvokeDart? _lookupOptionalInvoke(DynamicLibrary lib, String symbol) {
    final Pointer<NativeFunction<_VcpInvokeNative>> pointer;
    try {
      pointer = lib.lookup<NativeFunction<_VcpInvokeNative>>(symbol);
    } on ArgumentError {
      return null;
    }
    if (pointer == nullptr) return null;
    return pointer.asFunction<_VcpInvokeDart>();
  }

  /// Looks up the optional `vcp_last_error` symbol; null when the loaded
  /// library predates structured error details. The catch is narrowed to the
  /// missing-symbol `ArgumentError` for the same reason as
  /// [_lookupOptionalInvoke].
  static _VcpLastErrorDart? _lookupOptionalLastError(DynamicLibrary lib, String symbol) {
    final Pointer<NativeFunction<_VcpLastErrorNative>> pointer;
    try {
      pointer = lib.lookup<NativeFunction<_VcpLastErrorNative>>(symbol);
    } on ArgumentError {
      return null;
    }
    if (pointer == nullptr) return null;
    return pointer.asFunction<_VcpLastErrorDart>();
  }

  /// Opens a provider host session from an already-loaded [DynamicLibrary].
  ///
  /// When [trustDir] is omitted or empty, uses ephemeral in-memory trust
  /// verified from the embedded signed catalogue. When [trustDir] is provided,
  /// restores persisted trust state if present or verifies and persists trust.
  factory ProviderHost.open(DynamicLibrary lib, {String? trustDir, bool liveMode = false}) {
    final openFn = lib.lookupFunction<_VcpOpenNative, _VcpOpenDart>('vcp_open');
    final int handle;
    if (trustDir == null || trustDir.isEmpty) {
      handle = openFn(nullptr, 0, liveMode);
    } else {
      handle = _withUtf8Bytes(trustDir, (ptr, len) => openFn(ptr, len, liveMode));
    }
    if (handle == 0) {
      throw ProviderHostException(
        0,
        'open',
        liveMode
            ? 'failed to open session (live mode may be disabled in this build)'
            : 'failed to open provider host session',
      );
    }
    return ProviderHost._(lib, handle);
  }

  /// Opens `libvehicoule_providers.{dylib,so}` at [libraryPath] and opens a session.
  factory ProviderHost.openPath(String libraryPath, {String? trustDir, bool liveMode = false}) {
    return ProviderHost.open(
      DynamicLibrary.open(libraryPath),
      trustDir: trustDir,
      liveMode: liveMode,
    );
  }

  /// Built-in signed plugin IDs.
  static const String ytmPluginId = 'org.vehicoule.ytm';
  static const String lrclibPluginId = 'org.vehicoule.lrclib';

  int _handle;
  bool _closed = false;

  final _VcpStatusDart _vcpStatus;
  final _VcpPluginOpDart _vcpActivate;
  final _VcpPluginOpDart _vcpReactivate;
  final _VcpPluginOpDart _vcpDeactivate;
  final _VcpInvokeDart _vcpSearch;
  final _VcpInvokeDart _vcpResolve;
  final _VcpInvokeDart _vcpLyrics;
  final _VcpInvokeDart? _vcpLyricsSearch;
  final _VcpInvokeDart _vcpCatalogHome;
  final _VcpInvokeDart _vcpCatalogAlbum;
  final _VcpInvokeDart _vcpCatalogArtist;
  final _VcpInvokeDart _vcpCatalogPlaylist;
  final _VcpInvokeDart? _vcpCatalogExplore;
  final _VcpInvokeDart? _vcpCatalogMoodsGenres;
  final _VcpInvokeDart? _vcpCatalogCategory;
  final _VcpArtworkDart _vcpArtwork;
  final _VcpCloseDart _vcpClose;
  final _VcpLastErrorDart? _vcpLastError;

  int get handle => _handle;

  /// Opaque integer handle ID that Dart may pass to native audio bridges
  /// (Kotlin `BloodAudioBridge` / Swift host) without ever receiving raw URLs.
  int get nativeHandle => _handle;

  bool get isClosed => _closed;

  void _ensureOpen(String operation) {
    if (_closed || _handle == 0) {
      throw ProviderHostException(
        ProviderHostException.invalidArgs,
        operation,
        'provider host session is closed',
      );
    }
  }

  /// Queries session mode and per-plugin activation, installation, capability,
  /// and cooldown status.
  ProviderStatus status() {
    _ensureOpen('status');
    final raw = _callWithProbedBuffer(
      'status',
      initialCapacity: 4096,
      invoke: (outPtr, outLen) => _vcpStatus(_handle, outPtr, outLen),
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderStatus.fromJson(decoded);
  }

  /// Activates [pluginId] from the verified catalogue (and persists trust/slot
  /// metadata when opened with a `trustDir`).
  void activate(String pluginId) {
    _ensureOpen('activate');
    final rc = _withUtf8Bytes(pluginId, (ptr, len) => _vcpActivate(_handle, ptr, len));
    if (rc != 0) {
      throw ProviderHostException(rc, 'activate');
    }
  }

  /// Reactivates [pluginId] offline from the persisted trust directory.
  /// Fails closed with [ProviderHostException.evicted] or
  /// [ProviderHostException.tampered] if persisted state is missing or altered.
  void reactivate(String pluginId) {
    _ensureOpen('reactivate');
    final rc = _withUtf8Bytes(pluginId, (ptr, len) => _vcpReactivate(_handle, ptr, len));
    if (rc != 0) {
      throw ProviderHostException(rc, 'reactivate');
    }
  }

  /// Deactivates [pluginId] and retires its native egress grant cleanly.
  void deactivate(String pluginId) {
    _ensureOpen('deactivate');
    final rc = _withUtf8Bytes(pluginId, (ptr, len) => _vcpDeactivate(_handle, ptr, len));
    if (rc != 0) {
      throw ProviderHostException(rc, 'deactivate');
    }
  }

  /// Runs a provider search and returns sanitized results with opaque artwork
  /// tokens (`artworkAsset`) and zero raw URLs.
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) {
    _ensureOpen('search');
    final payload = <String, Object?>{
      'query': query,
      if (kind != null) 'kind': kind,
      'limit': limit,
      if (universe != null) 'universe': universe,
      if (locale != null) 'locale': locale,
    };
    final raw = _invokeJson(
      'search',
      pluginId,
      jsonEncode(payload),
      _vcpSearch,
      initialCapacity: 16384,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderSearchResult.fromJson(decoded);
  }

  /// Resolves a track identifier and returns sanitized stream metadata.
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) {
    _ensureOpen('resolve');
    final payload = <String, Object?>{
      'id': id,
      if (preferredClient != null) 'preferred_client': preferredClient,
    };
    final raw = _invokeJson(
      'resolve',
      pluginId,
      jsonEncode(payload),
      _vcpResolve,
      initialCapacity: 4096,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderStreamResult.fromJson(decoded);
  }

  /// Fetches synced/plain lyrics via [pluginId] (e.g. `org.vehicoule.lrclib`).
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) {
    _ensureOpen('lyrics');
    final payload = <String, Object?>{
      'title': title,
      'artist': artist,
      if (artists != null) 'artists': artists,
      if (album != null) 'album': album,
      if (durationMs != null) 'duration_ms': durationMs,
      if (isrc != null) 'isrc': isrc,
    };
    final raw = _invokeJson(
      'lyrics',
      pluginId,
      jsonEncode(payload),
      _vcpLyrics,
      initialCapacity: 16384,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderLyricsResult.fromJson(decoded);
  }

  /// Searches for candidate tracks matching a lyric line via `vcp_lyrics_search`
  /// (providers with the `lyrics-search` capability, e.g. `org.vehicoule.ytm`).
  /// Returns sanitized candidates with opaque artwork tokens and zero raw URLs.
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) {
    _ensureOpen('lyricsSearch');
    final fn = _vcpLyricsSearch;
    if (fn == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'lyricsSearch',
        'vcp_lyrics_search is not exported by this provider host library',
      );
    }
    final payload = <String, Object?>{'lyric_query': lyricQuery, 'limit': limit};
    final raw = _invokeJson(
      'lyricsSearch',
      pluginId,
      jsonEncode(payload),
      fn,
      initialCapacity: 16384,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderLyricsSearchResult.fromJson(decoded);
  }

  /// Fetches Home/Explore shelves via `vcp_catalog_home` with opaque artwork tokens.
  ProviderCatalogHomeResult catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) {
    _ensureOpen('catalogHome');
    final payload = <String, Object?>{
      if (universe != null) 'universe': universe,
      if (locale != null) 'locale': locale,
      if (continuation != null) 'continuation': continuation,
    };
    final raw = _invokeJson(
      'catalogHome',
      pluginId,
      jsonEncode(payload),
      _vcpCatalogHome,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogHomeResult.fromJson(decoded);
  }

  /// Fetches album detail via `vcp_catalog_album` with opaque artwork tokens.
  ProviderCatalogAlbumResult catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  }) {
    _ensureOpen('catalogAlbum');
    final payload = <String, Object?>{
      'provider_id': providerId,
      if (locale != null) 'locale': locale,
    };
    final raw = _invokeJson(
      'catalogAlbum',
      pluginId,
      jsonEncode(payload),
      _vcpCatalogAlbum,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogAlbumResult.fromJson(decoded);
  }

  /// Fetches artist detail via `vcp_catalog_artist` with opaque artwork tokens.
  ProviderCatalogArtistResult catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  }) {
    _ensureOpen('catalogArtist');
    final payload = <String, Object?>{
      'provider_id': providerId,
      if (locale != null) 'locale': locale,
    };
    final raw = _invokeJson(
      'catalogArtist',
      pluginId,
      jsonEncode(payload),
      _vcpCatalogArtist,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogArtistResult.fromJson(decoded);
  }

  /// Fetches playlist detail via `vcp_catalog_playlist` with opaque artwork tokens.
  ProviderCatalogPlaylistResult catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  }) {
    _ensureOpen('catalogPlaylist');
    final payload = <String, Object?>{
      'provider_id': providerId,
      if (locale != null) 'locale': locale,
      if (continuation != null) 'continuation': continuation,
    };
    final raw = _invokeJson(
      'catalogPlaylist',
      pluginId,
      jsonEncode(payload),
      _vcpCatalogPlaylist,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogPlaylistResult.fromJson(decoded);
  }

  /// Fetches the Explore page (`FEmusic_explore`) via `vcp_catalog_explore`
  /// (wire 1.2+), including real `musicNavigationButtonRenderer` nav buttons.
  ///
  /// Throws [ProviderHostException] with `code == unsupported` when the loaded
  /// library predates the symbol, and with `errorCode == 'unsupported_format'`
  /// when the plugin negotiated a wire version below 1.2. Callers treat both
  /// as a graceful empty result; `rate_limited` and other domain errors
  /// propagate with their typed detail intact.
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) {
    _ensureOpen('catalogExplore');
    final fn = _vcpCatalogExplore;
    if (fn == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogExplore',
        'vcp_catalog_explore is not exported by this provider host library',
      );
    }
    final payload = <String, Object?>{if (hl != null) 'hl': hl, if (gl != null) 'gl': gl};
    final raw = _invokeJson(
      'catalogExplore',
      pluginId,
      jsonEncode(payload),
      fn,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogExploreResult.fromJson(decoded);
  }

  /// Fetches the Moods & Genres page (`FEmusic_moods_and_genres`) via
  /// `vcp_catalog_moods_genres` (wire 1.2+). Returns button-only shelves
  /// whose nav buttons carry the real category labels, ARGB colors, and
  /// drill-down `params`.
  ///
  /// Error semantics match [catalogExplore].
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) {
    _ensureOpen('catalogMoodsGenres');
    final fn = _vcpCatalogMoodsGenres;
    if (fn == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogMoodsGenres',
        'vcp_catalog_moods_genres is not exported by this provider host library',
      );
    }
    final payload = <String, Object?>{if (hl != null) 'hl': hl, if (gl != null) 'gl': gl};
    final raw = _invokeJson(
      'catalogMoodsGenres',
      pluginId,
      jsonEncode(payload),
      fn,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogMoodsGenresResult.fromJson(decoded);
  }

  /// Returns [params] when it is a non-blank category token; otherwise throws
  /// [ProviderHostException] with [ProviderHostException.invalidArgs].
  ///
  /// Mirrors the host-side guard in `catalog_category_impl` (EXPLORE-1.2.md
  /// §5.3): `params` is the only category page identifier, so empty or
  /// whitespace-only values are refused locally before any native call.
  static String requireCategoryParams(String params) {
    if (params.trim().isEmpty) {
      throw const ProviderHostException(
        ProviderHostException.invalidArgs,
        'catalogCategory',
        'catalogCategory requires a non-blank params token',
      );
    }
    return params;
  }

  /// Fetches a single Moods & Genres category page via `vcp_catalog_category`
  /// (wire 1.2+), drilling down with the [params] token from the originating
  /// `ProviderCatalogNavButton`.
  ///
  /// Error semantics match [catalogExplore]; a blank [params] throws
  /// [ProviderHostException.invalidArgs] locally before any native call.
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) {
    _ensureOpen('catalogCategory');
    final fn = _vcpCatalogCategory;
    if (fn == null) {
      throw const ProviderHostException(
        ProviderHostException.unsupported,
        'catalogCategory',
        'vcp_catalog_category is not exported by this provider host library',
      );
    }
    final token = requireCategoryParams(params);
    final payload = <String, Object?>{
      'params': token,
      if (hl != null) 'hl': hl,
      if (gl != null) 'gl': gl,
      if (continuation != null) 'continuation': continuation,
    };
    final raw = _invokeJson(
      'catalogCategory',
      pluginId,
      jsonEncode(payload),
      fn,
      initialCapacity: 32768,
    );
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    return ProviderCatalogCategoryResult.fromJson(decoded);
  }

  /// Fetches HD artwork bytes for an opaque token (`"media:remote:<hex>"` or
  /// `"remote:<hex>"`) through the native host allowlist and revocable grant.
  ProviderArtworkBytes fetchArtwork(String token) {
    _ensureOpen('artwork');
    final packed = _withUtf8Bytes(token, (tokenPtr, tokenLen) {
      return _callWithProbedBytes(
        'artwork',
        initialCapacity: 65536,
        invoke: (outPtr, outLen) => _vcpArtwork(_handle, tokenPtr, tokenLen, outPtr, outLen),
      );
    });
    if (packed.length < 4) {
      throw const ProviderHostException(
        ProviderHostException.hostError,
        'artwork',
        'malformed artwork response payload',
      );
    }
    return ProviderArtworkBytes(
      Uint8List.fromList(packed.sublist(4)),
      packed[0],
      packed[1],
      packed[2],
      packed[3] != 0,
    );
  }

  /// Closes the native session handle and retires any active grants.
  /// Idempotent: returns `true` on first close, `false` if already closed.
  bool close() {
    if (_closed || _handle == 0) {
      return false;
    }
    final h = _handle;
    _closed = true;
    _handle = 0;
    return _vcpClose(h);
  }

  String _invokeJson(
    String operation,
    String pluginId,
    String inputJson,
    _VcpInvokeDart fn, {
    required int initialCapacity,
  }) {
    try {
      return _withUtf8Bytes(pluginId, (pluginPtr, pluginLen) {
        return _withUtf8Bytes(inputJson, (inputPtr, inputLen) {
          return _callWithProbedBuffer(
            operation,
            initialCapacity: initialCapacity,
            invoke: (outPtr, outLen) =>
                fn(_handle, pluginPtr, pluginLen, inputPtr, inputLen, outPtr, outLen),
          );
        });
      });
    } on ProviderHostException catch (e) {
      throw _withErrorDetail(e);
    }
  }

  /// Rethrows [e] enriched with the typed error detail recorded by the host for
  /// the failed plugin invocation (`providerCode`, `retryAfterMs`, `errorCode`)
  /// when `vcp_last_error` is available and the recorded detail correlates with
  /// [e]'s code. Best-effort: any lookup or fetch failure returns [e] unchanged.
  ///
  /// Only those three whitelisted, host-vetted fields are copied out of the
  /// `vcp_last_error` JSON; any other host-recorded detail is ignored so raw
  /// URLs, tokens or upstream responses can never leak into Dart-side
  /// exceptions or logs.
  ProviderHostException _withErrorDetail(ProviderHostException e) {
    final fn = _vcpLastError;
    if (fn == null || _closed || _handle == 0) {
      return e;
    }
    final Map<String, Object?> detail;
    try {
      final fetched = _fetchLastError(fn);
      if (fetched == null) {
        return e;
      }
      detail = fetched;
    } catch (_) {
      return e;
    }
    // Correlate with this failure's code so a stale detail from an earlier
    // call is never misattributed to this exception.
    if ((detail['code'] as num?)?.toInt() != e.code) {
      return e;
    }
    return ProviderHostException(
      e.code,
      e.operation,
      e.message,
      detail['provider_code'] as String?,
      (detail['retry_after_ms'] as num?)?.toInt(),
      detail['error_code'] as String?,
    );
  }

  /// Fetches the host-recorded error detail JSON via `vcp_last_error`, or null
  /// when the host has no detail recorded for this session.
  Map<String, Object?>? _fetchLastError(_VcpLastErrorDart fn) {
    final required = fn(_handle, nullptr, 0);
    if (required < 0) {
      throw ProviderHostException(required, 'lastError');
    }
    if (required == 0) {
      return null;
    }
    final buf = _malloc(required);
    if (buf == nullptr) {
      throw const ProviderHostException(
        ProviderHostException.hostError,
        'lastError',
        'native buffer allocation failed',
      );
    }
    try {
      final written = fn(_handle, buf, required);
      if (written < 0) {
        throw ProviderHostException(written, 'lastError');
      }
      if (written == 0) {
        return null;
      }
      return jsonDecode(utf8.decode(buf.asTypedList(written))) as Map<String, Object?>;
    } finally {
      _free(buf);
    }
  }

  static Uint8List _callWithProbedBytes(
    String operation, {
    required int initialCapacity,
    required int Function(Pointer<Uint8> outPtr, int outLen) invoke,
  }) {
    var capacity = initialCapacity;
    for (var attempt = 0; attempt < 3; attempt++) {
      final buf = _malloc(capacity);
      if (buf == nullptr) {
        throw ProviderHostException(
          ProviderHostException.hostError,
          operation,
          'native buffer allocation failed ($capacity bytes)',
        );
      }
      try {
        final required = invoke(buf, capacity);
        if (required < 0) {
          throw ProviderHostException(required, operation);
        }
        if (required == 0) {
          return Uint8List(0);
        }
        if (required <= capacity) {
          return Uint8List.fromList(buf.asTypedList(required));
        }
        capacity = required;
      } finally {
        _free(buf);
      }
    }
    throw ProviderHostException(
      ProviderHostException.bufferTooSmall,
      operation,
      'output size grew across retries',
    );
  }

  static String _callWithProbedBuffer(
    String operation, {
    required int initialCapacity,
    required int Function(Pointer<Uint8> outPtr, int outLen) invoke,
  }) {
    final bytes = _callWithProbedBytes(operation, initialCapacity: initialCapacity, invoke: invoke);
    if (bytes.isEmpty) {
      return '';
    }
    return utf8.decode(bytes);
  }

  static T _withUtf8Bytes<T>(String text, T Function(Pointer<Uint8> ptr, int len) body) {
    final bytes = utf8.encode(text);
    if (bytes.isEmpty) {
      return body(nullptr, 0);
    }
    final buf = _malloc(bytes.length);
    if (buf == nullptr) {
      throw const ProviderHostException(
        ProviderHostException.hostError,
        'alloc',
        'native input buffer allocation failed',
      );
    }
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      return body(buf, bytes.length);
    } finally {
      _free(buf);
    }
  }
}
