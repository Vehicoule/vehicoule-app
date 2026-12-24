import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/blood/blood_shell_path.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/search/search_models.dart';

import 'blood_fixture_catalog.dart';

// -----------------------------------------------------------------------------
// Deterministic in-memory Blood API v1 fake wire server
// -----------------------------------------------------------------------------

final class _FakeBloodServer {
  _FakeBloodServer({this.session = '101'}) {
    // Seed a duplicate-occurrence queue [42, 43, 42] matching durable.blood.
    _queue.add((entry: LoadRef(session, '${_nextEntrySerial++}'), trackId: '42'));
    _queue.add((entry: LoadRef(session, '${_nextEntrySerial++}'), trackId: '43'));
    _queue.add((entry: LoadRef(session, '${_nextEntrySerial++}'), trackId: '42'));
    _selected = _queue.first.entry;
    _activeLoad = LoadRef(session, '${_nextLoadSerial++}');
    _playingTrackId = '42';
  }

  final String session;
  int _generation = 0;
  int _seq = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;
  int _nextSeekSerial = 1;
  int _savedRevision = 1;
  int _nextPlaylistId = 1;

  final List<({LoadRef entry, String trackId})> _queue = <({LoadRef entry, String trackId})>[];
  LoadRef? _selected;
  LoadRef? _activeLoad;
  String? _playingTrackId;
  int _positionMs = 0;
  bool _shuffle = false;
  String _repeat = 'off';

  final List<String> _savedTracks = <String>[];
  final Set<String> _favorites = <String>{};

  final Map<
    String,
    ({String id, String name, int revision, List<({LoadRef entry, String trackId})> rows})
  >
  _playlists =
      <
        String,
        ({String id, String name, int revision, List<({LoadRef entry, String trackId})> rows})
      >{};

  String _language = 'en';
  String _theme = 'system';
  String _region = 'world';
  final Set<String> _disabledProviders = <String>{};

  Future<List<String>> exchange(String raw) async {
    final cmd = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = cmd['id'] as String;
    final op = cmd['op'] as String;
    final args = (cmd['args'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};

    switch (op) {
      case 'hello':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
          }),
        ];
      case 'attach':
        _generation++;
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'client': <String, Object?>{'session': session, 'generation': '$_generation'},
              'active': _activeLoad == null
                  ? null
                  : <String, Object?>{
                      'load': <String, Object?>{
                        'session': _activeLoad!.session,
                        'serial': _activeLoad!.serial,
                      },
                      'position_ms': '$_positionMs',
                    },
              'playing': _playingTrackId == null
                  ? null
                  : <String, Object?>{'kind': 'track', 'id': _playingTrackId},
              'favorite': _playingTrackId != null && _favorites.contains(_playingTrackId),
            },
          }),
        ];
      case 'favorite.set':
        final item = (args['item'] as Map).cast<String, Object?>();
        final kind = item['kind'] as String;
        final itemId = item['id'] as String;
        final value = args['value'] as bool;
        final changed = value ? _favorites.add(itemId) : _favorites.remove(itemId);
        if (!changed) return _noop(id);
        _seq++;
        final change = <String, Object?>{
          'kind': 'favorite',
          'item': <String, Object?>{'kind': kind, 'id': itemId},
        };
        return _appliedWithEvent(id, change);
      case 'save.set':
        final item = (args['item'] as Map).cast<String, Object?>();
        final kind = item['kind'] as String;
        final itemId = item['id'] as String;
        final value = args['value'] as bool;
        final already = _savedTracks.contains(itemId);
        if (value == already) return _noop(id);
        if (value) {
          _savedTracks.add(itemId);
        } else {
          _savedTracks.remove(itemId);
        }
        _savedRevision++;
        _seq++;
        final change = <String, Object?>{
          'kind': value ? 'saved' : 'unsaved',
          'item': <String, Object?>{'kind': kind, 'id': itemId},
        };
        return _appliedWithEvent(id, change);
      case 'playback.play':
        final entryMap = (args['entry'] as Map?)?.cast<String, Object?>();
        final target = entryMap != null
            ? LoadRef(entryMap['session'] as String, entryMap['serial'] as String)
            : _selected;
        final idx = _queue.indexWhere((r) => r.entry == target);
        if (idx < 0) return _refused(id, 'stale_load');
        _selected = _queue[idx].entry;
        _playingTrackId = _queue[idx].trackId;
        _activeLoad = LoadRef(session, '${_nextLoadSerial++}');
        _positionMs = 0;
        _seq++;
        return _appliedWithEvent(id, _playbackChange());
      case 'playback.pause':
        final loadMap = (args['load'] as Map).cast<String, Object?>();
        final req = LoadRef(loadMap['session'] as String, loadMap['serial'] as String);
        if (_activeLoad != req) return _refused(id, 'stale_load');
        _activeLoad = null;
        _playingTrackId = null;
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playback',
          'playing': null,
          'active': null,
        });
      case 'playback.next':
      case 'playback.previous':
        final loadMap = (args['load'] as Map).cast<String, Object?>();
        final req = LoadRef(loadMap['session'] as String, loadMap['serial'] as String);
        if (_activeLoad != req) return _refused(id, 'stale_load');
        final curIdx = _queue.indexWhere((r) => r.entry == _selected);
        if (curIdx < 0) return _noop(id);
        var nextIdx = op == 'playback.next' ? curIdx + 1 : curIdx - 1;
        if (nextIdx < 0 || nextIdx >= _queue.length) {
          if (_repeat == 'all' && _queue.isNotEmpty) {
            nextIdx = (nextIdx + _queue.length) % _queue.length;
          } else {
            return _noop(id);
          }
        }
        _selected = _queue[nextIdx].entry;
        _playingTrackId = _queue[nextIdx].trackId;
        _activeLoad = LoadRef(session, '${_nextLoadSerial++}');
        _positionMs = 0;
        _seq++;
        return _appliedWithEvent(id, _playbackChange());
      case 'seek':
        final loadMap = (args['load'] as Map).cast<String, Object?>();
        final req = LoadRef(loadMap['session'] as String, loadMap['serial'] as String);
        if (_activeLoad != req) return _refused(id, 'stale_load');
        final targetMs = args['target_ms'] as String;
        _positionMs = int.parse(targetMs);
        final seekSerial = '${_nextSeekSerial++}';
        _seq++;
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'load': <String, Object?>{'session': req.session, 'serial': req.serial},
              'target_ms': targetMs,
              'serial': seekSerial,
            },
          }),
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'event',
            'session': session,
            'seq': '$_seq',
            'change': <String, Object?>{
              'kind': 'position',
              'load': <String, Object?>{'session': req.session, 'serial': req.serial},
              'seek_serial': seekSerial,
            },
          }),
        ];
      case 'queue.list':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'entries': [
                for (final row in _queue)
                  <String, Object?>{
                    'entry': <String, Object?>{
                      'session': row.entry.session,
                      'serial': row.entry.serial,
                    },
                    'track_id': row.trackId,
                  },
              ],
              'selected': _selected == null
                  ? null
                  : <String, Object?>{'session': _selected!.session, 'serial': _selected!.serial},
              'active': _activeLoad == null
                  ? null
                  : <String, Object?>{
                      'load': <String, Object?>{
                        'session': _activeLoad!.session,
                        'serial': _activeLoad!.serial,
                      },
                      'position_ms': '$_positionMs',
                    },
            },
          }),
        ];
      case 'queue.enqueue':
        final trackId = args['track_id'] as String;
        final entry = LoadRef(session, '${_nextEntrySerial++}');
        _queue.add((entry: entry, trackId: trackId));
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'enqueued',
          'entry': <String, Object?>{'session': entry.session, 'serial': entry.serial},
          'track_id': trackId,
          'queue_len': '${_queue.length}',
        });
      case 'queue.remove':
        final entryMap = (args['entry'] as Map).cast<String, Object?>();
        final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
        final idx = _queue.indexWhere((r) => r.entry == target);
        if (idx < 0) return _refused(id, 'stale_load');
        _queue.removeAt(idx);
        if (_selected == target) {
          _selected = _queue.isNotEmpty ? _queue.first.entry : null;
        }
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'removed',
          'entry': <String, Object?>{'session': target.session, 'serial': target.serial},
          'queue_len': '${_queue.length}',
        });
      case 'queue.move':
        final entryMap = (args['entry'] as Map).cast<String, Object?>();
        final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
        final fromIdx = _queue.indexWhere((r) => r.entry == target);
        if (fromIdx < 0) return _refused(id, 'stale_load');
        final item = _queue.removeAt(fromIdx);
        final beforeMap = (args['before'] as Map?)?.cast<String, Object?>();
        if (beforeMap == null) {
          _queue.add(item);
        } else {
          final beforeRef = LoadRef(beforeMap['session'] as String, beforeMap['serial'] as String);
          final toIdx = _queue.indexWhere((r) => r.entry == beforeRef);
          if (toIdx < 0) {
            _queue.insert(fromIdx, item);
            return _refused(id, 'stale_load');
          }
          _queue.insert(toIdx, item);
        }
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'queue_moved',
          'entry': <String, Object?>{'session': target.session, 'serial': target.serial},
          'before': beforeMap,
        });
      case 'queue.mode':
        final nextShuffle = args['shuffle'] as bool? ?? _shuffle;
        final nextRepeat = args['repeat'] as String? ?? _repeat;
        if (nextShuffle == _shuffle && nextRepeat == _repeat) return _noop(id);
        _shuffle = nextShuffle;
        _repeat = nextRepeat;
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'queue_mode',
          'shuffle': _shuffle,
          'repeat': _repeat,
        });
      case 'library.saved_page':
        final reqRev = args['revision'] as String?;
        if (reqRev != null && reqRev != '$_savedRevision') {
          return _refused(id, 'stale_revision');
        }
        final start = int.parse(args['start'] as String);
        final limit = int.parse(args['limit'] as String);
        final clampedStart = start.clamp(0, _savedTracks.length);
        final end = (clampedStart + limit).clamp(clampedStart, _savedTracks.length);
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'revision': '$_savedRevision',
              'total': '${_savedTracks.length}',
              'has_more': end < _savedTracks.length,
              'rows': [
                for (var i = clampedStart; i < end; i++)
                  <String, Object?>{
                    'item': <String, Object?>{'kind': 'track', 'id': _savedTracks[i]},
                    'favorite': _favorites.contains(_savedTracks[i]),
                  },
              ],
            },
          }),
        ];
      case 'playlist.list':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'playlists': [
                for (final p in _playlists.values)
                  <String, Object?>{
                    'id': p.id,
                    'name': p.name,
                    'revision': '${p.revision}',
                    'count': '${p.rows.length}',
                  },
              ],
            },
          }),
        ];
      case 'playlist.page':
        final plId = args['playlist'] as String;
        final rev = args['revision'] as String;
        final pl = _playlists[plId];
        if (pl == null) return _refused(id, 'missing_playlist');
        if ('${pl.revision}' != rev) return _refused(id, 'stale_revision');
        final start = int.parse(args['start'] as String);
        final limit = int.parse(args['limit'] as String);
        final clampedStart = start.clamp(0, pl.rows.length);
        final end = (clampedStart + limit).clamp(clampedStart, pl.rows.length);
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'rows': [
                for (var i = clampedStart; i < end; i++)
                  <String, Object?>{
                    'entry': <String, Object?>{
                      'session': pl.rows[i].entry.session,
                      'serial': pl.rows[i].entry.serial,
                    },
                    'track_id': pl.rows[i].trackId,
                  },
              ],
              'total': '${pl.rows.length}',
              'has_more': end < pl.rows.length,
            },
          }),
        ];
      case 'playlist.create':
        final name = (args['name'] as String).trim();
        if (name.isEmpty) return _refused(id, 'invalid_name');
        final plId = '${_nextPlaylistId++}';
        _playlists[plId] = (
          id: plId,
          name: name,
          revision: 1,
          rows: <({LoadRef entry, String trackId})>[],
        );
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playlist_created',
          'playlist': plId,
          'name': name,
          'revision': '1',
        });
      case 'playlist.rename':
        final plId = args['playlist'] as String;
        final rev = args['revision'] as String;
        final name = (args['name'] as String).trim();
        if (name.isEmpty) return _refused(id, 'invalid_name');
        final pl = _playlists[plId];
        if (pl == null) return _refused(id, 'missing_playlist');
        if ('${pl.revision}' != rev) return _refused(id, 'stale_revision');
        if (pl.name == name) return _noop(id);
        final nextRev = pl.revision + 1;
        _playlists[plId] = (id: pl.id, name: name, revision: nextRev, rows: pl.rows);
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playlist_renamed',
          'playlist': plId,
          'name': name,
          'revision': '$nextRev',
        });
      case 'playlist.add':
        final plId = args['playlist'] as String;
        final rev = args['revision'] as String;
        final trackId = args['track_id'] as String;
        final pl = _playlists[plId];
        if (pl == null) return _refused(id, 'missing_playlist');
        if ('${pl.revision}' != rev) return _refused(id, 'stale_revision');
        final entry = LoadRef(session, '${_nextEntrySerial++}');
        pl.rows.add((entry: entry, trackId: trackId));
        final nextRev = pl.revision + 1;
        _playlists[plId] = (id: pl.id, name: pl.name, revision: nextRev, rows: pl.rows);
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playlist_added',
          'playlist': plId,
          'entry': <String, Object?>{'session': entry.session, 'serial': entry.serial},
          'track_id': trackId,
          'revision': '$nextRev',
        });
      case 'playlist.remove':
        final plId = args['playlist'] as String;
        final rev = args['revision'] as String;
        final entryMap = (args['entry'] as Map).cast<String, Object?>();
        final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
        final pl = _playlists[plId];
        if (pl == null) return _refused(id, 'missing_playlist');
        if ('${pl.revision}' != rev) return _refused(id, 'stale_revision');
        final idx = pl.rows.indexWhere((r) => r.entry == target);
        if (idx < 0) return _refused(id, 'stale_load');
        pl.rows.removeAt(idx);
        final nextRev = pl.revision + 1;
        _playlists[plId] = (id: pl.id, name: pl.name, revision: nextRev, rows: pl.rows);
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playlist_removed',
          'playlist': plId,
          'entry': <String, Object?>{'session': target.session, 'serial': target.serial},
          'revision': '$nextRev',
        });
      case 'playlist.move':
        final plId = args['playlist'] as String;
        final rev = args['revision'] as String;
        final entryMap = (args['entry'] as Map).cast<String, Object?>();
        final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
        final pl = _playlists[plId];
        if (pl == null) return _refused(id, 'missing_playlist');
        if ('${pl.revision}' != rev) return _refused(id, 'stale_revision');
        final fromIdx = pl.rows.indexWhere((r) => r.entry == target);
        if (fromIdx < 0) return _refused(id, 'stale_load');
        final moving = pl.rows.removeAt(fromIdx);
        final beforeMap = (args['before'] as Map?)?.cast<String, Object?>();
        if (beforeMap == null) {
          pl.rows.add(moving);
        } else {
          final beforeRef = LoadRef(beforeMap['session'] as String, beforeMap['serial'] as String);
          final toIdx = pl.rows.indexWhere((r) => r.entry == beforeRef);
          if (toIdx < 0) {
            pl.rows.insert(fromIdx, moving);
            return _refused(id, 'stale_load');
          }
          pl.rows.insert(toIdx, moving);
        }
        final nextRev = pl.revision + 1;
        _playlists[plId] = (id: pl.id, name: pl.name, revision: nextRev, rows: pl.rows);
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{
          'kind': 'playlist_moved',
          'playlist': plId,
          'entry': <String, Object?>{'session': target.session, 'serial': target.serial},
          'before': beforeMap,
          'revision': '$nextRev',
        });
      case 'settings.get':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': _settingsValue(),
          }),
        ];
      case 'settings.set':
        final nextLang = args['language'] as String? ?? _language;
        final nextTheme = args['theme'] as String? ?? _theme;
        final nextRegion = args['region'] as String? ?? _region;
        final provId = args['provider_id'] as String?;
        final disabled = args['disabled'] as bool?;
        final prevDisabled = Set<String>.of(_disabledProviders);
        if (provId != null && disabled != null) {
          if (disabled) {
            _disabledProviders.add(provId);
          } else {
            _disabledProviders.remove(provId);
          }
        }
        final changed =
            nextLang != _language ||
            nextTheme != _theme ||
            nextRegion != _region ||
            prevDisabled.length != _disabledProviders.length ||
            !prevDisabled.containsAll(_disabledProviders);
        if (!changed) return _noop(id);
        _language = nextLang;
        _theme = nextTheme;
        _region = nextRegion;
        _seq++;
        return _appliedWithEvent(id, <String, Object?>{'kind': 'settings', ..._settingsValue()});
      default:
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'error',
            'id': id,
            'session': session,
            'error': 'unknown_op',
          }),
        ];
    }
  }

  Map<String, Object?> _playbackChange() => <String, Object?>{
    'kind': 'playback',
    'playing': _playingTrackId == null
        ? null
        : <String, Object?>{'kind': 'track', 'id': _playingTrackId},
    'active': _activeLoad == null
        ? null
        : <String, Object?>{
            'load': <String, Object?>{
              'session': _activeLoad!.session,
              'serial': _activeLoad!.serial,
            },
            'position_ms': '$_positionMs',
          },
  };

  Map<String, Object?> _settingsValue() {
    final sorted = _disabledProviders.toList()..sort();
    return <String, Object?>{
      'language': _language,
      'theme': _theme,
      'region': _region,
      'disabled_providers': sorted,
    };
  }

  List<String> _noop(String id) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'result',
      'id': id,
      'session': session,
      'status': 'applied',
      'change': null,
    }),
  ];

  List<String> _refused(String id, String refusal) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'result',
      'id': id,
      'session': session,
      'status': 'refused',
      'refusal': refusal,
    }),
  ];

  List<String> _appliedWithEvent(String id, Map<String, Object?> change) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'result',
      'id': id,
      'session': session,
      'status': 'applied',
      'change': change,
    }),
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'event',
      'session': session,
      'seq': '$_seq',
      'change': change,
    }),
  ];
}

// -----------------------------------------------------------------------------
// Fake ProviderHost & AudioBridge for deterministic unit/widget tests
// -----------------------------------------------------------------------------

final class _FakeProviderAdapter implements BloodProviderAdapter {
  int nativeHandleValue = 0;

  @override
  int get nativeHandle => nativeHandleValue;

  @override
  String? get libraryPath => null;

  @override
  ProviderCatalogHomeResult? catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) => null;

  @override
  ProviderCatalogAlbumResult? catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogArtistResult? catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogPlaylistResult? catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  }) => null;

  // --- wire-1.2 explore test controls (default: pre-1.2 dylib behavior) ---
  ProviderHostException? catalogExploreError;
  ProviderHostException? catalogMoodsGenresError;
  ProviderHostException? catalogCategoryError;
  ProviderCatalogExploreResult catalogExploreResult = const ProviderCatalogExploreResult(
    pluginId: ProviderHost.ytmPluginId,
    shelves: [],
  );
  ProviderCatalogMoodsGenresResult catalogMoodsGenresResult =
      const ProviderCatalogMoodsGenresResult(pluginId: ProviderHost.ytmPluginId, shelves: []);
  ProviderCatalogCategoryResult? catalogCategoryResult;
  final List<String> recordedCategoryParams = <String>[];

  @override
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) {
    if (catalogExploreError case final error?) throw error;
    return catalogExploreResult;
  }

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) {
    if (catalogMoodsGenresError case final error?) throw error;
    return catalogMoodsGenresResult;
  }

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) {
    recordedCategoryParams.add(params);
    if (catalogCategoryError case final error?) throw error;
    return catalogCategoryResult ??
        const ProviderCatalogCategoryResult(
          pluginId: ProviderHost.ytmPluginId,
          title: '',
          shelves: [],
        );
  }

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  bool ytmActive = false;
  bool lrclibActive = false;
  bool rejectNonTrackSearch = false;
  List<ProviderSearchItem>? searchItemsOverride;
  final List<String?> recordedSearchKinds = <String?>[];
  bool lyricsOffline = false;
  bool lyricsInstrumental = false;
  bool closed = false;

  @override
  ProviderStatus status() => ProviderStatus(
    liveMode: false,
    plugins: <ProviderPluginStatus>[
      ProviderPluginStatus(
        id: ProviderHost.ytmPluginId,
        name: 'YouTube Music',
        version: '1.0.0',
        installed: true,
        active: ytmActive,
        capabilities: const <String>['search', 'stream'],
        cooldownMs: 0,
      ),
      ProviderPluginStatus(
        id: ProviderHost.lrclibPluginId,
        name: 'LRCLIB',
        version: '1.0.0',
        installed: true,
        active: lrclibActive,
        capabilities: const <String>['lyrics'],
        cooldownMs: 0,
      ),
    ],
  );

  @override
  void activate(String pluginId) {
    if (pluginId == ProviderHost.ytmPluginId) ytmActive = true;
    if (pluginId == ProviderHost.lrclibPluginId) lrclibActive = true;
  }

  @override
  void reactivate(String pluginId) => activate(pluginId);

  @override
  void deactivate(String pluginId) {
    if (pluginId == ProviderHost.ytmPluginId) ytmActive = false;
    if (pluginId == ProviderHost.lrclibPluginId) lrclibActive = false;
  }

  @override
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) {
    if (!ytmActive) {
      throw const ProviderHostException(ProviderHostException.notActive, 'search');
    }
    recordedSearchKinds.add(kind);
    if (rejectNonTrackSearch && kind != null && kind != 'tracks') {
      throw const ProviderHostException(ProviderHostException.unsupported, 'search');
    }
    return ProviderSearchResult(
      query: query,
      pluginId: pluginId,
      items:
          searchItemsOverride ??
          const <ProviderSearchItem>[
            ProviderSearchItem(
              providerId: 'BSTsnWoslP4',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'track',
              title: 'Bohemian Rhapsody',
              artists: <String>['Queen'],
              album: 'A Night At The Opera',
              durationMs: 354000,
            ),
          ],
    );
  }

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) {
    if (!ytmActive) {
      throw const ProviderHostException(ProviderHostException.notActive, 'resolve');
    }
    return ProviderStreamResult(
      id: id,
      pluginId: pluginId,
      streamCount: 1,
      mimeType: 'audio/mp4',
      bitrateKbps: 128,
    );
  }

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) {
    if (!lrclibActive) {
      throw const ProviderHostException(ProviderHostException.notActive, 'lyrics');
    }
    if (lyricsOffline) {
      throw const ProviderHostException(ProviderHostException.offline, 'lyrics');
    }
    if (lyricsInstrumental) {
      return ProviderLyricsResult(
        providerId: '999',
        trackName: title,
        artistName: artist,
        instrumental: true,
      );
    }
    return ProviderLyricsResult(
      providerId: '19080',
      trackName: title,
      artistName: artist,
      albumName: album,
      durationMs: durationMs,
      instrumental: false,
      plainLyrics: 'Is this the real life?\nIs this just fantasy?',
      syncedLyrics: '[00:00.50] Is this the real life?\n[00:04.20] Is this just fantasy?',
    );
  }

  // --- lyricsSearch test controls ---
  ProviderHostException? lyricsSearchError;
  List<ProviderLyricsSearchCandidate> lyricsSearchCandidates = const [];
  final List<String> recordedLyricsSearchQueries = <String>[];

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) {
    recordedLyricsSearchQueries.add(lyricQuery);
    if (lyricsSearchError != null) throw lyricsSearchError!;
    if (!ytmActive && pluginId == ProviderHost.ytmPluginId) {
      throw const ProviderHostException(ProviderHostException.notActive, 'lyricsSearch');
    }
    if (!lrclibActive && pluginId == ProviderHost.lrclibPluginId) {
      throw const ProviderHostException(ProviderHostException.notActive, 'lyricsSearch');
    }
    return ProviderLyricsSearchResult(
      query: lyricQuery,
      pluginId: pluginId,
      candidates: lyricsSearchCandidates,
    );
  }

  @override
  bool close() {
    closed = true;
    return true;
  }
}

final class _RecordingAudioBridge implements BloodAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast();
  final List<String> calls = <String>[];
  int lastPositionMs = 0;
  String? lastPluginId;
  String? lastProviderId;
  int? lastProviderHandle;
  String? lastArtworkAsset;

  /// When set, [play] returns this status instead of null (simulates a native
  /// engine response, including engine errors).
  BloodAudioStatus? nextPlayStatus;

  void emitRemote(BloodAudioRemoteCommand cmd) => _remote.add(cmd);

  @override
  Stream<BloodAudioRemoteCommand> get remoteCommands => _remote.stream;

  @override
  void startListening() => calls.add('listen');

  @override
  Future<BloodAudioStatus?> play({
    String? title,
    String? artist,
    int? durationMs,
    int? positionMs,
    String? pluginId,
    String? providerId,
    int? providerHandle,
    String? artworkAsset,
  }) async {
    calls.add('play:$title');
    lastPluginId = pluginId;
    lastProviderId = providerId;
    lastProviderHandle = providerHandle;
    lastArtworkAsset = artworkAsset;
    if (positionMs != null) lastPositionMs = positionMs;
    return nextPlayStatus;
  }

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async {
    calls.add('pause');
    if (positionMs != null) lastPositionMs = positionMs;
    return null;
  }

  @override
  Future<int?> seek(int positionMs) async {
    calls.add('seek:$positionMs');
    lastPositionMs = positionMs;
    return positionMs;
  }

  @override
  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  }) async {
    calls.add('updateTrack:$title');
    lastPositionMs = positionMs;
  }

  @override
  Future<BloodAudioStatus?> duck(double gain) async {
    calls.add('duck:$gain');
    return null;
  }

  @override
  Future<BloodAudioStatus?> status() async => null;

  @override
  Future<BloodAudioStatus?> stop() async {
    calls.add('stop');
    return null;
  }

  @override
  Future<void> dispose() => _remote.close();
}

/// EventChannel subclass feeding a controlled stream into [BloodAudioBridge]
/// so native event parsing (including `error` forwarding) can be unit-tested.
final class _FakeEventChannel extends EventChannel {
  _FakeEventChannel(this.controller) : super('fake_blood_audio_events');

  final StreamController<Object?> controller;

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic arguments]) => controller.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native audio shares the provider artwork cache with the UI', () async {
    final audio = BloodAudioBridge();
    final server = _FakeBloodServer(session: '101');
    final host = BloodCoreHost(
      seedCatalog: bloodFixtureCatalog,
      transport: CallbackBloodTransport(server.exchange),
      sessionId: 101,
      providers: _FakeProviderAdapter(),
      audioBridge: audio,
      positionTickInterval: null,
    );
    addTearDown(host.dispose);
    expect(host.artworkStore, isNotNull);
    expect(audio.artworkStore, same(host.artworkStore));
  });

  group('BloodCoreHost unit suite', () {
    late _FakeBloodServer server;
    late _FakeProviderAdapter providers;
    late _RecordingAudioBridge audio;
    late BloodCoreHost host;

    setUp(() async {
      server = _FakeBloodServer(session: '101');
      providers = _FakeProviderAdapter();
      audio = _RecordingAudioBridge();
      host = BloodCoreHost(
        seedCatalog: bloodFixtureCatalog,
        transport: CallbackBloodTransport(server.exchange),
        sessionId: 101,
        providers: providers,
        audioBridge: audio,
        positionTickInterval: null,
      );
      await host.start();
    });

    tearDown(() async {
      await host.dispose();
    });

    test('startup publishes Connection, Player, QueueChanged, Position and syncs audio', () async {
      final replayed = <PlaybackEvent>[];
      final sub = host.events.listen(replayed.add);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(replayed.whereType<Connection>().single.ready, isTrue);
      final player = replayed.whereType<Player>().single;
      expect(player.selected, isTrue);
      expect(player.playing, isTrue);
      expect(player.track?.id, '42');
      expect(player.track?.title, 'Midnight Transit');
      expect(replayed.whereType<QueueChanged>(), isNotEmpty);
      expect(replayed.whereType<Position>().single.positionMs, 0);
      expect(audio.calls, contains('play:Midnight Transit'));
    });

    test('play, pause, seek, favorite, and OS remote commands synchronize cleanly', () async {
      final events = <PlaybackEvent>[];
      final sub = host.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      // Seek to 45s.
      expect(
        await host.playbackApi.send(
          PlaybackCommand(
            action: PlaybackAction.seek,
            mediaId: '42',
            playing: true,
            liked: false,
            positionMs: 45000,
          ),
        ),
        isNull,
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<Position>().last.positionMs, 45000);
      expect(audio.lastPositionMs, 45000);

      // Favorite preserves active load and progress.
      final loadBeforeFav = events.whereType<Player>().last.loadId;
      expect(
        await host.playbackApi.send(
          PlaybackCommand(
            action: PlaybackAction.favorite,
            mediaId: '42',
            playing: true,
            liked: false,
          ),
        ),
        isNull,
      );
      await Future<void>.delayed(Duration.zero);
      final afterFav = events.whereType<Player>().last;
      expect(afterFav.track?.liked, isTrue);
      expect(afterFav.loadId, loadBeforeFav);

      // Pause preserves selected track and paused position.
      expect(
        await host.playbackApi.send(
          PlaybackCommand(action: PlaybackAction.toggle, mediaId: '42', playing: true, liked: true),
        ),
        isNull,
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<Player>().last.playing, isFalse);
      expect(events.whereType<Player>().last.selected, isTrue);

      // Resume via OS remote play command restores 45s position.
      audio.emitRemote(const BloodAudioRemoteCommand(action: BloodAudioRemoteAction.play));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.whereType<Player>().last.playing, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<Position>().last.positionMs, 45000);

      // OS remote skip_next advances to track 43.
      audio.emitRemote(const BloodAudioRemoteCommand(action: BloodAudioRemoteAction.skipNext));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.whereType<Player>().last.track?.id, '43');

      await sub.cancel();
    });

    test(
      'queue snapshot preserves duplicate occurrences and supports next/prev/move/mode/enqueue',
      () async {
        final snap0 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap0, isNotNull);
        expect(snap0!.entries.map((e) => e.track.id).toList(), <String>['42', '43', '42']);
        // Duplicate track 42 entries must have distinct canonical entry IDs.
        expect(snap0.entries[0].entryId, isNot(equals(snap0.entries[2].entryId)));
        expect(snap0.currentIndex, 0);
        expect(snap0.currentEntryId, snap0.entries[0].entryId);

        // Next -> 43 -> Next -> second 42 occurrence -> Previous -> 43.
        expect(await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.next)), isNull);
        final snap1 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap1!.currentIndex, 1);
        expect(snap1.entries[snap1.currentIndex!].track.id, '43');

        expect(await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.next)), isNull);
        final snap2 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap2!.currentIndex, 2);
        expect(snap2.currentEntryId, snap0.entries[2].entryId);

        expect(
          await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.previous)),
          isNull,
        );
        final snap3 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap3!.currentIndex, 1);

        // Enqueue track 44 and move it to index 0.
        await host.enqueueTrack('44');
        final snap4 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap4!.entries.map((e) => e.track.id).toList(), <String>['42', '43', '42', '44']);
        final entry44 = snap4.entries.last.entryId;

        expect(
          await host.playbackApi.sendQueue(
            QueueCommand(
              action: QueueAction.moveEntry,
              queueVersion: snap4.version,
              entryId: entry44,
              toIndex: 0,
            ),
          ),
          isNull,
        );
        final snap5 = await host.playbackApi.queueSnapshot(
          host.queueRevision,
          host.libraryRevision,
        );
        expect(snap5!.entries.map((e) => e.track.id).toList(), <String>['44', '42', '43', '42']);

        // Shuffle & repeat mode toggles.
        final events = <PlaybackEvent>[];
        final sub = host.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        expect(
          await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.toggleShuffle)),
          isNull,
        );
        await Future<void>.delayed(Duration.zero);
        expect(events.whereType<Player>().last.shuffle, isTrue);
        expect(
          await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.cycleRepeat)),
          isNull,
        );
        await Future<void>.delayed(Duration.zero);
        expect(events.whereType<Player>().last.repeatMode, PlaybackRepeatMode.all);
        expect(
          await host.playbackApi.sendQueue(QueueCommand(action: QueueAction.cycleRepeat)),
          isNull,
        );
        await Future<void>.delayed(Duration.zero);
        expect(events.whereType<Player>().last.repeatMode, PlaybackRepeatMode.one);
        await sub.cancel();
      },
    );

    test(
      'revision-guarded playlists support create, rename, append, move, remove, and page',
      () async {
        // Create playlist.
        final created = await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(action: PlaylistAction.create, title: 'Late Night'),
        );
        expect(created, isNotNull);
        expect(created!.stale, isFalse);
        expect(created.problem, isNull);
        final playlistId = created.id!;

        var dir = await host.playbackApi.playlists(host.libraryRevision, 0, 50);
        expect(dir!.items.single.title, 'Late Night');
        final rev1 = dir.items.single.version;

        // Rename with current revision succeeds; stale revision is refused with stale=true.
        final renamed = await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.rename,
            id: playlistId,
            version: rev1,
            title: 'Night Drive',
          ),
        );
        expect(renamed!.stale, isFalse);

        final staleEdit = await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.rename,
            id: playlistId,
            version: rev1, // stale!
            title: 'Should Fail',
          ),
        );
        expect(staleEdit!.stale, isTrue);

        // Append two tracks (42, 43), move index 1 -> 0, then remove index 1.
        dir = await host.playbackApi.playlists(host.libraryRevision, 0, 50);
        var version = dir!.items.single.version;
        await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.append,
            id: playlistId,
            version: version,
            trackId: '42',
          ),
        );
        dir = await host.playbackApi.playlists(host.libraryRevision, 0, 50);
        version = dir!.items.single.version;
        await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.append,
            id: playlistId,
            version: version,
            trackId: '43',
          ),
        );

        var page = await host.playbackApi.playlistPage(host.libraryRevision, playlistId, 0, 50);
        expect(page!.playlist?.title, 'Night Drive');
        expect(page.tracks.map((t) => t.id).toList(), <String>['42', '43']);

        version = page.playlist!.version;
        await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.move,
            id: playlistId,
            version: version,
            position: 1,
            target: 0,
          ),
        );
        page = await host.playbackApi.playlistPage(host.libraryRevision, playlistId, 0, 50);
        expect(page!.tracks.map((t) => t.id).toList(), <String>['43', '42']);

        version = page.playlist!.version;
        await host.playbackApi.editPlaylist(
          host.libraryRevision,
          PlaylistEdit(
            action: PlaylistAction.remove,
            id: playlistId,
            version: version,
            position: 1,
          ),
        );
        page = await host.playbackApi.playlistPage(host.libraryRevision, playlistId, 0, 50);
        expect(page!.tracks.map((t) => t.id).toList(), <String>['43']);
      },
    );

    test('settings read and write map AppThemeMode and AppLanguageMode via Blood API v1', () async {
      final initial = await host.playbackApi.appSettings();
      expect(initial!.problem, isNull);
      expect(initial.settings!.theme, AppThemeMode.system);
      expect(initial.settings!.language, AppLanguageMode.en);

      final updated = await host.playbackApi.updateAppSettings(
        AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
      );
      expect(updated!.problem, isNull);
      expect(updated.settings!.theme, AppThemeMode.graphite);
      expect(updated.settings!.language, AppLanguageMode.fr);

      final reread = await host.playbackApi.appSettings();
      expect(reread!.settings!.theme, AppThemeMode.graphite);
      expect(reread.settings!.language, AppLanguageMode.fr);
    });

    test('search, save hit, lyrics fetch, and plugin enable/disable work end-to-end', () async {
      // Local search matches seed metadata.
      final local = await host.searchBackend.searchLocal(
        'Midnight',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(local.localHits.map((h) => h.id), contains('42'));

      // Unified search queries YTM + LRCLIB and never exposes raw URLs.
      final unified = await host.searchBackend.searchUnified(
        'Bohemian Rhapsody',
        SearchUniverse.music,
        SearchKind.all,
        true,
      );
      expect(unified.remoteHits, hasLength(1));
      final hit = unified.remoteHits.single;
      expect(hit.title, 'Bohemian Rhapsody');
      expect(hit.pluginId, ProviderHost.ytmPluginId);
      expect(hit.artworkAsset, isNull);
      expect(unified.lyricMatches, hasLength(1));

      // Save hit persists via Blood save.set and appears in musicPage.
      final saved = await host.searchBackend.saveSearchHit(hit);
      expect(saved.problem, isNull);
      expect(saved.savedId, isNotNull);
      final page = await host.playbackApi.musicPage(host.libraryRevision, 0, 50);
      expect(page!.tracks.map((t) => t.id), contains(saved.savedId));

      // Lyrics fetch returns synced + plain text, instrumental, offline, and unavailable.
      final lyrics = await host.playbackApi.fetchLyrics(saved.savedId!);
      expect(lyrics!.status, LyricsStatus.text);
      expect(lyrics.synced, contains('[00:00.50]'));
      expect(lyrics.plain, contains('Is this the real life?'));

      providers.lyricsInstrumental = true;
      expect(
        (await host.playbackApi.fetchLyrics(saved.savedId!))!.status,
        LyricsStatus.instrumental,
      );
      providers.lyricsInstrumental = false;
      providers.lyricsOffline = true;
      expect((await host.playbackApi.fetchLyrics(saved.savedId!))!.status, LyricsStatus.offline);
      providers.lyricsOffline = false;

      // PluginsController disables LRCLIB and persists opt-out in Blood settings.
      final plugins = host.createPluginsController();
      await plugins.load();
      expect(plugins.plugins.length, 2);
      expect(plugins.plugins.every((p) => p.enabled && p.active), isTrue);

      await plugins.setPluginEnabled(ProviderHost.lrclibPluginId, false);
      final lrclib = plugins.plugins.firstWhere((p) => p.id == ProviderHost.lrclibPluginId);
      expect(lrclib.enabled, isFalse);
      expect(lrclib.active, isFalse);
      expect(
        (await host.playbackApi.fetchLyrics(saved.savedId!))!.status,
        LyricsStatus.unavailable,
      );

      await plugins.setPluginEnabled(ProviderHost.lrclibPluginId, true);
      expect((await host.playbackApi.fetchLyrics(saved.savedId!))!.status, LyricsStatus.text);
      plugins.dispose();
    });

    test('BloodAudioBridge invokes org.vehicoule/blood_audio method channel cleanly', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel(bloodAudioMethodChannelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          calls.add(call);
          return <String, Object?>{
            'playing': call.method == 'play',
            'sessionActive': call.method != 'stop',
            'playbackState': call.method == 'play' ? 3 : 2,
            'playState': call.method == 'play' ? 3 : 2,
            'framesWritten': 1024,
            'positionMs': 1234,
            'durationMs': 214000,
            'gain': 0.5,
            'title': 'Midnight Transit',
            'artist': 'Nocturne Ensemble',
            'nowPlayingTitle': 'Midnight Transit',
            'mode': 'tone',
          };
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      });

      final bridge = BloodAudioBridge(methodChannel: channel);
      final played = await bridge.play(
        title: 'Midnight Transit',
        artist: 'Nocturne Ensemble',
        durationMs: 214000,
        positionMs: 0,
      );
      expect(played?.playing, isTrue);
      expect(await bridge.seek(1234), 1234);
      expect((await bridge.duck(0.5))?.gain, 0.5);
      await bridge.pause(positionMs: 1234);
      await bridge.stop();
      await bridge.dispose();

      expect(calls.map((c) => c.method).toList(), <String>[
        'play',
        'seek',
        'duck',
        'pause',
        'stop',
      ]);
    });

    // --- Playback error propagation + provider identity on resume ---

    test(
      'resume via toggle passes pluginId/providerId/providerHandle to the audio bridge',
      () async {
        providers.nativeHandleValue = 4242;
        // Pause the currently-playing seed track.
        expect(
          await host.playbackApi.send(
            PlaybackCommand(
              action: PlaybackAction.toggle,
              mediaId: '42',
              playing: true,
              liked: false,
            ),
          ),
          isNull,
        );
        // Register provider identity for the track, then resume playback.
        host.registerTrackMeta(
          const BloodTrackMeta(
            id: '42',
            title: 'Midnight Transit',
            artist: 'Nocturne Ensemble',
            album: 'City Signals',
            albumId: 'album:city-signals',
            artistId: 'artist:nocturne-ensemble',
            durationMs: 214000,
            pluginId: 'ytm',
            providerId: 'watch?v=abc123',
          ),
        );
        expect(
          await host.playbackApi.send(
            PlaybackCommand(
              action: PlaybackAction.toggle,
              mediaId: '42',
              playing: false,
              liked: false,
            ),
          ),
          isNull,
        );
        expect(audio.lastPluginId, 'ytm');
        expect(audio.lastProviderId, 'watch?v=abc123');
        expect(audio.lastProviderHandle, 4242);
      },
    );

    test(
      'start command publishes PlaybackProblem when the audio engine reports an error',
      () async {
        final events = <PlaybackEvent>[];
        final sub = host.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        audio.nextPlayStatus = const BloodAudioStatus(
          playing: false,
          sessionActive: true,
          playbackState: 4,
          playState: 4,
          framesWritten: 0,
          positionMs: 0,
          durationMs: 198000,
          gain: 1.0,
          title: 'Glass Harbor',
          artist: 'Nocturne Ensemble',
          nowPlayingTitle: '',
          mode: 'exoplayer',
          engineError: 'No playable provider stream for this track',
        );
        expect(
          await host.playbackApi.send(
            PlaybackCommand(
              action: PlaybackAction.start,
              mediaId: '43',
              playing: false,
              liked: false,
            ),
          ),
          isNull,
        );
        await Future<void>.delayed(Duration.zero);
        final player = events.whereType<Player>().last;
        expect(player.track?.id, '43');
        expect(player.playing, isFalse);
        expect(player.problem, PlaybackProblem.unavailable);
        await sub.cancel();
      },
    );

    test(
      'resume via toggle publishes PlaybackProblem when the audio engine reports an error',
      () async {
        final events = <PlaybackEvent>[];
        final sub = host.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        // Pause first so the next toggle takes the resume path.
        await host.playbackApi.send(
          PlaybackCommand(
            action: PlaybackAction.toggle,
            mediaId: '42',
            playing: true,
            liked: false,
          ),
        );
        audio.nextPlayStatus = const BloodAudioStatus(
          playing: false,
          sessionActive: true,
          playbackState: 4,
          playState: 4,
          framesWritten: 0,
          positionMs: 0,
          durationMs: 214000,
          gain: 1.0,
          title: 'Midnight Transit',
          artist: 'Nocturne Ensemble',
          nowPlayingTitle: '',
          mode: 'exoplayer',
          engineError: 'No playable provider stream for this track',
        );
        await host.playbackApi.send(
          PlaybackCommand(
            action: PlaybackAction.toggle,
            mediaId: '42',
            playing: false,
            liked: false,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final player = events.whereType<Player>().last;
        expect(player.playing, isFalse);
        expect(player.problem, PlaybackProblem.unavailable);
        await sub.cancel();
      },
    );

    test(
      'async remote pause event with error resets playing and publishes PlaybackProblem',
      () async {
        final events = <PlaybackEvent>[];
        final sub = host.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        // Host is playing after setUp; simulate an async native resolve failure.
        audio.emitRemote(
          const BloodAudioRemoteCommand(
            action: BloodAudioRemoteAction.pause,
            error: 'stream_resolve_failed',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final player = events.whereType<Player>().last;
        expect(player.playing, isFalse);
        expect(player.problem, PlaybackProblem.failed);
        await sub.cancel();
      },
    );

    test('BloodAudioBridge forwards error from native events', () async {
      final controller = StreamController<Object?>.broadcast();
      final bridge = BloodAudioBridge(
        methodChannel: const MethodChannel('fake_unused_blood_audio'),
        eventChannel: _FakeEventChannel(controller),
      );
      bridge.startListening();
      final commands = <BloodAudioRemoteCommand>[];
      final sub = bridge.remoteCommands.listen(commands.add);
      controller.add(<String, Object?>{'action': 'pause', 'error': 'stream_resolve_failed'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(commands, hasLength(1));
      expect(commands.single.action, BloodAudioRemoteAction.pause);
      expect(commands.single.error, 'stream_resolve_failed');
      // Events without an error still parse cleanly.
      controller.add(<String, Object?>{'action': 'play'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(commands, hasLength(2));
      expect(commands.last.action, BloodAudioRemoteAction.play);
      expect(commands.last.error, isNull);
      await sub.cancel();
      await bridge.dispose();
      await controller.close();
    });

    // --- Wave 3P6: typed provider error details + lyricsSearch wiring ---

    test('SearchKind.lyrics calls lyricsSearch when available and maps candidates', () async {
      // host.start() auto-activates both plugins; deactivate LRCLIB so only
      // YTM contributes lyricsSearch results.
      providers.deactivate(ProviderHost.lrclibPluginId);
      providers.ytmActive = true;
      providers.lyricsSearchCandidates = [
        const ProviderLyricsSearchCandidate(
          providerId: 'BSTsnWoslP4',
          pluginId: ProviderHost.ytmPluginId,
          title: 'Bohemian Rhapsody',
          artists: ['Queen'],
          album: 'A Night At The Opera',
          durationMs: 354000,
        ),
      ];

      final res = await host.searchBackend.searchUnified(
        'is this the real life',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      // lyricsSearch was called with the raw query.
      expect(providers.recordedLyricsSearchQueries, contains('is this the real life'));
      // Candidates are mapped to lyricMatches.
      expect(res.lyricMatches, hasLength(1));
      expect(res.lyricMatches.first.title, 'Bohemian Rhapsody');
      expect(res.lyricMatches.first.artists, 'Queen');
      expect(res.lyricMatches.first.pluginId, ProviderHost.ytmPluginId);
      expect(res.failedProviders, isEmpty);
    });

    test('SearchKind.lyrics falls back to lyrics() on unsupported_format errorCode', () async {
      // Only LRCLIB active; YTM deactivated to keep the assertion focused.
      providers.deactivate(ProviderHost.ytmPluginId);
      providers.lrclibActive = true;
      providers.lyricsSearchError = const ProviderHostException(
        ProviderHostException.unsupported,
        'lyricsSearch',
        'format not supported',
        null,
        null,
        'unsupported_format',
      );

      final res = await host.searchBackend.searchUnified(
        'Bohemian Rhapsody',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      // Fell back to legacy lyrics() fetch which returns a match.
      expect(res.lyricMatches, hasLength(1));
      expect(res.lyricMatches.first.title, 'Bohemian Rhapsody');
      // unsupported_format is a capability gap, not a provider failure.
      expect(res.failedProviders, isEmpty);
    });

    test(
      'SearchKind.lyrics falls back gracefully when symbol is unavailable (older .so)',
      () async {
        providers.deactivate(ProviderHost.ytmPluginId);
        providers.lrclibActive = true;
        // Simulates older dylib: vcp_lyrics_search symbol not exported.
        providers.lyricsSearchError = const ProviderHostException(
          ProviderHostException.unsupported,
          'lyricsSearch',
          'vcp_lyrics_search is not exported by this provider host library',
        );

        final res = await host.searchBackend.searchUnified(
          'Bohemian Rhapsody',
          SearchUniverse.music,
          SearchKind.lyrics,
          false,
        );

        // Fell back to legacy lyrics() fetch.
        expect(res.lyricMatches, hasLength(1));
        expect(res.failedProviders, isEmpty);
      },
    );

    test('rate_limited + retryAfterMs preserved, not flattened into empty results', () async {
      providers.deactivate(ProviderHost.lrclibPluginId);
      providers.ytmActive = true;
      providers.lyricsSearchError = const ProviderHostException(
        ProviderHostException.rateLimited,
        'lyricsSearch',
        'upstream rate limited',
        'HTTP_429',
        5000,
        'rate_limited',
      );

      final res = await host.searchBackend.searchUnified(
        'some lyrics',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      // rate_limited is surfaced as a failed provider, NOT silently swallowed.
      expect(res.failedProviders, contains('YouTube Music'));
      expect(res.lyricMatches, isEmpty);
    });

    test('no_match errorCode is NOT treated as a provider failure', () async {
      providers.deactivate(ProviderHost.lrclibPluginId);
      providers.ytmActive = true;
      providers.lyricsSearchError = const ProviderHostException(
        ProviderHostException.hostError,
        'lyricsSearch',
        'no matching tracks found',
        'TrackNotFound',
        null,
        'no_match',
      );

      final res = await host.searchBackend.searchUnified(
        'obscure lyrics nothing matches',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      // no_match is a legitimate empty result, not a provider outage.
      expect(res.failedProviders, isEmpty);
      expect(res.lyricMatches, isEmpty);
    });

    test('ProviderHostException.toString() includes typed error detail fields', () {
      const e = ProviderHostException(
        ProviderHostException.rateLimited,
        'search',
        'upstream rate limited',
        'HTTP_429',
        3000,
        'rate_limited',
      );
      final s = e.toString();
      expect(s, contains('errorCode=rate_limited'));
      expect(s, contains('providerCode=HTTP_429'));
      expect(s, contains('retryAfterMs=3000'));
    });
  });

  group('BloodCoreHost track meta persistence', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('blood_meta_persist_test');
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    BloodCoreHost buildHost() => BloodCoreHost(
      seedCatalog: bloodFixtureCatalog,
      transport: CallbackBloodTransport(_FakeBloodServer(session: '101').exchange),
      sessionId: 101,
      audioBridge: NoopBloodAudioBridge(),
      supportDirectory: tempDir.path,
      positionTickInterval: null,
    );

    File metaFile() => File('${tempDir.path}${Platform.pathSeparator}track_meta_catalog.json');

    test('registered track metadata round-trips across a cold restart', () async {
      const meta = BloodTrackMeta(
        id: '100001',
        title: "Don't Worry Be Happy",
        artist: 'Bobby McFerrin',
        album: 'Simple Pleasures',
        albumId: 'album:simple-pleasures',
        artistId: 'artist:bobby-mcferrin',
        durationMs: 288000,
        discNumber: 1,
        trackNumber: 4,
        artworkAsset: 'asset://artwork/100001',
        explicit: true,
        pluginId: 'ytm',
        providerId: 'watch?v=abc123',
      );

      final host1 = buildHost();
      await host1.start();
      host1.registerTrackMeta(meta);
      await host1.dispose(); // dispose flushes pending metadata writes.
      expect(await metaFile().exists(), isTrue);

      final host2 = buildHost();
      await host2.start();
      final restored = host2.metaForTrackId('100001');
      expect(restored.title, "Don't Worry Be Happy");
      expect(restored.artist, 'Bobby McFerrin');
      expect(restored.album, 'Simple Pleasures');
      expect(restored.albumId, 'album:simple-pleasures');
      expect(restored.artistId, 'artist:bobby-mcferrin');
      expect(restored.durationMs, 288000);
      expect(restored.discNumber, 1);
      expect(restored.trackNumber, 4);
      expect(restored.artworkAsset, 'asset://artwork/100001');
      expect(restored.explicit, isTrue);
      expect(restored.pluginId, 'ytm');
      expect(restored.providerId, 'watch?v=abc123');

      // Reverse map restored: the raw remote key resolves to the canonical id
      // (without restoration it would derive an unrelated 'local' hash id).
      final enqueued = await host2.enqueueTrack('ytm/watch?v=abc123');
      expect(enqueued, isNotNull);
      final snap = await host2.playbackApi.queueSnapshot(
        host2.queueRevision,
        host2.libraryRevision,
      );
      expect(
        snap!.entries.any((e) => e.track.id == '100001' && e.track.title == "Don't Worry Be Happy"),
        isTrue,
      );
      await host2.dispose();
    });

    test('saveSearchHit flushes metadata to disk before returning', () async {
      final host = buildHost();
      await host.start();
      const hit = SearchHitItem(
        id: 'remote-hit-1',
        providerId: 'watch?v=abc123',
        pluginId: 'ytm',
        providerName: 'YouTube Music',
        kind: SearchKind.tracks,
        title: "Don't Worry Be Happy",
        subtitle: 'Bobby McFerrin',
        artists: 'Bobby McFerrin',
        album: 'Simple Pleasures',
        durationMs: 288000,
        artworkAsset: 'asset://artwork/100001',
      );
      final result = await host.searchBackend.saveSearchHit(hit);
      expect(result.problem, isNull);
      final savedId = result.savedId;
      expect(savedId, BloodCoreHost.deriveTrackId('ytm', 'watch?v=abc123'));

      // The metadata file must already exist on disk — no dispose required,
      // so even an immediate force-stop keeps the saved track's metadata.
      final file = metaFile();
      expect(await file.exists(), isTrue);
      final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final tracks = (decoded['tracks'] as List<Object?>).cast<List<Object?>>();
      final row = tracks.firstWhere(
        (r) => r.isNotEmpty && r[0] == savedId,
        orElse: () => <Object?>[],
      );
      expect(row, isNotEmpty);
      expect(row[1], "Don't Worry Be Happy");
      expect(row[2], 'Bobby McFerrin');
      expect(row[9], 'asset://artwork/100001');
      expect(row[11], 'ytm');
      expect(row[12], 'watch?v=abc123');
      await host.dispose();
    });

    test('corrupt metadata file is ignored cleanly on start', () async {
      metaFile().writeAsStringSync('{ this is not valid json !!');
      final host = buildHost();
      await host.start(); // must not throw
      expect(host.isStarted, isTrue);
      // Unknown ids still synthesize the safe fallback metadata.
      expect(host.metaForTrackId('100001').title, 'Track #100001');
      // And the host remains fully functional.
      expect(await host.enqueueTrack('42'), isNotNull);
      await host.dispose();
    });

    test('partially malformed metadata rows are skipped individually', () async {
      metaFile().writeAsStringSync(
        jsonEncode(<String, Object?>{
          'v': 1,
          'tracks': [
            <Object?>[
              '100002',
              'Good Track',
              'Good Artist',
              'Good Album',
              'album:good',
              'artist:good',
              1000,
              1,
              1,
              null,
              false,
              'ytm',
              'prov-2',
            ],
            <Object?>['bad', 42], // malformed row: too short / wrong types
            'not-a-row',
          ],
        }),
      );
      final host = buildHost();
      await host.start();
      final restored = host.metaForTrackId('100002');
      expect(restored.title, 'Good Track');
      expect(restored.artist, 'Good Artist');
      expect(restored.pluginId, 'ytm');
      expect(restored.providerId, 'prov-2');
      await host.dispose();
    });

    test('hosts without a support directory persist nothing and stay in-memory', () async {
      final host = BloodCoreHost(
        seedCatalog: bloodFixtureCatalog,
        transport: CallbackBloodTransport(_FakeBloodServer(session: '101').exchange),
        sessionId: 101,
        audioBridge: NoopBloodAudioBridge(),
        positionTickInterval: null,
      );
      await host.start();
      host.registerTrackMeta(
        const BloodTrackMeta(
          id: '100003',
          title: 'In Memory Only',
          artist: 'Test Artist',
          album: 'Test Album',
          albumId: 'album:test',
          artistId: 'artist:test',
          durationMs: 1000,
          pluginId: 'ytm',
          providerId: 'prov-3',
        ),
      );
      expect(host.metaForTrackId('100003').title, 'In Memory Only');
      await host.dispose();
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('BloodHostApp widget integration', () {
    testWidgets('mounts full VehicouleApp + PlaybackShell backed by BloodCoreHost', (tester) async {
      final server = _FakeBloodServer(session: '202');
      final providers = _FakeProviderAdapter();
      final audio = _RecordingAudioBridge();
      final host = BloodCoreHost(
        seedCatalog: bloodFixtureCatalog,
        transport: CallbackBloodTransport(server.exchange),
        sessionId: 202,
        providers: providers,
        audioBridge: audio,
        positionTickInterval: null,
      );

      tester.view.physicalSize = const Size(420, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(BloodHostApp(host: host, ownsHost: true));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.byType(PlaybackShell), findsOneWidget);
      expect(find.byType(PlayerSheet), findsOneWidget);
      expect(find.text('Midnight Transit'), findsWidgets);

      // Favorite toggle directly through the mounted PlayerSheet widget.
      final sheet = tester.widget<PlayerSheet>(find.byType(PlayerSheet));
      expect(sheet.playing, isTrue);
      expect(sheet.current?.id, '42');
      expect(sheet.current?.liked, isFalse);

      sheet.onLike!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<PlayerSheet>(find.byType(PlayerSheet)).current?.liked, isTrue);

      // Skip next twice across duplicate-occurrence queue 42 -> 43 -> 42.
      tester.widget<PlayerSheet>(find.byType(PlayerSheet)).onNext!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<PlayerSheet>(find.byType(PlayerSheet)).current?.id, '43');

      tester.widget<PlayerSheet>(find.byType(PlayerSheet)).onNext!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<PlayerSheet>(find.byType(PlayerSheet)).current?.id, '42');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(audio.calls, contains('stop'));
    });

    testWidgets('renders actionable fallback error UI when native Blood SDK is unavailable', (
      tester,
    ) async {
      await tester.pumpWidget(
        BloodHostApp(
          openHost: () => throw const BloodHostUnavailableException('missing dylib in test'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Blood Core Host Unavailable'), findsOneWidget);
      expect(find.textContaining('missing dylib in test'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('boots asynchronously via openHostAsync and cleans up on dispose', (tester) async {
      final server = _FakeBloodServer(session: '203');
      final audio = _RecordingAudioBridge();
      final completer = Completer<BloodCoreHost>();

      tester.view.physicalSize = const Size(420, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(BloodHostApp(openHostAsync: () => completer.future));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      completer.complete(
        BloodCoreHost(
          seedCatalog: bloodFixtureCatalog,
          transport: CallbackBloodTransport(server.exchange),
          sessionId: 203,
          providers: _FakeProviderAdapter(),
          audioBridge: audio,
          positionTickInterval: null,
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.byType(PlaybackShell), findsOneWidget);
      expect(find.text('Midnight Transit'), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(audio.calls, contains('stop'));
    });

    test('resolveAndroidSupportDirectory reads supportDir and degrades gracefully', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('org.vehicoule/blood_audio_support_test');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      // Without a handler, returns null gracefully.
      expect(await BloodAudioBridge.resolveAndroidSupportDirectory(channel: channel), isNull);

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'supportDir');
        return '/data/user/0/org.vehicoule.flutter.blood/no_backup';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      expect(
        await BloodAudioBridge.resolveAndroidSupportDirectory(channel: channel),
        '/data/user/0/org.vehicoule.flutter.blood/no_backup',
      );
    });
  });

  group('Native Blood FFI + Provider Wasm integration', () {
    final sdkMacosDir = Directory(
      '${Directory.current.path}/../../../vehicoule-blood/sdk/dist/macos',
    );
    final bloodDylib = File('${sdkMacosDir.path}/libvehicoule_blood.dylib').absolute;
    final ownerDylib = File('${sdkMacosDir.path}/libvehicoule_owner.dylib').absolute;
    final providerDylib = File('${sdkMacosDir.path}/libvehicoule_providers.dylib').absolute;
    final hasNativeSdk =
        Platform.isMacOS &&
        bloodDylib.existsSync() &&
        ownerDylib.existsSync() &&
        providerDylib.existsSync();

    test('persists Blood SQLite v5 state across cold restart and runs signed YTM + LRCLIB Wasm plugins', () async {
      final tempRoot = Directory.systemTemp.createTempSync('vehicoule-blood-ffi-test-');
      try {
        // Stage temporary ad-hoc signed copies so macOS AMFI accepts them under
        // flutter_tester without modifying the read-only SDK directory.
        final stagedSdkDir = Directory('${tempRoot.path}/sdk')..createSync(recursive: true);
        for (final src in <File>[bloodDylib, ownerDylib, providerDylib]) {
          final name = src.uri.pathSegments.last;
          final dst = '${stagedSdkDir.path}/$name';
          src.copySync(dst);
          final sign = Process.runSync('codesign', <String>['--force', '--sign', '-', dst]);
          expect(sign.exitCode, 0, reason: 'codesign $name failed: ${sign.stderr}');
        }
        final stagedOwner = '${stagedSdkDir.path}/libvehicoule_owner.dylib';
        final stagedProvider = '${stagedSdkDir.path}/libvehicoule_providers.dylib';

        final checkpoint = selectShellPath(tempRoot.path, 'ffi-integration');
        final trustDir = '${tempRoot.path}/trust';

        // Session 1: mutate playback, favorite, seek, playlist, settings, and search/save/lyrics.
        final host1 = BloodCoreHost.openNative(
          cleanApp: false,
          seedCatalog: bloodFixtureCatalog,
          sessionId: 501,
          ownerLibraryPath: stagedOwner,
          providerLibraryPath: stagedProvider,
          checkpointPath: checkpoint,
          providerTrustDir: trustDir,
          audioBridge: NoopBloodAudioBridge(),
          positionTickInterval: null,
        );
        String? savedRemoteId;
        String? createdPlaylistId;
        try {
          await host1.start();

          // Fresh duplicate-occurrence queue [42, 43, 42].
          final q = await host1.playbackApi.queueSnapshot(
            host1.queueRevision,
            host1.libraryRevision,
          );
          expect(q!.entries.map((e) => e.track.id).toList(), <String>['42', '43', '42']);

          // Favorite track 42 and seek to 65s.
          expect(
            await host1.playbackApi.send(
              PlaybackCommand(
                action: PlaybackAction.favorite,
                mediaId: '42',
                playing: true,
                liked: false,
              ),
            ),
            isNull,
          );
          expect(
            await host1.playbackApi.send(
              PlaybackCommand(
                action: PlaybackAction.seek,
                mediaId: '42',
                playing: true,
                liked: true,
                positionMs: 65000,
              ),
            ),
            isNull,
          );

          // Create playlist, rename, and append track 43.
          final pl = await host1.playbackApi.editPlaylist(
            host1.libraryRevision,
            PlaylistEdit(action: PlaylistAction.create, title: 'Blood Test'),
          );
          expect(pl!.stale, isFalse);
          createdPlaylistId = pl.id!;
          var dir = await host1.playbackApi.playlists(host1.libraryRevision, 0, 50);
          var rev = dir!.items.firstWhere((p) => p.id == createdPlaylistId).version;
          await host1.playbackApi.editPlaylist(
            host1.libraryRevision,
            PlaylistEdit(
              action: PlaylistAction.append,
              id: createdPlaylistId,
              version: rev,
              trackId: '43',
            ),
          );

          // Persist settings via Blood API v1.
          final updatedSettings = await host1.playbackApi.updateAppSettings(
            AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
          );
          expect(updatedSettings!.settings!.theme, AppThemeMode.graphite);
          expect(updatedSettings.settings!.language, AppLanguageMode.fr);

          // Real signed Wasm YTM search -> save hit -> real signed Wasm LRCLIB lyrics!
          final search = await host1.searchBackend.searchUnified(
            'Queen Bohemian Rhapsody',
            SearchUniverse.music,
            SearchKind.tracks,
            true,
          );
          expect(search.remoteHits, isNotEmpty);
          final ytmHit = search.remoteHits.first;
          expect(ytmHit.providerId, 'BSTsnWoslP4');
          expect(ytmHit.title, contains('Bohemian Rhapsody'));
          // Security invariant: opaque media:remote:<hex> token only, zero raw URLs.
          expect(ytmHit.artworkAsset, startsWith('media:remote:'));
          expect(ytmHit.artworkAsset, isNot(contains('://')));

          final saved = await host1.searchBackend.saveSearchHit(ytmHit);
          expect(saved.problem, isNull);
          savedRemoteId = saved.savedId!;

          // Offline recorded LRCLIB fixture matches studio duration 354000ms
          // (YTM search returns 355000ms).
          final savedMeta = host1.metaForTrackId(savedRemoteId);
          host1.registerTrackMeta(
            BloodTrackMeta(
              id: savedMeta.id,
              title: savedMeta.title,
              artist: savedMeta.artist,
              album: savedMeta.album,
              albumId: savedMeta.albumId,
              artistId: savedMeta.artistId,
              durationMs: 354000,
              explicit: savedMeta.explicit,
              pluginId: savedMeta.pluginId,
              providerId: savedMeta.providerId,
            ),
          );

          final lyrics = await host1.playbackApi.fetchLyrics(savedRemoteId);
          expect(lyrics!.status, LyricsStatus.text);
          expect(lyrics.synced, isNotEmpty);
          expect(lyrics.plain, isNotEmpty);
        } finally {
          await host1.dispose();
        }

        // Session 2: cold restart on the exact same SQLite v5 checkpoint!
        final host2 = BloodCoreHost.openNative(
          cleanApp: false,
          seedCatalog: bloodFixtureCatalog,
          sessionId: 502,
          ownerLibraryPath: stagedOwner,
          providerLibraryPath: stagedProvider,
          checkpointPath: checkpoint,
          providerTrustDir: trustDir,
          audioBridge: NoopBloodAudioBridge(),
          positionTickInterval: null,
        );
        try {
          await host2.start();

          // Verify settings persisted across cold restart.
          final restoredSettings = await host2.playbackApi.appSettings();
          expect(restoredSettings!.settings!.theme, AppThemeMode.graphite);
          expect(restoredSettings.settings!.language, AppLanguageMode.fr);

          // Verify favorite and seek position persisted across cold restart.
          final replayed = <PlaybackEvent>[];
          final sub = host2.events.listen(replayed.add);
          await Future<void>.delayed(Duration.zero);
          await sub.cancel();
          expect(replayed.whereType<Player>().single.track?.liked, isTrue);
          expect(replayed.whereType<Position>().single.positionMs, 65000);

          // Verify saved remote track persisted in Blood library.
          final libPage = await host2.playbackApi.musicPage(host2.libraryRevision, 0, 50);
          expect(libPage!.tracks.map((t) => t.id), contains(savedRemoteId));

          // Verify playlist and its track persisted across cold restart.
          final plPage = await host2.playbackApi.playlistPage(
            host2.libraryRevision,
            createdPlaylistId,
            0,
            50,
          );
          expect(plPage!.playlist?.title, 'Blood Test');
          expect(plPage.tracks.map((t) => t.id).toList(), <String>['43']);
        } finally {
          await host2.dispose();
        }
      } finally {
        tempRoot.deleteSync(recursive: true);
      }
    }, skip: hasNativeSdk ? false : 'Native Blood SDK dylibs not present at ${sdkMacosDir.path}');

    test('search filters omit kind for all, suppress unsupported gaps, post-filter, and match playlists', () async {
      final server = _FakeBloodServer();
      final providers = _FakeProviderAdapter()..ytmActive = true;
      final host = BloodCoreHost(
        seedCatalog: bloodFixtureCatalog,
        transport: CallbackBloodTransport(server.exchange),
        sessionId: 101,
        providers: providers,
        positionTickInterval: null,
      );
      await host.start();
      addTearDown(host.dispose);

      // SearchKind.all omits kind (passes null)
      final allRes = await host.searchBackend.searchUnified(
        'Bohemian',
        SearchUniverse.music,
        SearchKind.all,
        false,
      );
      expect(providers.recordedSearchKinds.last, isNull);
      expect(allRes.remoteHits, hasLength(1));
      expect(allRes.failedProviders, isEmpty);

      // Provider ignoring kind hint gets post-filtered when Albums is selected
      final albumMismatch = await host.searchBackend.searchUnified(
        'Bohemian',
        SearchUniverse.music,
        SearchKind.albums,
        false,
      );
      expect(providers.recordedSearchKinds.last, 'albums');
      expect(albumMismatch.remoteHits, isEmpty);
      expect(albumMismatch.failedProviders, isEmpty);

      // Unsupported non-track kind error is treated as a capability gap, not partial failure
      providers.rejectNonTrackSearch = true;
      final albumUnsupported = await host.searchBackend.searchUnified(
        'Bohemian',
        SearchUniverse.music,
        SearchKind.albums,
        false,
      );
      expect(albumUnsupported.remoteHits, isEmpty);
      expect(albumUnsupported.failedProviders, isEmpty);
      // ...but the gap is surfaced so the empty kind screen explains itself.
      expect(albumUnsupported.kindGapProviders, <String>['YouTube Music']);

      // Local playlist search matches created playlists
      final created = await host.playbackApi.editPlaylist(
        host.libraryRevision,
        PlaylistEdit(action: PlaylistAction.create, title: 'Roadtrip Mix'),
      );
      expect(created, isNotNull);
      expect(created!.stale, isFalse);
      final plRes = await host.searchBackend.searchLocal(
        'roadtrip',
        SearchUniverse.music,
        SearchKind.playlists,
      );
      expect(plRes.localHits.map((h) => h.title), <String>['Roadtrip Mix']);
      expect(plRes.localHits.single.kind, SearchKind.playlists);
    });

    test(
      'search maps every provider item kind (track, album, artist, playlist, video) cleanly',
      () async {
        final server = _FakeBloodServer(session: '102');
        final providers = _FakeProviderAdapter()
          ..ytmActive = true
          ..searchItemsOverride = const <ProviderSearchItem>[
            ProviderSearchItem(
              providerId: 't1',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'track',
              title: 'Track A',
              artists: <String>['Artist A'],
            ),
            ProviderSearchItem(
              providerId: 'al1',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'album',
              title: 'Album A',
              artists: <String>['Artist A'],
            ),
            ProviderSearchItem(
              providerId: 'ar1',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'artist',
              title: 'Artist A',
              artists: <String>[],
            ),
            ProviderSearchItem(
              providerId: 'pl1',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'playlist',
              title: 'Playlist A',
              artists: <String>[],
            ),
            ProviderSearchItem(
              providerId: 'v1',
              pluginId: ProviderHost.ytmPluginId,
              kind: 'video',
              title: 'Video A',
              artists: <String>['Artist A'],
            ),
          ];
        final host = BloodCoreHost(
          seedCatalog: bloodFixtureCatalog,
          transport: CallbackBloodTransport(server.exchange),
          sessionId: 102,
          providers: providers,
          positionTickInterval: null,
        );
        await host.start();
        addTearDown(host.dispose);

        // Kind.all keeps every item with its mapped kind; videos play as tracks.
        final all = await host.searchBackend.searchUnified(
          'A',
          SearchUniverse.music,
          SearchKind.all,
          false,
        );
        expect(all.failedProviders, isEmpty);
        expect(all.kindGapProviders, isEmpty);
        expect(all.remoteHits.map((h) => h.kind).toList(), <SearchKind>[
          SearchKind.tracks,
          SearchKind.albums,
          SearchKind.artists,
          SearchKind.playlists,
          SearchKind.tracks,
        ]);

        // A singular kind hint post-filters mismatched items without failing.
        final albums = await host.searchBackend.searchUnified(
          'A',
          SearchUniverse.music,
          SearchKind.albums,
          false,
        );
        expect(albums.remoteHits.map((h) => h.title).toList(), <String>['Album A']);
        expect(albums.remoteHits.single.kind, SearchKind.albums);
        expect(albums.failedProviders, isEmpty);
        expect(albums.kindGapProviders, isEmpty);
      },
    );
  });
}
