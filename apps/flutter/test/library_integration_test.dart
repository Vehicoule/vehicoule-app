import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/downloads/downloads_page.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/album_directory.dart';
import 'package:vehicoule/music/artist_directory.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/listening_feed.dart';
import 'package:vehicoule/music/local_files_detail.dart';
import 'package:vehicoule/music/local_files_page.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/playlist_directory.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/shell/universe_selector.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'player_test_support.dart';

const _timeout = Duration(seconds: 5);
const _playbackApi = 'dev.flutter.pigeon.vehicoule.PlaybackApi';
const _importApi = 'dev.flutter.pigeon.vehicoule.AudioImportApi';
const _mib = 1024 * 1024;
const _themeLocales = [
  (label: 'Zinc EN', dark: false, locale: Locale('en')),
  (label: 'Graphite FR', dark: true, locale: Locale('fr')),
];

class _PlaylistRecord {
  _PlaylistRecord({required this.id, required this.title, required this.trackIds});

  final String id;
  String title;
  int versionSeq = 1;
  final List<String> trackIds;

  MusicPlaylist get model =>
      MusicPlaylist(id: id, title: title, version: 'pl-$id-v$versionSeq', count: trackIds.length);
}

class _PageGate {
  final arrived = Completer<void>();
  final release = Completer<void>();

  Future<void> waitForRequest(WidgetTester tester) async {
    final deadline = tester.binding.clock.fromNowBy(_timeout);
    while (!arrived.isCompleted) {
      if (!tester.binding.clock.now().isBefore(deadline)) fail('Page request did not arrive');
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
}

class _L9Backend {
  _L9Backend({
    required this.events,
    required List<Track> tracks,
    this.listening = const {},
    List<MusicDestination> albums = const [],
    this.artists = const [],
    this.destinationTracks = const {},
    this.playlists = const [],
    this.folders = const [],
    this.localTracks = const {},
    this.transfers = const [],
    this.copies = const [],
  }) : tracksById = {for (final t in tracks) t.id: t},
       albums = List<MusicDestination>.from(albums),
       activeTrack = tracks.first;

  final StreamController<PlaybackEvent> events;
  final Map<String, Track> tracksById;
  final Map<ListeningView, List<Track>> listening;
  final List<MusicDestination> albums;
  final List<MusicDestination> artists;
  final Map<String, List<Track>> destinationTracks;
  final List<_PlaylistRecord> playlists;
  final List<LocalFolder> folders;
  final Map<String, List<String>> localTracks;
  final List<OfflineEntry> transfers;
  final List<OfflineEntry> copies;

  int revision = 1;
  int loadId = 1;
  Track activeTrack;
  bool playing = false;
  bool forceStaleNextPlaylistEdit = false;

  final commands = <PlaybackCommand>[];
  final pageLimits = <({String channel, int revision, int offset, int limit})>[];
  final rescannedFolders = <String>[];
  final favoriteDestinationCalls = <({String id, bool liked})>[];
  final unexpectedRequests = <String>[];

  // Optional one-shot gates keyed by Pigeon method name for deterministic in-flight tests.
  final gates = <String, _PageGate>{};
  final _activeGates = <_PageGate>{};
  final _attachedChannels = <String>[];

  Never _unexpected(String detail) {
    unexpectedRequests.add(detail);
    throw StateError('Unexpected request: $detail');
  }

  List<T> _slice<T>(Iterable<T> items, int offset, int limit) =>
      items.skip(offset).take(limit).toList();

  Track _track(
    Track base, {
    bool? liked,
    ListeningInfo? listening,
    String? parentId,
    String? playlistId,
    String? localOrigin,
  }) {
    final canonical = tracksById[base.id] ?? base;
    return Track(
      id: canonical.id,
      title: canonical.title,
      artist: canonical.artist,
      liked: liked ?? canonical.liked,
      artworkAsset: canonical.artworkAsset,
      imported: canonical.imported,
      listening: listening,
      discNumber: base.discNumber ?? canonical.discNumber,
      trackNumber: base.trackNumber ?? canonical.trackNumber,
      parentId: parentId,
      playlistId: playlistId,
      localOrigin: localOrigin,
    );
  }

  void emitPlayer({bool bumpRevision = false, bool attachLibrary = true}) {
    if (bumpRevision) revision++;
    events.add(
      Player(
        choices: tracksById.values.take(10).toList(),
        track: activeTrack,
        loadId: loadId,
        selected: true,
        playing: playing,
        seekable: true,
        libraryRevision: attachLibrary ? revision : null,
      ),
    );
    events.add(Position(loadId: loadId, positionMs: 42000, durationMs: 210000, advancing: playing));
  }

  Future<PlaybackProblem?> handleSend(PlaybackCommand command) async {
    commands.add(command);
    final found = tracksById[command.mediaId];
    switch (command.action) {
      case PlaybackAction.start when found != null:
        activeTrack = found;
        loadId++;
        playing = true;
        emitPlayer();
      case PlaybackAction.favorite when found != null:
        final updated = _track(found, liked: !found.liked);
        tracksById[found.id] = updated;
        if (activeTrack.id == found.id) activeTrack = updated;
        emitPlayer(bumpRevision: true);
      case PlaybackAction.start ||
          PlaybackAction.favorite ||
          PlaybackAction.toggle ||
          PlaybackAction.seek:
        _unexpected('send(${command.action}, mediaId=${command.mediaId})');
    }
    return null;
  }

  Future<void> _maybeWaitGate(String method) async {
    final gate = gates.remove(method);
    if (gate == null) return;
    _activeGates.add(gate);
    try {
      if (!gate.arrived.isCompleted) gate.arrived.complete();
      await gate.release.future.timeout(_timeout);
    } finally {
      _activeGates.remove(gate);
    }
  }

  void _on(
    TestDefaultBinaryMessenger messenger,
    String method,
    FutureOr<Object?> Function(List<Object?> args) handle, {
    String api = _playbackApi,
    MessageCodec<Object?> codec = PlaybackApi.pigeonChannelCodec,
  }) {
    final channel = '$api.$method';
    _attachedChannels.add(channel);
    messenger.setMockMessageHandler(channel, (data) async {
      final args = codec.decodeMessage(data)! as List<Object?>;
      return codec.encodeMessage([await handle(args)]);
    });
  }

  void _onPage(
    TestDefaultBinaryMessenger messenger,
    String method,
    int offsetIndex,
    Object? Function(List<Object?> args, int offset, int limit) build,
  ) {
    _on(messenger, method, (args) async {
      final rev = args[0]! as int;
      final offset = args[offsetIndex]! as int;
      final limit = args[offsetIndex + 1]! as int;
      final channel = '$_playbackApi.$method';
      pageLimits.add((channel: channel, revision: rev, offset: offset, limit: limit));
      if (offset < 0 || limit < 1 || limit > 100) {
        _unexpected('out-of-bounds $method(offset=$offset, limit=$limit)');
      }
      await _maybeWaitGate(method);
      if (rev != revision) return null;
      return build(args, offset, limit);
    });
  }

  void attach(TestDefaultBinaryMessenger messenger) {
    _onPage(messenger, 'musicPage', 1, (_, offset, limit) {
      final liked = [
        for (final t in tracksById.values)
          if (t.liked) t,
      ];
      return MusicPage(
        tracks: _slice(liked, offset, limit),
        overview: offset == 0
            ? MusicOverview(
                savedTracks: tracksById.length,
                likedTracks: liked.length,
                hasHistory: (listening[ListeningView.history] ?? const []).isNotEmpty,
                hasAlbums: albums.isNotEmpty,
                hasArtists: artists.isNotEmpty,
              )
            : null,
      );
    });

    _onPage(messenger, 'listeningPage', 1, (args, offset, limit) {
      final view = args[3]! as ListeningView;
      if (view == ListeningView.shuffleHistory || args[4] != null) {
        _unexpected('listeningPage($view, excluded=${args[4]})');
      }
      final source = listening[view] ?? _unexpected('listeningPage($view)');
      return MusicPage(
        tracks: [for (final t in _slice(source, offset, limit)) _track(t, listening: t.listening)],
      );
    });

    _onPage(messenger, 'directoryPage', 3, (args, offset, limit) {
      final isArtists = args[1]! as bool;
      if (args[2]! as bool) _unexpected('directoryPage(favoritesOnly: true)');
      final source = isArtists ? artists : albums;
      final index = isArtists && offset == 0
          ? (<String>{for (final a in source) artistIndexBucket(a.title)}.toList()..sort())
          : null;
      return DirectoryPage(items: _slice(source, offset, limit), artistIndex: index);
    });

    _onPage(messenger, 'artistPage', 3, (args, offset, limit) {
      final bucket = args[1]! as String;
      if (args[2]! as bool) _unexpected('artistPage(favoritesOnly: true)');
      final matches = artists.where((a) => artistIndexBucket(a.title) == bucket);
      return DirectoryPage(items: _slice(matches, offset, limit));
    });

    _onPage(messenger, 'detailPage', 2, (args, offset, limit) {
      final parentId = args[1]! as String;
      final list = destinationTracks[parentId] ?? _unexpected('detailPage($parentId)');
      final discs = offset == 0
          ? (<int>{for (final t in list) t.discNumber ?? 0}.toList()..sort())
          : null;
      return MusicPage(
        tracks: [for (final t in _slice(list, offset, limit)) _track(t, parentId: parentId)],
        discs: discs,
      );
    });

    _onPage(messenger, 'discPage', 3, (args, offset, limit) {
      final parentId = args[1]! as String;
      final disc = args[2]! as int;
      final list = destinationTracks[parentId] ?? _unexpected('discPage($parentId, $disc)');
      if (disc <= 0) _unexpected('discPage($parentId, $disc)');
      final matches = list.where((t) => t.discNumber == disc);
      return MusicPage(
        tracks: [for (final t in _slice(matches, offset, limit)) _track(t, parentId: parentId)],
      );
    });

    _on(messenger, 'favoriteDestination', (args) {
      final rev = args[0]! as int;
      final id = args[1]! as String;
      final liked = args[2]! as bool;
      final idx = albums.indexWhere((d) => d.id == id);
      if (rev != revision || idx < 0) _unexpected('favoriteDestination($rev, $id, $liked)');
      favoriteDestinationCalls.add((id: id, liked: liked));
      final d = albums[idx];
      albums[idx] = MusicDestination(
        id: d.id,
        title: d.title,
        artist: d.artist,
        liked: liked,
        subtitle: d.subtitle,
        artworkAsset: d.artworkAsset,
      );
      emitPlayer(bumpRevision: true);
      return null;
    });

    _onPage(messenger, 'playlists', 1, (_, offset, limit) {
      return PlaylistDirectory(items: [for (final p in _slice(playlists, offset, limit)) p.model]);
    });

    _onPage(messenger, 'playlistPage', 2, (args, offset, limit) {
      final id = args[1]! as String;
      final rec =
          playlists.where((p) => p.id == id).firstOrNull ?? _unexpected('playlistPage($id)');
      return PlaylistPage(
        playlist: rec.model,
        tracks: [
          for (final tid in _slice(rec.trackIds, offset, limit))
            _track(tracksById[tid]!, playlistId: id),
        ],
      );
    });

    _on(messenger, 'editPlaylist', (args) {
      final rev = args[0]! as int;
      final edit = args[1]! as PlaylistEdit;
      final rec = playlists.where((p) => p.id == edit.id).firstOrNull;
      if (rev != revision ||
          edit.action != PlaylistAction.rename ||
          !forceStaleNextPlaylistEdit ||
          rec == null) {
        _unexpected('editPlaylist(rev=$rev, action=${edit.action}, id=${edit.id})');
      }
      forceStaleNextPlaylistEdit = false;
      rec.versionSeq++;
      return PlaylistResult(stale: true);
    });

    _onPage(messenger, 'localFolders', 1, (_, offset, limit) {
      return FolderPage(items: _slice(folders, offset, limit));
    });

    _onPage(messenger, 'localTracks', 2, (args, offset, limit) {
      final folderId = args[1] as String?;
      final origin = folderId ?? '';
      final ids = localTracks[origin] ?? _unexpected('localTracks($folderId)');
      return MusicPage(
        tracks: [
          for (final tid in _slice(ids, offset, limit))
            _track(tracksById[tid]!, localOrigin: origin),
        ],
      );
    });

    _onPage(messenger, 'offlinePage', 2, (args, offset, limit) {
      final source = (args[1]! as bool) ? transfers : copies;
      return OfflinePage(items: _slice(source, offset, limit));
    });

    _on(
      messenger,
      'rescanFolder',
      (args) {
        final folderId = args[0]! as String;
        if (!folders.any((f) => f.id == folderId)) _unexpected('rescanFolder($folderId)');
        rescannedFolders.add(folderId);
        emitPlayer(bumpRevision: true);
        return FolderResult.completed;
      },
      api: _importApi,
      codec: AudioImportApi.pigeonChannelCodec,
    );
  }

  void detach(TestDefaultBinaryMessenger messenger) {
    for (final gate in [...gates.values, ..._activeGates]) {
      if (!gate.release.isCompleted) gate.release.complete();
    }
    gates.clear();
    _activeGates.clear();
    for (final channel in _attachedChannels) {
      messenger.setMockMessageHandler(channel, null);
    }
    _attachedChannels.clear();
  }
}

OfflineEntry _offlineCopy(
  String id,
  Track item, {
  OfflineUniverse universe = OfflineUniverse.music,
  int mb = 10,
}) => OfflineEntry(
  id: id,
  version: '$id-v1',
  item: item,
  universe: universe,
  status: OfflineStatus.completed,
  downloadedBytes: mb * _mib,
  totalBytes: mb * _mib,
  reclaimableBytes: mb * _mib,
  playable: universe == OfflineUniverse.music,
  canCancel: false,
  canRetry: false,
  canRemove: true,
);

_L9Backend _buildStandardBackend(StreamController<PlaybackEvent> events) {
  final tracks = [
    Track(id: 'tr-1', title: 'Sillage', artist: 'Lina Mora', liked: true, imported: true),
    Track(id: 'tr-2', title: 'Rivages', artist: 'Lina Mora', liked: true, imported: true),
    Track(id: 'tr-3', title: 'Altitude', artist: 'Oree', liked: true, imported: true),
    Track(id: 'tr-4', title: 'Mauve', artist: 'Romy Vale', liked: false, imported: true),
    Track(id: 'tr-5', title: 'Braise', artist: 'Nora Vale', liked: true, imported: true),
    Track(id: 'tr-6', title: 'Daybreak', artist: 'Vehicoule', liked: false, imported: true),
  ];

  Track at(int i, {ListeningInfo? listening, int? disc, int? number}) => Track(
    id: tracks[i].id,
    title: tracks[i].title,
    artist: tracks[i].artist,
    liked: tracks[i].liked,
    listening: listening,
    discNumber: disc,
    trackNumber: number,
  );

  final day1 = DateTime(2026, 12, 18, 9, 30).millisecondsSinceEpoch;
  final day2 = DateTime(2026, 12, 19, 14, 15).millisecondsSinceEpoch;

  return _L9Backend(
    events: events,
    tracks: tracks,
    listening: {
      // Repeated plays of tr-2 with distinct occurrences sharing the same mediaId.
      ListeningView.history: [
        at(1, listening: ListeningInfo(occurrence: 201, startedAtMs: day2, plays: 2)),
        at(3, listening: ListeningInfo(occurrence: 202, startedAtMs: day2 - 600000, plays: 1)),
        at(1, listening: ListeningInfo(occurrence: 203, startedAtMs: day1, plays: 2)),
      ],
      ListeningView.days30: [
        at(0, listening: ListeningInfo(plays: 18, delta: 2)),
        at(1, listening: ListeningInfo(plays: 14, delta: -1)),
        at(2, listening: ListeningInfo(plays: 11, delta: 0)),
        at(3, listening: ListeningInfo(plays: 8, delta: 3)),
      ],
      ListeningView.months6: [
        at(2, listening: ListeningInfo(plays: 64, delta: 1)),
        at(0, listening: ListeningInfo(plays: 52, delta: -1)),
        at(4, listening: ListeningInfo(plays: 41, delta: 2)),
        at(5, listening: ListeningInfo(plays: 33, delta: 0)),
      ],
      ListeningView.year: [
        at(4, listening: ListeningInfo(plays: 120, delta: 4)),
        at(1, listening: ListeningInfo(plays: 98, delta: 0)),
        at(0, listening: ListeningInfo(plays: 85, delta: -2)),
        at(3, listening: ListeningInfo(plays: 71, delta: 1)),
      ],
    },
    albums: [
      MusicDestination(
        id: 'alb-double',
        title: 'Double Horizon',
        artist: false,
        liked: false,
        subtitle: 'Lina Mora',
      ),
      MusicDestination(
        id: 'alb-quiet',
        title: 'Quiet Coast',
        artist: false,
        liked: true,
        subtitle: 'Romy Vale',
      ),
    ],
    artists: [
      MusicDestination(id: 'art-lina', title: 'Lina Mora', artist: true, liked: true),
      MusicDestination(id: 'art-oree', title: 'Oree', artist: true, liked: false),
      MusicDestination(id: 'art-romy', title: 'Romy Vale', artist: true, liked: true),
    ],
    destinationTracks: {
      'alb-double': [
        at(0, disc: 1, number: 1),
        at(1, disc: 1, number: 2),
        at(2, disc: 2, number: 1),
        at(3, disc: 2, number: 2),
      ],
      'art-lina': [at(0), at(1)],
    },
    // Playlist intentionally includes duplicate occurrences of tr-2.
    playlists: [
      _PlaylistRecord(id: 'pl-evening', title: 'Evening Walk', trackIds: ['tr-2', 'tr-4', 'tr-2']),
    ],
    folders: [
      LocalFolder(id: 'fld-flac', title: 'FLAC Archive', count: 2, revoked: false, failed: false),
      LocalFolder(id: 'fld-sd', title: 'SD Card Backup', count: 1, revoked: true, failed: false),
    ],
    localTracks: {
      '': ['tr-5', 'tr-6'],
      'fld-flac': ['tr-2', 'tr-3'],
    },
    transfers: [
      OfflineEntry(
        id: 'dl-xfer-1',
        version: 'dl-xfer-1-v1',
        item: tracks[2],
        universe: OfflineUniverse.music,
        status: OfflineStatus.downloading,
        downloadedBytes: 12 * _mib,
        totalBytes: 30 * _mib,
        reclaimableBytes: 12 * _mib,
        playable: false,
        canCancel: true,
        canRetry: false,
        canRemove: false,
      ),
    ],
    copies: [
      _offlineCopy('dl-copy-music', tracks[3], mb: 24),
      _offlineCopy(
        'dl-copy-video',
        Track(id: 'vid-1', title: 'Solaris', artist: 'Andrei Tarkovsky', liked: false),
        universe: OfflineUniverse.video,
        mb: 800,
      ),
      _offlineCopy(
        'dl-copy-book',
        Track(id: 'book-1', title: 'Northern Atlas', artist: 'Emile Laurent', liked: false),
        universe: OfflineUniverse.books,
        mb: 18,
      ),
    ],
  );
}

_L9Backend _buildLargeBackend(StreamController<PlaybackEvent> events, {int count = 120}) {
  final tracks = List.generate(
    count,
    (i) => Track(
      id: 'big-tr-${i.toString().padLeft(3, '0')}',
      title: 'Track ${i.toString().padLeft(3, '0')}',
      artist: 'Artist ${(i % 12).toString().padLeft(2, '0')}',
      liked: true,
      imported: true,
      discNumber: i < count ~/ 2 ? 1 : 2,
      trackNumber: i + 1,
    ),
  );
  return _L9Backend(
    events: events,
    tracks: tracks,
    albums: List.generate(
      count,
      (i) => MusicDestination(
        id: 'big-alb-${i.toString().padLeft(3, '0')}',
        title: 'Album ${i.toString().padLeft(3, '0')}',
        artist: false,
        liked: i.isEven,
        subtitle: 'Artist ${(i % 12).toString().padLeft(2, '0')}',
      ),
    ),
    destinationTracks: {'big-alb-000': tracks},
    playlists: [
      _PlaylistRecord(id: 'big-pl-0', title: 'Large Mix', trackIds: [for (final t in tracks) t.id]),
    ],
    copies: [
      for (var i = 0; i < count; i++)
        _offlineCopy('big-dl-${i.toString().padLeft(3, '0')}', tracks[i]),
    ],
  );
}

void _expectExclusiveOrigin(
  PlaybackCommand command, {
  bool fromLikedTracks = false,
  bool fromListening = false,
  String? parentId,
  String? playlistId,
  String? localOrigin,
  String? downloadId,
}) {
  expect(command.fromLikedTracks, fromLikedTracks ? isTrue : isNull);
  expect(command.fromListening, fromListening ? isTrue : isNull);
  expect(command.parentId, parentId);
  expect(command.playlistId, playlistId);
  expect(command.localOrigin, localOrigin);
  expect(command.downloadId, downloadId);
}

void _expectPersistentMiniPlayer(WidgetTester tester, String label) {
  expect(find.byType(PlayerSheet), findsOneWidget, reason: '$label: PlayerSheet mounted');
  expect(find.byType(CompactShell), findsOneWidget, reason: '$label: CompactShell mounted');
  expect(
    find.byKey(const ValueKey('sheet-drag')),
    findsOneWidget,
    reason: '$label: mini-player bar stays visible',
  );
}

void _expectSingleTopBarBack(WidgetTester tester, String label) {
  final backIcons = find.byIcon(Icons.arrow_back_rounded);
  expect(backIcons, findsOneWidget, reason: '$label: single visible Back button');
  expect(
    find.ancestor(of: backIcons, matching: find.byType(FloatingTopBar)),
    findsOneWidget,
    reason: '$label: Back lives in shared FloatingTopBar',
  );
  final button = find.ancestor(of: backIcons, matching: find.byType(IconButton)).first;
  final size = tester.getSize(button);
  expect(
    size.width >= 48 && size.height >= 48,
    isTrue,
    reason: '$label: Back touch target ${size.width}x${size.height} < 48dp',
  );
}

void _expectMinTouchTarget(WidgetTester tester, Finder finder, String label) {
  expect(finder, findsOneWidget, reason: '$label should be visible');
  final size = tester.getSize(finder);
  expect(
    size.width >= 48 && size.height >= 48,
    isTrue,
    reason: '$label touch target ${size.width}x${size.height} < 48dp',
  );
}

Future<void> _tapVisible(
  WidgetTester tester,
  Finder finder, {
  bool ensureVisible = false,
  bool settle = true,
}) async {
  if (ensureVisible) {
    await Scrollable.ensureVisible(
      tester.element(finder),
      alignment: 0.35,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
  }
  await tester.tap(finder);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _pausePlayback(WidgetTester tester, _L9Backend backend) async {
  expect(backend.playing, isTrue);
  // Pause cleanly so ActiveEqualizer ticker stops before pumpAndSettle.
  backend.playing = false;
  backend.emitPlayer();
  await tester.pumpAndSettle();
}

Future<({StreamController<PlaybackEvent> events, _L9Backend backend})> _mountShell(
  WidgetTester tester, {
  required bool dark,
  required Locale locale,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  bool disableAnimations = false,
  _L9Backend Function(StreamController<PlaybackEvent>)? buildBackend,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  await loadPlayerFonts(tester);

  final events = StreamController<PlaybackEvent>.broadcast();
  addTearDown(events.close);

  final backend = (buildBackend ?? _buildStandardBackend)(events);
  final messenger = tester.binding.defaultBinaryMessenger;
  backend.attach(messenger);
  addTearDown(() => expect(backend.unexpectedRequests, isEmpty));
  addTearDown(() => backend.detach(messenger));

  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(dark ? Brightness.dark : Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale), disableAnimations: disableAnimations),
        child: child!,
      ),
      home: PlaybackShell(key: UniqueKey(), events: events.stream, send: backend.handleSend),
    ),
  );

  events.add(Connection(ready: true));
  backend.emitPlayer();
  await tester.pumpAndSettle();
  return (events: events, backend: backend);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final cfg in _themeLocales) {
    testWidgets(
      'L3-L8 end-to-end journey, persistent mini-player, and route/like identity (${cfg.label})',
      (tester) async {
        final fr = cfg.locale.languageCode == 'fr';
        final mounted = await _mountShell(tester, dark: cfg.dark, locale: cfg.locale);
        final backend = mounted.backend;

        // Open Library tab from real NavigationBar.
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        _expectPersistentMiniPlayer(tester, '${cfg.label} hub');
        expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
        expect(find.text(fr ? 'Titres aimés' : 'Liked tracks'), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-downloads')), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-artists')), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-local-files')), findsOneWidget);

        // --- L3: Liked tracks playback, removal, undo & mini-player like sync ---
        await _tapVisible(tester, find.text(fr ? 'Titres aimés' : 'Liked tracks'));
        _expectSingleTopBarBack(tester, '${cfg.label} liked');
        _expectPersistentMiniPlayer(tester, '${cfg.label} liked');

        final rivagesRow = find.ancestor(
          of: find.text('Rivages'),
          matching: find.byType(TrackMediaRow),
        );
        await _tapVisible(tester, rivagesRow, settle: false);
        expect(backend.commands.last.action, PlaybackAction.start);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last, fromLikedTracks: true);
        expect(backend.activeTrack.id, 'tr-2');
        await _pausePlayback(tester, backend);

        // Remove like on Rivages -> Undo bar appears -> Undo restores it.
        final rivagesHeart = find.descendant(of: rivagesRow, matching: find.byType(IconButton));
        await _tapVisible(tester, rivagesHeart);
        expect(backend.commands.last.action, PlaybackAction.favorite);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last, fromLikedTracks: true);
        expect(backend.tracksById['tr-2']!.liked, isFalse);
        expect(find.text(fr ? 'Annuler' : 'Undo'), findsOneWidget);

        await _tapVisible(tester, find.text(fr ? 'Annuler' : 'Undo'));
        expect(backend.commands.last.action, PlaybackAction.favorite);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last, fromLikedTracks: true);
        expect(backend.tracksById['tr-2']!.liked, isTrue);

        // Toggle favorite from mini-player while on Liked tracks -> stays on route & updates state.
        final miniFav = find.descendant(
          of: find.byKey(const ValueKey('favorite-drag')),
          matching: find.byType(IconButton),
        );
        await _tapVisible(tester, miniFav);
        expect(backend.commands.last.action, PlaybackAction.favorite);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last);
        expect(backend.activeTrack.liked, isFalse);
        // Restore like via mini-player so tr-2 remains liked.
        await _tapVisible(tester, miniFav);
        expect(backend.activeTrack.liked, isTrue);

        // Expand mini-player to full sheet, then verify system Back closes sheet BEFORE Library route.
        await _tapVisible(tester, find.byKey(const ValueKey('sheet-drag')));
        await settleSheet(tester);
        expect(find.byKey(const ValueKey('sheet-handle')), findsOneWidget);
        await tester.binding.handlePopRoute();
        await settleSheet(tester);
        // Still on Liked tracks (sheet consumed Back first).
        expect(find.text(fr ? 'Titres aimés' : 'Liked tracks'), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} liked after sheet Back');

        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

        // --- L4: Listening History (repeated occurrences) & My Top 50 period switch ---
        await _tapVisible(tester, find.text(fr ? 'Historique' : 'History'));
        expect(find.byType(ListeningFeed), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} history');
        _expectPersistentMiniPlayer(tester, '${cfg.label} history');
        // Two distinct occurrences of Rivages (occurrence 201 and 203).
        expect(find.byKey(const ValueKey<Object>(201)), findsOneWidget);
        expect(find.byKey(const ValueKey<Object>(203)), findsOneWidget);

        await _tapVisible(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey<Object>(202)),
            matching: find.byType(TrackMediaRow),
          ),
          settle: false,
        );
        expect(backend.commands.last.action, PlaybackAction.start);
        expect(backend.commands.last.mediaId, 'tr-4');
        _expectExclusiveOrigin(backend.commands.last, fromListening: true);
        await _pausePlayback(tester, backend);

        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        await _tapVisible(tester, find.text(fr ? 'Mon Top 50' : 'My Top 50'));
        expect(find.byType(ListeningFeed), findsOneWidget);
        expect(find.byKey(const ValueKey(ListeningView.days30)), findsOneWidget);
        await _tapVisible(tester, find.text(fr ? '6 mois' : '6 months'));
        expect(find.byKey(const ValueKey(ListeningView.months6)), findsOneWidget);
        await _tapVisible(tester, find.text(fr ? '1 an' : '1 year'));
        expect(find.byKey(const ValueKey(ListeningView.year)), findsOneWidget);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // --- L5: Albums multi-disc detail + favorite + Artists indexed directory ---
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('library-open-albums')),
          ensureVisible: true,
        );
        expect(find.byType(AlbumDirectoryPage), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} albums');
        _expectPersistentMiniPlayer(tester, '${cfg.label} albums');

        await _tapVisible(tester, find.byKey(const ValueKey(('album-card', 'alb-double'))));
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(find.byKey(const ValueKey('destination-disc-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('destination-disc-2')), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('destination-disc-2')));
        final disc2Row = find.ancestor(
          of: find.text('Altitude'),
          matching: find.byType(TrackMediaRow),
        );
        await _tapVisible(tester, disc2Row, ensureVisible: true, settle: false);
        expect(backend.commands.last.action, PlaybackAction.start);
        expect(backend.commands.last.mediaId, 'tr-3');
        _expectExclusiveOrigin(backend.commands.last, parentId: 'alb-double');
        await _pausePlayback(tester, backend);

        // Favorite destination album and return to directory -> Hub.
        final albumScroll = tester.state<ScrollableState>(
          find
              .descendant(of: find.byType(DestinationDetail), matching: find.byType(Scrollable))
              .first,
        );
        albumScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await _tapVisible(tester, find.byKey(const ValueKey('destination-favorite')));
        expect(backend.favoriteDestinationCalls.last, (id: 'alb-double', liked: true));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        expect(find.byType(AlbumDirectoryPage), findsOneWidget);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // Artists indexed directory + bucket filter + detail.
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('library-open-artists')),
          ensureVisible: true,
        );
        expect(find.byType(ArtistDirectoryPage), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey(('artist-index', 'L'))));
        expect(find.byKey(const ValueKey(('artist-row', 'art-lina'))), findsOneWidget);
        expect(find.byKey(const ValueKey(('artist-row', 'art-romy'))), findsNothing);
        await _tapVisible(tester, find.byKey(const ValueKey(('artist-row', 'art-lina'))));
        expect(find.byType(DestinationDetail), findsOneWidget);
        await _tapVisible(
          tester,
          find.ancestor(of: find.text('Sillage'), matching: find.byType(TrackMediaRow)),
          ensureVisible: true,
          settle: false,
        );
        expect(backend.commands.last.mediaId, 'tr-1');
        _expectExclusiveOrigin(backend.commands.last, parentId: 'art-lina');
        await _pausePlayback(tester, backend);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // --- L6: Playlists grid/list, duplicate occurrences, exclusive playlistId & stale rename ---
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('library-open-playlists')),
          ensureVisible: true,
        );
        expect(find.byType(PlaylistDirectoryPage), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('playlist-view-list')));
        await _tapVisible(tester, find.byKey(const ValueKey(('playlist-row', 'pl-evening'))));
        expect(find.byType(PlaylistDetail), findsOneWidget);
        // Duplicate occurrences of tr-2 at indices 0 and 2.
        expect(find.byKey(const ValueKey(('playlist-occurrence', 'tr-2', 0))), findsOneWidget);
        expect(find.byKey(const ValueKey(('playlist-occurrence', 'tr-2', 1))), findsOneWidget);

        await _tapVisible(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey(('playlist-occurrence', 'tr-2', 1))),
            matching: find.byType(TrackMediaRow),
          ),
          ensureVisible: true,
          settle: false,
        );
        expect(backend.commands.last.action, PlaybackAction.start);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last, playlistId: 'pl-evening');
        await _pausePlayback(tester, backend);

        // Toggling favorite on occurrence 0 updates the canonical track like across both occurrences.
        final occ0Heart = find.descendant(
          of: find.byKey(const ValueKey(('playlist-occurrence', 'tr-2', 0))),
          matching: find.byType(IconButton),
        );
        await _tapVisible(tester, occ0Heart, ensureVisible: true);
        expect(backend.commands.last.action, PlaybackAction.favorite);
        expect(backend.commands.last.mediaId, 'tr-2');
        _expectExclusiveOrigin(backend.commands.last, playlistId: 'pl-evening');
        expect(backend.tracksById['tr-2']!.liked, isFalse);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey(('playlist-occurrence', 'tr-2', 1))),
            matching: find.byIcon(Icons.favorite_border_rounded),
          ),
          findsOneWidget,
        );
        await _tapVisible(tester, occ0Heart, ensureVisible: true);
        expect(backend.tracksById['tr-2']!.liked, isTrue);

        // Enter edit mode, verify stale rename is rejected atomically and surfaces notice.
        final plScroll = tester.state<ScrollableState>(
          find.descendant(of: find.byType(PlaylistDetail), matching: find.byType(Scrollable)).first,
        );
        plScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await _tapVisible(tester, find.byKey(const ValueKey('playlist-edit-button')));
        expect(find.byKey(const ValueKey('playlist-reorder-list')), findsOneWidget);
        backend.forceStaleNextPlaylistEdit = true;
        await _tapVisible(tester, find.byKey(const ValueKey('playlist-rename-button')));
        await tester.enterText(find.byType(TextField), 'Night Stroll');
        await tester.pumpAndSettle();
        await _tapVisible(tester, find.text(fr ? 'Enregistrer' : 'Save'));
        expect(find.byKey(const ValueKey('playlist-detail-notice')), findsOneWidget);
        expect(backend.playlists.first.title, 'Evening Walk');

        // Exit edit mode, then playlist detail, then playlist directory.
        await _tapVisible(tester, find.byKey(const ValueKey('top-bar-playlist-done')));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // --- L7: Local files (watched folders, revoked state, folder detail & individual origin) ---
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('library-open-local-files')),
          ensureVisible: true,
        );
        expect(find.byType(LocalFilesPage), findsOneWidget);
        expect(find.byKey(const ValueKey(('local-folder-row', 'fld-flac'))), findsOneWidget);
        expect(find.byKey(const ValueKey(('local-folder-row', 'fld-sd'))), findsOneWidget);
        expect(find.byKey(const ValueKey(('local-folder-row-regrant', 'fld-sd'))), findsOneWidget);

        // Play individual import -> exclusive localOrigin: ''.
        final braiseRow = find.ancestor(
          of: find.text('Braise'),
          matching: find.byType(TrackMediaRow),
        );
        await _tapVisible(tester, braiseRow, ensureVisible: true, settle: false);
        expect(backend.commands.last.mediaId, 'tr-5');
        _expectExclusiveOrigin(backend.commands.last, localOrigin: '');
        await _pausePlayback(tester, backend);

        // Open watched folder detail -> rescan & play track with exclusive localOrigin: 'fld-flac'.
        await _tapVisible(
          tester,
          find.byKey(const ValueKey(('local-folder-row', 'fld-flac'))),
          ensureVisible: true,
        );
        expect(find.byType(LocalFolderDetailPage), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('local-folder-top-rescan')));
        expect(backend.rescannedFolders, ['fld-flac']);
        await _tapVisible(
          tester,
          find.ancestor(of: find.text('Altitude'), matching: find.byType(TrackMediaRow)),
          ensureVisible: true,
          settle: false,
        );
        expect(backend.commands.last.mediaId, 'tr-3');
        _expectExclusiveOrigin(backend.commands.last, localOrigin: 'fld-flac');
        await _pausePlayback(tester, backend);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // --- L8: Shared Downloads + cross-universe route identity ---
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('library-open-downloads')),
          ensureVisible: true,
        );
        expect(find.byType(DownloadsPage), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} downloads');
        _expectPersistentMiniPlayer(tester, '${cfg.label} downloads');
        // Transfers collapsible above playable copies; Music copy stamps downloadId.
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-toggle')));
        await _tapVisible(
          tester,
          find.byKey(const ValueKey(('downloads-copy-play', 'dl-copy-music'))),
          ensureVisible: true,
          settle: false,
        );
        expect(backend.commands.last.action, PlaybackAction.start);
        expect(backend.commands.last.mediaId, 'tr-4');
        _expectExclusiveOrigin(backend.commands.last, downloadId: 'dl-copy-music');
        await _pausePlayback(tester, backend);
        // Non-music copies never expose play or favorite controls.
        expect(find.byKey(const ValueKey(('downloads-copy-play', 'dl-copy-video'))), findsNothing);
        expect(find.byKey(const ValueKey(('downloads-copy-play', 'dl-copy-book'))), findsNothing);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

        // Switch universes: Video Library -> open shared Downloads -> Back -> Video Library preserved.
        final universeButtons = find.descendant(
          of: find.byType(UniverseSelector),
          matching: find.byType(TextButton),
        );
        await _tapVisible(tester, universeButtons.at(1));
        expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);
        _expectPersistentMiniPlayer(tester, '${cfg.label} video library');
        await _tapVisible(tester, find.byKey(const ValueKey('video-library-open-downloads')));
        expect(find.byType(DownloadsPage), findsOneWidget);
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);

        // Books Library -> Music Library preserves hub + active mini-player track.
        await _tapVisible(tester, universeButtons.at(2));
        expect(find.byKey(const ValueKey('books-library-open-downloads')), findsOneWidget);
        await _tapVisible(tester, universeButtons.at(0));
        expect(find.byKey(const ValueKey('library-open-downloads')), findsOneWidget);
        _expectPersistentMiniPlayer(tester, '${cfg.label} back to music hub');
        expect(backend.activeTrack.id, 'tr-4');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'large collection deep scroll, bounded paging, in-flight refresh races, and disconnect/reattach',
    (tester) async {
      final mounted = await _mountShell(
        tester,
        dark: false,
        locale: const Locale('en'),
        buildBackend: (events) => _buildLargeBackend(events, count: 120),
      );
      final backend = mounted.backend;
      final events = mounted.events;

      await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));

      // 1. Deep scroll + paging on Liked tracks (120 tracks -> >80 loaded).
      await _tapVisible(tester, find.text('Liked tracks'));
      expect(find.text('120 tracks'), findsOneWidget);
      for (var page = 0; page < 2; page++) {
        await tester.dragUntilVisible(
          find.text('Show more'),
          find.byType(Scrollable).first,
          const Offset(0, -600),
        );
        await _tapVisible(tester, find.text('Show more'));
      }
      // Track 085 (on page 3) is now reachable via deep scroll.
      await tester.dragUntilVisible(
        find.text('Track 085'),
        find.byType(Scrollable).first,
        const Offset(0, -600),
      );
      expect(find.text('Track 085'), findsOneWidget);
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // 2. Large Playlist detail deep scroll + deterministic in-flight revision bump race.
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-playlists')),
        ensureVisible: true,
      );
      await _tapVisible(tester, find.byKey(const ValueKey(('playlist-card', 'big-pl-0'))));
      expect(find.byType(PlaylistDetail), findsOneWidget);
      // Load page 2 (>40 tracks) via lazy scroll pagination and scroll deeply into page 2.
      final plScrollable = find
          .descendant(of: find.byType(PlaylistDetail), matching: find.byType(Scrollable))
          .first;
      await tester.dragUntilVisible(find.text('Track 060'), plScrollable, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.text('Track 060'), findsOneWidget);
      final offsetBeforeRefresh = tester.state<ScrollableState>(plScrollable).position.pixels;
      expect(offsetBeforeRefresh, greaterThan(500));

      // Gate next playlistPage request, trigger external revision bump while refresh is in flight,
      // then bump revision AGAIN before releasing the first gate to simulate expired in-flight read.
      final staleGate = _PageGate();
      backend.gates['playlistPage'] = staleGate;
      backend.emitPlayer(bumpRevision: true);
      await tester.pump();
      await staleGate.waitForRequest(tester);

      // Supersede with a newer revision while the earlier read is paused in flight.
      backend.playlists.first.title = 'Large Mix (Synced)';
      backend.playlists.first.versionSeq++;
      backend.emitPlayer(bumpRevision: true);
      await tester.pump();

      // Release the paused expired read -> must return [null] and never flash an error.
      staleGate.release.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('playlist-retry')), findsNothing);
      expect(find.byType(PlaylistDetail), findsOneWidget);
      // Scroll anchor preserved near deep position after bounded refresh!
      final offsetAfterRefresh = tester.state<ScrollableState>(plScrollable).position.pixels;
      expect(offsetAfterRefresh, greaterThan(400));

      // 3. Disconnect & reattach while on deep PlaylistDetail -> route preserved and reloads cleanly.
      events.add(Connection(ready: false));
      backend.emitPlayer(attachLibrary: false);
      await tester.pumpAndSettle();
      expect(find.byType(PlaylistDetail), findsOneWidget);

      events.add(Connection(ready: true));
      backend.emitPlayer(bumpRevision: true, attachLibrary: true);
      await tester.pumpAndSettle();
      expect(find.byType(PlaylistDetail), findsOneWidget);
      expect(find.byKey(const ValueKey('playlist-retry')), findsNothing);
      _expectPersistentMiniPlayer(tester, 'PlaylistDetail after reattach');

      // 4. Tab switch away & back during an in-flight AlbumDetail read.
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-albums')),
        ensureVisible: true,
      );
      final detailGate = _PageGate();
      backend.gates['detailPage'] = detailGate;
      await tester.tap(find.byKey(const ValueKey(('album-card', 'big-alb-000'))));
      await tester.pump();
      await detailGate.waitForRequest(tester);

      // Switch to Home tab while detailPage is paused in flight, then release stale reply.
      await _tapVisible(tester, find.byIcon(Icons.home_outlined));
      detailGate.release.complete();
      await tester.pumpAndSettle();

      // Return to Library -> DestinationDetail resumes cleanly without duplicate items or errors.
      await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.byKey(const ValueKey('destination-retry')), findsNothing);
      expect(
        find.descendant(of: find.byType(DestinationDetail), matching: find.text('Track 000')),
        findsOneWidget,
      );

      // 5. Large Downloads copies deep scroll + bounded refresh under revision bump.
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-downloads')),
        ensureVisible: true,
      );
      final dlScrollable = find
          .descendant(of: find.byType(DownloadsPage), matching: find.byType(Scrollable))
          .first;
      await tester.dragUntilVisible(
        find.byKey(const ValueKey(('downloads-copy-row', 'big-dl-060'))),
        dlScrollable,
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(('downloads-copy-row', 'big-dl-060'))), findsOneWidget);
      final dlOffsetBefore = tester.state<ScrollableState>(dlScrollable).position.pixels;
      expect(dlOffsetBefore, greaterThan(500));

      final dlGate = _PageGate();
      backend.gates['offlinePage'] = dlGate;
      backend.emitPlayer(bumpRevision: true);
      await tester.pump();
      await dlGate.waitForRequest(tester);
      dlGate.release.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('downloads-copies-retry')), findsNothing);
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(tester.state<ScrollableState>(dlScrollable).position.pixels, greaterThan(400));

      // Every recorded Pigeon page call across the entire large run obeyed 1 <= limit <= 100.
      expect(backend.pageLimits, isNotEmpty);
      for (final req in backend.pageLimits) {
        expect(req.offset, greaterThanOrEqualTo(0));
        expect(req.limit, inInclusiveRange(1, 100));
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final cfg in _themeLocales) {
    testWidgets('reduced motion, narrow 320dp at 1.65x text scale across L3-L8 (${cfg.label})', (
      tester,
    ) async {
      final fr = cfg.locale.languageCode == 'fr';
      await _mountShell(
        tester,
        dark: cfg.dark,
        locale: cfg.locale,
        size: const Size(320, 640),
        textScale: 1.65,
        disableAnimations: true,
      );

      // Reduced motion tab switch settles on first frame without exceptions.
      await tester.tap(find.byIcon(Icons.library_books_outlined));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      _expectPersistentMiniPlayer(tester, '320dp hub');
      _expectMinTouchTarget(
        tester,
        find.byKey(const ValueKey('library-open-downloads')),
        '320dp Downloads hub row',
      );

      // Verify instant reduced-motion mini-player open & Back collapse.
      await tester.tap(find.byKey(const ValueKey('sheet-drag')));
      await tester.pump();
      expect(find.byKey(const ValueKey('sheet-handle')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // Walk key L3-L8 destinations at 320x640 1.65x under reduced motion.
      // L3 Liked tracks
      await _tapVisible(
        tester,
        find.text(fr ? 'Titres aimés' : 'Liked tracks'),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp liked');
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // L4 My Top 50
      await _tapVisible(tester, find.text(fr ? 'Mon Top 50' : 'My Top 50'), ensureVisible: true);
      _expectSingleTopBarBack(tester, '320dp top50');
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // L5 Albums + multi-disc detail
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-albums')),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp albums');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey(('album-card', 'alb-double'))),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp album detail');
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // L6 Playlists + detail
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-playlists')),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp playlists');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey(('playlist-card', 'pl-evening'))),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp playlist detail');
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // L7 Local files
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-local-files')),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp local files');
      await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));

      // L8 Downloads + inline remove confirmation stays above mini-player at 320x640 1.65x.
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('library-open-downloads')),
        ensureVisible: true,
      );
      _expectSingleTopBarBack(tester, '320dp downloads');
      await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-toggle')));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey(('downloads-remove', 'dl-copy-music'))),
        ensureVisible: true,
      );
      expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
      final confirmRect = tester.getRect(find.byKey(const ValueKey('downloads-remove-confirm')));
      final miniRect = tester.getRect(find.byKey(const ValueKey('sheet-drag')));
      expect(confirmRect.bottom, lessThanOrEqualTo(miniRect.top + 0.5));
      expect(tester.takeException(), isNull);
    });
  }

  for (final cfg in _themeLocales) {
    testWidgets(
      'expanded 900x760 layout and live compact-to-expanded resize preserve route and mini-player (${cfg.label})',
      (tester) async {
        final mounted = await _mountShell(
          tester,
          dark: cfg.dark,
          locale: cfg.locale,
          size: const Size(900, 760),
        );
        final backend = mounted.backend;

        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        _expectPersistentMiniPlayer(tester, '${cfg.label} 900x760 hub');

        // Open Albums at expanded width and enter multi-disc detail.
        await _tapVisible(tester, find.byKey(const ValueKey('library-open-albums')));
        expect(find.byType(AlbumDirectoryPage), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey(('album-card', 'alb-double'))));
        expect(find.byType(DestinationDetail), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} 900x760 album detail');

        // Cross breakpoint live: 900x760 -> 390x844 -> 900x760 while detail & mini-player stay active.
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(find.text('Double Horizon'), findsWidgets);
        _expectPersistentMiniPlayer(tester, '${cfg.label} resized 390x844 album detail');
        expect(backend.activeTrack.id, 'tr-1');

        tester.view.physicalSize = const Size(900, 760);
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsOneWidget);
        _expectPersistentMiniPlayer(tester, '${cfg.label} resized back 900x760 album detail');
        expect(backend.activeTrack.id, 'tr-1');

        // Return to hub and check Downloads at expanded 900x760.
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        await _tapVisible(tester, find.byIcon(Icons.arrow_back_rounded));
        await _tapVisible(tester, find.byKey(const ValueKey('library-open-downloads')));
        expect(find.byType(DownloadsPage), findsOneWidget);
        _expectSingleTopBarBack(tester, '${cfg.label} 900x760 downloads');
        _expectPersistentMiniPlayer(tester, '${cfg.label} 900x760 downloads');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
