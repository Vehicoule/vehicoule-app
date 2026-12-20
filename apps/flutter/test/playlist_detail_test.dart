import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _playlistPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage';
const _candidatesChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistCandidates';
const _shuffleChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.shufflePlaylist';
const _editChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist';

Track _track(
  String id,
  String title, {
  String artist = 'Lina Mora',
  bool liked = false,
  String? playlistId,
}) => Track(id: id, title: title, artist: artist, liked: liked, playlistId: playlistId);

/// Deterministic fake playlist backend wired over the real Pigeon channels.
class _FakePlaylistHost {
  _FakePlaylistHost({
    required this.library,
    required this.playlistId,
    required this._title,
    required List<Track> tracks,
    required this.candidates,
  }) : _tracks = List<Track>.of(tracks);

  final MusicLibrary library;
  final String playlistId;
  final List<Track> candidates;
  bool bumpRevisionOnEdit = true;

  String _title;
  String _version = 'v1';
  int _versionSeq = 1;
  int _revision = 1;
  bool _deleted = false;
  final List<Track> _tracks;

  PlaybackProblem? pageProblem;
  PlaybackProblem? candidateProblem;
  PlaybackProblem? editProblem;
  Completer<void>? shuffleGate;
  Completer<void>? editGate;
  Track? Function(String id, String? excluded)? shuffleOverride;

  final List<PlaylistEdit> edits = [];
  final List<({int revision, String id, String? excluded})> shuffles = [];
  final List<({int revision, int offset, int limit})> pageCalls = [];
  final List<({int revision, int offset, int limit})> candidateCalls = [];

  int get revision => _revision;
  String get version => _version;
  String get title => _title;
  List<Track> get tracks => List.unmodifiable(_tracks);

  String _nextVersion() => 'v${++_versionSeq}';

  void attachInitial() {
    library.attach(_revision);
  }

  /// Mutates backend state externally and emits a new library revision.
  void externalEdit({String? title, List<Track>? tracks, bool bumpPlaylistVersion = true}) {
    if (title != null) _title = title;
    if (tracks != null) {
      _tracks
        ..clear()
        ..addAll(tracks);
    }
    if (bumpPlaylistVersion) _version = _nextVersion();
    _revision++;
    library.attach(_revision);
  }

  void externalDelete() {
    _deleted = true;
    _revision++;
    library.attach(_revision);
  }

  void install(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = PlaybackApi.pigeonChannelCodec;

    messenger.setMockMessageHandler(_playlistPageChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final rev = args[0]! as int;
      final id = args[1]! as String;
      final offset = args[2]! as int;
      final limit = args[3]! as int;
      pageCalls.add((revision: rev, offset: offset, limit: limit));
      if (rev != _revision) return codec.encodeMessage([null]);
      if (pageProblem != null) {
        return codec.encodeMessage([PlaylistPage(tracks: [], problem: pageProblem)]);
      }
      if (_deleted || id != playlistId) {
        return codec.encodeMessage([
          PlaylistPage(tracks: [], problem: PlaybackProblem.unavailable),
        ]);
      }
      final slice = offset >= _tracks.length
          ? <Track>[]
          : _tracks.sublist(offset, (offset + limit).clamp(0, _tracks.length));
      final playlist = MusicPlaylist(
        id: playlistId,
        title: _title,
        version: _version,
        count: _tracks.length,
      );
      return codec.encodeMessage([PlaylistPage(playlist: playlist, tracks: slice)]);
    });

    messenger.setMockMessageHandler(_candidatesChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final rev = args[0]! as int;
      final offset = args[1]! as int;
      final limit = args[2]! as int;
      candidateCalls.add((revision: rev, offset: offset, limit: limit));
      if (rev != _revision) return codec.encodeMessage([null]);
      if (candidateProblem != null) {
        return codec.encodeMessage([MusicPage(tracks: [], problem: candidateProblem)]);
      }
      final slice = offset >= candidates.length
          ? <Track>[]
          : candidates.sublist(offset, (offset + limit).clamp(0, candidates.length));
      return codec.encodeMessage([MusicPage(tracks: slice)]);
    });

    messenger.setMockMessageHandler(_shuffleChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final rev = args[0]! as int;
      final id = args[1]! as String;
      final excluded = args[2] as String?;
      shuffles.add((revision: rev, id: id, excluded: excluded));
      if (shuffleGate != null) await shuffleGate!.future;
      if (rev != _revision) return codec.encodeMessage([null]);
      if (_deleted || id != playlistId) {
        return codec.encodeMessage([MusicPage(tracks: [])]);
      }
      final picked = shuffleOverride != null
          ? shuffleOverride!(id, excluded)
          : _tracks.where((t) => t.id != excluded).firstOrNull;
      return codec.encodeMessage([
        MusicPage(tracks: picked == null ? [] : [picked]),
      ]);
    });

    messenger.setMockMessageHandler(_editChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final edit = args[1]! as PlaylistEdit;
      edits.add(edit);
      if (editGate != null) await editGate!.future;
      if (editProblem != null) {
        return codec.encodeMessage([PlaylistResult(stale: false, problem: editProblem)]);
      }
      if (_deleted || edit.id != playlistId) {
        return codec.encodeMessage([PlaylistResult(stale: true)]);
      }
      if (edit.version != _version) {
        return codec.encodeMessage([PlaylistResult(stale: true)]);
      }

      switch (edit.action) {
        case PlaylistAction.create:
          return codec.encodeMessage([PlaylistResult(stale: false, id: playlistId)]);
        case PlaylistAction.rename:
          _title = edit.title!.trim();
          _version = _nextVersion();
        case PlaylistAction.append:
          final found = candidates.firstWhere(
            (t) => t.id == edit.trackId,
            orElse: () => _track(edit.trackId!, edit.trackId!),
          );
          _tracks.add(found);
          _version = _nextVersion();
        case PlaylistAction.remove:
          final pos = edit.position!;
          if (pos < 0 || pos >= _tracks.length) {
            return codec.encodeMessage([PlaylistResult(stale: true)]);
          }
          _tracks.removeAt(pos);
          _version = _nextVersion();
        case PlaylistAction.move:
          final pos = edit.position!;
          final target = edit.target!;
          if (pos < 0 || pos >= _tracks.length || target < 0 || target >= _tracks.length) {
            return codec.encodeMessage([PlaylistResult(stale: true)]);
          }
          final item = _tracks.removeAt(pos);
          _tracks.insert(target, item);
          _version = _nextVersion();
        case PlaylistAction.delete:
          _deleted = true;
          _tracks.clear();
          _version = _nextVersion();
      }

      if (bumpRevisionOnEdit) {
        _revision++;
        library.attach(_revision);
      }
      return codec.encodeMessage([PlaylistResult(stale: false, id: playlistId)]);
    });

    addTearDown(() {
      messenger.setMockMessageHandler(_playlistPageChannel, null);
      messenger.setMockMessageHandler(_candidatesChannel, null);
      messenger.setMockMessageHandler(_shuffleChannel, null);
      messenger.setMockMessageHandler(_editChannel, null);
    });
  }
}

class _DetailHost extends StatefulWidget {
  const _DetailHost({
    required this.detailKey,
    required this.library,
    required this.playlistId,
    required this.onCommand,
    required this.onBack,
    required this.onDeleted,
    this.current,
    this.playing = false,
    this.active = true,
    this.isActiveOverride,
    this.locale = const Locale('en'),
    this.brightness = Brightness.light,
    this.textScale = 1.0,
  });

  final GlobalKey<PlaylistDetailState> detailKey;
  final MusicLibrary library;
  final String playlistId;
  final Future<bool> Function(MusicReader, PlaybackAction, Track) onCommand;
  final VoidCallback onBack;
  final VoidCallback onDeleted;
  final Track? current;
  final bool playing;
  final bool active;
  final bool Function()? isActiveOverride;
  final Locale locale;
  final Brightness brightness;
  final double textScale;

  @override
  State<_DetailHost> createState() => _DetailHostState();
}

class _DetailHostState extends State<_DetailHost> {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      locale: widget.locale,
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(widget.brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(widget.textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: MusicLibraryScope(
          notifier: widget.library,
          command: widget.onCommand,
          child: PlaylistDetail(
            key: widget.detailKey,
            playlistId: widget.playlistId,
            header: 72,
            isActive: widget.isActiveOverride ?? () => widget.active,
            onBack: widget.onBack,
            onDeleted: widget.onDeleted,
            actions: TrackActions(
              current: widget.current,
              playing: widget.playing,
              playbackIdentity: ('playlist-test', widget.current?.id, widget.playing),
              play: (_) => null,
              favorite: (_) => null,
            ),
            builder: (page, bar) {
              return Builder(
                builder: (innerContext) {
                  final s = Strings.of(innerContext);
                  final chrome = shellChromeColors(Theme.of(innerContext).colorScheme);
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      page,
                      if (bar != null)
                        Positioned(
                          top: 8,
                          left: 14,
                          right: 14,
                          child: FloatingTopBar(
                            leading: TopBarCapsule(
                              color: chrome.capsuleSolid,
                              child: TopBarIconButton(
                                key: const ValueKey('top-bar-back'),
                                chrome: chrome,
                                tooltip: s.back,
                                icon: Icons.arrow_back_rounded,
                                onPressed: bar.onBack,
                              ),
                            ),
                            trailing: bar.trailingActions == null || bar.trailingActions!.isEmpty
                                ? null
                                : TopBarCapsule(
                                    color: chrome.capsuleSolid,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (final action in bar.trailingActions!)
                                          TopBarIconButton(
                                            key: action.key,
                                            chrome: chrome,
                                            tooltip: action.tooltip,
                                            icon: action.icon,
                                            actionIdentity: action.actionIdentity,
                                            onPressed: action.onPressed,
                                          ),
                                      ],
                                    ),
                                  ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

void main() {
  testWidgets(
    'duplicates render cleanly, paged candidate picker allows repeated adds, and remove/reorder target exact occurrences',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final candidates = [for (var i = 0; i < 45; i++) _track('c-$i', 'Candidate $i')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-1',
        title: 'Night Drive',
        tracks: [
          _track('c-0', 'Candidate 0'),
          _track('c-1', 'Candidate 1'),
          _track('c-0', 'Candidate 0'),
        ],
        candidates: candidates,
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-1',
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      expect(find.text('Night Drive'), findsOneWidget);
      expect(find.text('3 tracks'), findsOneWidget);
      expect(find.text('Candidate 0'), findsNWidgets(2));
      expect(find.text('Candidate 1'), findsOneWidget);

      // Enter edit mode.
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-drag-handle-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('playlist-add-tracks')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-done-button')), findsNothing);
      expect(find.byKey(const ValueKey('top-bar-playlist-add')), findsOneWidget);
      expect(find.byKey(const ValueKey('top-bar-playlist-done')), findsOneWidget);
      expect(find.byKey(const ValueKey('playlist-remove-2')), findsNothing);

      // Open paged candidate picker from top bar and load second page.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-add')));
      await tester.pumpAndSettle();
      expect(find.text('Candidate 0'), findsOneWidget);
      expect(host.candidateCalls.first.offset, 0);
      expect(host.candidateCalls.first.limit, 41);

      // Add the same track twice in a row (repeated duplicate adds allowed).
      await tester.tap(find.byKey(const ValueKey('playlist-picker-add-c-0')));
      await tester.pumpAndSettle();
      expect(find.text('+1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('playlist-picker-add-c-0')));
      await tester.pumpAndSettle();
      expect(find.text('+2'), findsOneWidget);

      // Load page 2 of candidates and add track from page 2.
      final pickerFeed = find.byKey(const ValueKey('playlist-picker-feed'));
      await tester.dragUntilVisible(
        find.byKey(const ValueKey('playlist-picker-add-c-44')),
        pickerFeed,
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(host.candidateCalls.length, greaterThanOrEqualTo(2));
      await tester.tap(find.byKey(const ValueKey('playlist-picker-add-c-44')));
      await tester.pumpAndSettle();

      // Close picker via pop() back into edit mode.
      expect(detailKey.currentState!.pop(), isTrue);
      await tester.pumpAndSettle();
      expect(host.tracks.map((t) => t.id).toList(), ['c-0', 'c-1', 'c-0', 'c-0', 'c-0', 'c-44']);

      // Remove specifically occurrence at position 2 via row overflow menu (keeps other duplicates).
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-remove-2')));
      await tester.pumpAndSettle();
      expect(host.edits.last.action, PlaylistAction.remove);
      expect(host.edits.last.position, 2);
      expect(host.tracks.map((t) => t.id).toList(), ['c-0', 'c-1', 'c-0', 'c-0', 'c-44']);

      // Accessible Move Down on position 0 -> final target 1 via row overflow menu.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-move-down-0')));
      await tester.pumpAndSettle();
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.position, 0);
      expect(host.edits.last.target, 1);
      expect(host.tracks.map((t) => t.id).toList(), ['c-1', 'c-0', 'c-0', 'c-0', 'c-44']);

      // Accessible Move Up on position 1 -> final target 0 via row overflow menu.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-move-up-1')));
      await tester.pumpAndSettle();
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.position, 1);
      expect(host.edits.last.target, 0);
      expect(host.tracks.map((t) => t.id).toList(), ['c-0', 'c-1', 'c-0', 'c-0', 'c-44']);
    },
  );

  testWidgets(
    'normal scroll never reorders; edit-only drag handle sends final index for both downward and upward moves',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [for (var i = 0; i < 12; i++) _track('t-$i', 'Track $i')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-drag',
        title: 'Studio',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-drag',
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      // View mode has no drag handles and normal scroll causes zero edits.
      expect(find.byKey(const ValueKey('playlist-drag-handle-0')), findsNothing);
      await tester.drag(find.text('Track 0'), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(host.edits, isEmpty);

      // Scroll back to top and enter edit mode.
      await tester.drag(find.byKey(const ValueKey('playlist-detail-feed')), const Offset(0, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      // Dragging on the track title (outside the drag handle) scrolls instead of reordering.
      final scrollable = find.descendant(
        of: find.byKey(const ValueKey('playlist-detail-feed')),
        matching: find.byType(Scrollable),
      );
      final beforeScroll = tester.state<ScrollableState>(scrollable).position.pixels;
      await tester.drag(find.text('Track 1'), const Offset(0, -180));
      await tester.pumpAndSettle();
      final afterScroll = tester.state<ScrollableState>(scrollable).position.pixels;
      expect(afterScroll, greaterThan(beforeScroll));
      expect(host.edits, isEmpty);

      // Scroll back to top so rows 0..3 are visible.
      tester.state<ScrollableState>(scrollable).position.jumpTo(0);
      await tester.pumpAndSettle();

      // Drag handle 0 downward onto row 2 -> final target index must be 2 (not 3).
      final handle0 = find.byKey(const ValueKey('playlist-drag-handle-0'));
      final row2Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-2')));
      final startCenter = tester.getCenter(handle0);
      final downGesture = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 50));
      final downDelta = row2Rect.center.dy - startCenter.dy;
      for (var step = 1; step <= 6; step++) {
        await downGesture.moveTo(Offset(startCenter.dx, startCenter.dy + downDelta * step / 6));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await downGesture.up();
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.position, 0);
      expect(host.edits.last.target, 2);
      expect(host.tracks.take(3).map((t) => t.id).toList(), ['t-1', 't-2', 't-0']);

      // Drag handle 2 upward to row 0 -> final target index must be 0.
      final handle2 = find.byKey(const ValueKey('playlist-drag-handle-2'));
      final row0Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-0')));
      final handle2Center = tester.getCenter(handle2);
      final upGesture = await tester.startGesture(handle2Center);
      await tester.pump(const Duration(milliseconds: 50));
      final upDelta = row0Rect.center.dy - handle2Center.dy;
      for (var step = 1; step <= 6; step++) {
        await upGesture.moveTo(Offset(handle2Center.dx, handle2Center.dy + upDelta * step / 6));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await upGesture.up();
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(2));
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.position, 2);
      expect(host.edits.last.target, 0);
      expect(host.tracks.take(3).map((t) => t.id).toList(), ['t-0', 't-1', 't-2']);
    },
  );

  testWidgets(
    'mid-drag external revision triggers CAS conflict using displayed version, reloads latest, and handles drag cancel',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('t-0', 'Alpha'), _track('t-1', 'Beta'), _track('t-2', 'Gamma')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-cas',
        title: 'CAS List',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-cas',
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      // Start drag while displaying v1.
      final handle0 = find.byKey(const ValueKey('playlist-drag-handle-0'));
      final row2Center = tester.getCenter(find.byKey(const ValueKey('playlist-edit-row-2')));
      final startCenter = tester.getCenter(handle0);
      final drag = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 50));
      await drag.moveTo(Offset(startCenter.dx, row2Center.dy + 20));
      await tester.pump(const Duration(milliseconds: 50));

      // External revision arrives mid-drag updating playlist to v2.
      host.externalEdit(
        title: 'CAS List Remote',
        tracks: [_track('t-9', 'Remote First'), ...tracks],
      );
      await tester.pump();

      // Complete the drop -> must submit displayed v1 and hit conflict!
      await drag.up();
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.version, 'v1');
      expect(find.byKey(const ValueKey('playlist-detail-notice')), findsOneWidget);
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
      // Reloaded latest v2 content is displayed.
      expect(find.text('CAS List Remote'), findsOneWidget);
      expect(find.text('Remote First'), findsOneWidget);

      // Now test canceled drag with mid-drag external revision -> pending refresh flushes cleanly.
      final handle0Again = find.byKey(const ValueKey('playlist-drag-handle-0'));
      final cancelDrag = await tester.startGesture(tester.getCenter(handle0Again));
      await tester.pump(const Duration(milliseconds: 50));
      await cancelDrag.moveBy(const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 50));

      host.externalEdit(title: 'After Cancel Sync');
      await tester.pump();
      await cancelDrag.cancel();
      await tester.pumpAndSettle();

      expect(find.text('After Cancel Sync'), findsOneWidget);
    },
  );

  testWidgets('stale rename surfaces conflict and reloads latest title; valid rename succeeds', (
    tester,
  ) async {
    final library = MusicLibrary(PlaybackApi());
    addTearDown(library.dispose);
    final host = _FakePlaylistHost(
      library: library,
      playlistId: 'pl-ren',
      title: 'Original',
      tracks: [_track('t-1', 'One')],
      candidates: const [],
    )..install(tester);

    final detailKey = GlobalKey<PlaylistDetailState>();
    await tester.pumpWidget(
      _DetailHost(
        detailKey: detailKey,
        library: library,
        playlistId: 'pl-ren',
        onCommand: (_, _, _) async => true,
        onBack: () {},
        onDeleted: () {},
      ),
    );
    host.attachInitial();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('playlist-rename-button')));
    await tester.pumpAndSettle();

    // Blank title shows validation error without sending an edit.
    await tester.enterText(find.byKey(const ValueKey('playlist-rename-input')), '   ');
    await tester.tap(find.byKey(const ValueKey('playlist-rename-save')));
    await tester.pumpAndSettle();
    expect(find.text('Enter a playlist name.'), findsOneWidget);
    expect(host.edits, isEmpty);

    // External rename bumps playlist to v2 while rename panel is open on v1.
    host.externalEdit(title: 'Remote Title');
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('playlist-rename-input')), 'Local Attempt');
    await tester.tap(find.byKey(const ValueKey('playlist-rename-save')));
    await tester.pumpAndSettle();

    expect(host.edits, hasLength(1));
    expect(host.edits.last.version, 'v1');
    expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
    expect(find.text('Remote Title'), findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-rename-panel')), findsNothing);

    // Reopen rename on latest v2 and save -> succeeds.
    await tester.tap(find.byKey(const ValueKey('playlist-rename-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('playlist-rename-input')), 'Final Name');
    await tester.tap(find.byKey(const ValueKey('playlist-rename-save')));
    await tester.pumpAndSettle();

    expect(host.edits.last.version, 'v2');
    expect(host.edits.last.title, 'Final Name');
    expect(find.text('Final Name'), findsOneWidget);
  });

  testWidgets('preserves scroll anchor across external revision bounded refresh', (tester) async {
    final library = MusicLibrary(PlaybackApi());
    addTearDown(library.dispose);
    final tracks = [for (var i = 0; i < 48; i++) _track('t-$i', 'Song $i')];
    final host = _FakePlaylistHost(
      library: library,
      playlistId: 'pl-scroll',
      title: 'Long Mix',
      tracks: tracks,
      candidates: tracks,
    )..install(tester);

    final detailKey = GlobalKey<PlaylistDetailState>();
    await tester.pumpWidget(
      _DetailHost(
        detailKey: detailKey,
        library: library,
        playlistId: 'pl-scroll',
        onCommand: (_, _, _) async => true,
        onBack: () {},
        onDeleted: () {},
      ),
    );
    host.attachInitial();
    await tester.pumpAndSettle();

    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('playlist-detail-feed')),
      matching: find.byType(Scrollable),
    );
    // Scroll deep enough to trigger second page load and settle past 500px.
    await tester.drag(scrollable, const Offset(0, -1800));
    await tester.pumpAndSettle();
    final offsetBefore = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offsetBefore, greaterThan(400));

    // External revision updates a track's like state without changing playlist length.
    final updated = [
      for (final t in tracks) t.id == 't-20' ? _track(t.id, t.title, liked: true) : t,
    ];
    host.externalEdit(tracks: updated, bumpPlaylistVersion: false);
    await tester.pumpAndSettle();

    final offsetAfter = tester.state<ScrollableState>(scrollable).position.pixels;
    expect((offsetAfter - offsetBefore).abs(), lessThan(1.0));
  });

  testWidgets(
    'guarded playback, track favorites, and full shuffle via playlist API fence stale replies',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('t-1', 'First'), _track('t-2', 'Second')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-play',
        title: 'Favorites Mix',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      final commands = <({PlaybackAction action, Track track})>[];
      var commandResult = true;
      var active = true;
      Track? current;
      var playing = false;

      final detailKey = GlobalKey<PlaylistDetailState>();
      Future<void> pumpHost() => tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-play',
          current: current,
          playing: playing,
          active: active,
          onCommand: (_, action, track) async {
            commands.add((action: action, track: track));
            return commandResult;
          },
          onBack: () {},
          onDeleted: () {},
        ),
      );

      await pumpHost();
      host.attachInitial();
      await tester.pumpAndSettle();

      // Row tap starts playback with playlistId attached.
      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      expect(commands, hasLength(1));
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.track.id, 't-2');
      expect(commands.last.track.playlistId, 'pl-play');

      // Top-bar play starts lead track with playlistId attached.
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.track.id, 't-1');
      expect(commands.last.track.playlistId, 'pl-play');

      // Track favorite passes playlistId and shows error banner on failure.
      commandResult = false;
      await tester.tap(find.byTooltip('Add to favorites').first);
      await tester.pumpAndSettle();
      expect(commands.last.action, PlaybackAction.favorite);
      expect(commands.last.track.id, 't-1');
      expect(commands.last.track.playlistId, 'pl-play');
      expect(find.byKey(const ValueKey('playlist-favorite-error')), findsOneWidget);
      commandResult = true;

      // Mark t-1 as playing -> shuffle calls shufflePlaylist with excluded: 't-1'.
      current = _track('t-1', 'First');
      playing = true;
      await pumpHost();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(host.shuffles, hasLength(1));
      expect(host.shuffles.last.id, 'pl-play');
      expect(host.shuffles.last.excluded, 't-1');
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.track.id, 't-2');
      expect(commands.last.track.playlistId, 'pl-play');

      // Stale shuffle reply while tab becomes inactive must be ignored.
      final gate = Completer<void>();
      host.shuffleGate = gate;
      final beforeCount = commands.length;
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump();
      active = false;
      await pumpHost();
      gate.complete();
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands.length, beforeCount);
      host.shuffleGate = null;

      // When all tracks match the currently playing track (duplicates), shuffle is disabled.
      active = true;
      host.externalEdit(tracks: [_track('t-1', 'First'), _track('t-1', 'First')]);
      await pumpHost();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(host.shuffles, hasLength(2)); // unchanged, tap was disabled
    },
  );

  testWidgets(
    'delete confirmation, stale delete conflict, pop() unwinding, and root onBack/onDeleted',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-del',
        title: 'Cleanup',
        tracks: [_track('t-1', 'Track A')],
        candidates: [_track('t-1', 'Track A')],
      )..install(tester);

      var backCalls = 0;
      var deletedCalls = 0;
      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-del',
          onCommand: (_, _, _) async => true,
          onBack: () => backCalls++,
          onDeleted: () => deletedCalls++,
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      // At root, pop() returns false and top-bar back calls onBack.
      expect(detailKey.currentState!.pop(), isFalse);
      await tester.tap(find.byKey(const ValueKey('top-bar-back')));
      await tester.pumpAndSettle();
      expect(backCalls, 1);

      // Enter edit -> open picker via top bar -> pop() unwinds picker -> edit -> root.
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-add-tracks')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-done-button')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-add')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-picker-feed')), findsOneWidget);

      // Top-bar back inside picker pops picker without calling onBack.
      await tester.tap(find.byKey(const ValueKey('top-bar-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-picker-feed')), findsNothing);
      expect(backCalls, 1);

      // Open rename -> pop() closes rename, stays in edit mode.
      await tester.tap(find.byKey(const ValueKey('playlist-rename-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-rename-panel')), findsOneWidget);
      expect(detailKey.currentState!.pop(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-rename-panel')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-delete-button')), findsOneWidget);

      // Open delete confirm -> cancel keeps playlist.
      await tester.tap(find.byKey(const ValueKey('playlist-delete-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-delete-confirm-panel')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('playlist-delete-cancel')));
      await tester.pumpAndSettle();
      expect(deletedCalls, 0);
      expect(host.edits, isEmpty);

      // Open delete confirm on v1, external change bumps to v2 -> stale delete does NOT call onDeleted!
      await tester.tap(find.byKey(const ValueKey('playlist-delete-button')));
      await tester.pumpAndSettle();
      host.externalEdit(title: 'Cleanup v2');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-delete-confirm')));
      await tester.pumpAndSettle();
      expect(deletedCalls, 0);
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);

      // Reopen delete confirm on latest v2 -> confirm calls onDeleted!
      await tester.tap(find.byKey(const ValueKey('playlist-delete-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-delete-confirm')));
      await tester.pumpAndSettle();
      expect(host.edits.last.action, PlaylistAction.delete);
      expect(host.edits.last.version, 'v2');
      expect(deletedCalls, 1);
    },
  );

  testWidgets(
    'adaptive EN/FR, Zinc & Graphite, 320dp + 2.0x text scale, no lower back arrow or redundant All filter',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-fr',
        title: 'Playlist de voyage très longue pour tester le retour à la ligne',
        tracks: [_track('t-1', 'Un titre particulièrement long en français', artist: 'Artiste')],
        candidates: [
          _track('t-1', 'Un titre particulièrement long en français', artist: 'Artiste'),
        ],
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-fr',
          locale: const Locale('fr'),
          brightness: Brightness.dark,
          textScale: 2.0,
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Verify French labels, single top-bar back arrow only, and no redundant "All"/"Tout" filter.
      expect(find.text('1 titre'), findsOneWidget);
      expect(find.text('Modifier'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(find.text('All'), findsNothing);
      expect(find.text('Tout'), findsNothing);

      // Enter edit mode at 320dp + 2.0x text scale: top bar owns Add/Done, content keeps compact Rename/Delete.
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('playlist-add-tracks')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-done-button')), findsNothing);
      expect(find.text('Ajouter des titres'), findsNothing);
      expect(find.text('Terminer'), findsNothing);
      expect(find.text('Renommer'), findsOneWidget);
      expect(find.text('Supprimer'), findsOneWidget);

      final topAdd = find.byKey(const ValueKey('top-bar-playlist-add'));
      final topDone = find.byKey(const ValueKey('top-bar-playlist-done'));
      expect(topAdd, findsOneWidget);
      expect(topDone, findsOneWidget);
      expect(find.byTooltip('Ajouter des titres'), findsOneWidget);
      expect(find.byTooltip('Terminer'), findsOneWidget);
      final addRect = tester.getRect(topAdd);
      final doneRect = tester.getRect(topDone);
      expect(addRect.left, greaterThanOrEqualTo(0));
      expect(doneRect.right, lessThanOrEqualTo(320));
      expect(addRect.width, greaterThanOrEqualTo(48));
      expect(addRect.height, greaterThanOrEqualTo(48));
      expect(doneRect.width, greaterThanOrEqualTo(48));
      expect(doneRect.height, greaterThanOrEqualTo(48));

      // Row overflow menu works cleanly in French at 320dp + 2.0x text scale.
      final rowMenu = find.byKey(const ValueKey('playlist-row-actions-0'));
      await tester.ensureVisible(rowMenu);
      await tester.pumpAndSettle();
      await tester.tap(rowMenu);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Monter'), findsOneWidget);
      expect(find.text('Descendre'), findsOneWidget);
      expect(find.text('Retirer'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-rename-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Renommer la playlist'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('playlist-delete-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Supprimer cette playlist ?'), findsOneWidget);

      await tester.tap(topAdd);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(find.text('All'), findsNothing);
      expect(find.text('Tout'), findsNothing);

      // Switch to Zinc (light) + English and verify empty playlist CTA + external delete handling.
      host.externalEdit(title: 'Empty Mix', tracks: const []);
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-fr',
          locale: const Locale('en'),
          brightness: Brightness.light,
          textScale: 1.5,
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      expect(detailKey.currentState!.pop(), isTrue); // close picker
      await tester.pumpAndSettle();
      expect(detailKey.currentState!.pop(), isTrue); // exit edit mode
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('No tracks in this playlist yet.'), findsOneWidget);
      final emptyCta = find.byKey(const ValueKey('playlist-add-tracks-empty'));
      expect(emptyCta, findsOneWidget);
      await tester.tap(emptyCta);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-picker-feed')), findsOneWidget);
      expect(detailKey.currentState!.pop(), isTrue); // close picker back to empty detail
      await tester.pumpAndSettle();

      // External deletion shows clean not-found state without crashing.
      host.externalDelete();
      await tester.pumpAndSettle();
      expect(find.text('This playlist is no longer available.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'edit mode at 390dp uses compact single rows with overflow menu, subordinate rename/delete, and top-bar done',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [
        _track('t-0', 'Short Track', artist: 'Lina Mora'),
        _track(
          't-1',
          'A Very Long Instrumental Title That Wraps Cleanly Across Two Lines Without Expanding To A Second Action Row',
          artist: 'Orchestre National de la Radio',
        ),
        _track('t-2', 'Final Song', artist: 'Kaito'),
      ];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-390',
        title: 'Road Trip',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-390',
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Top bar provides Add tracks and Done; redundant in-content pills are absent.
      expect(find.byKey(const ValueKey('playlist-add-tracks')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-done-button')), findsNothing);
      expect(find.byTooltip('Add tracks'), findsOneWidget);
      expect(find.byTooltip('Done'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

      // Rename and Delete sit side by side on one compact row with >= 48dp touch targets.
      final renameRect = tester.getRect(find.byKey(const ValueKey('playlist-rename-button')));
      final deleteRect = tester.getRect(find.byKey(const ValueKey('playlist-delete-button')));
      expect(renameRect.height, greaterThanOrEqualTo(48));
      expect(deleteRect.height, greaterThanOrEqualTo(48));
      expect(renameRect.top, deleteRect.top);
      expect(renameRect.right, lessThan(deleteRect.left));

      // Edit rows render on a single compact line (handle, art, metadata, trailing overflow menu).
      final row0Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-0')));
      final handle0Rect = tester.getRect(find.byKey(const ValueKey('playlist-drag-handle-0')));
      final menu0Rect = tester.getRect(find.byKey(const ValueKey('playlist-row-actions-0')));
      expect(row0Rect.height, lessThanOrEqualTo(80));
      expect(handle0Rect.width, greaterThanOrEqualTo(48));
      expect(handle0Rect.height, greaterThanOrEqualTo(48));
      expect(menu0Rect.width, greaterThanOrEqualTo(48));
      expect(menu0Rect.height, greaterThanOrEqualTo(48));
      expect((handle0Rect.center.dy - menu0Rect.center.dy).abs(), lessThanOrEqualTo(1.0));
      expect(find.byKey(const ValueKey('playlist-move-up-0')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-move-down-0')), findsNothing);
      expect(find.byKey(const ValueKey('playlist-remove-0')), findsNothing);

      // Row 0 overflow menu has >= 48dp items and disables Move up on first track.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-0')));
      await tester.pumpAndSettle();
      final up0 = find.byKey(const ValueKey('playlist-move-up-0'));
      final down0 = find.byKey(const ValueKey('playlist-move-down-0'));
      final remove0 = find.byKey(const ValueKey('playlist-remove-0'));
      expect(tester.getSize(up0).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(down0).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(remove0).height, greaterThanOrEqualTo(48));
      expect(tester.widget<PopupMenuItem<dynamic>>(up0).enabled, isFalse);
      expect(tester.widget<PopupMenuItem<dynamic>>(down0).enabled, isTrue);
      expect(tester.widget<PopupMenuItem<dynamic>>(remove0).enabled, isTrue);
      await tester.tap(up0);
      await tester.pumpAndSettle();
      expect(host.edits, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Last row overflow menu disables Move down.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-2')));
      await tester.pumpAndSettle();
      final up2 = find.byKey(const ValueKey('playlist-move-up-2'));
      final down2 = find.byKey(const ValueKey('playlist-move-down-2'));
      expect(tester.widget<PopupMenuItem<dynamic>>(up2).enabled, isTrue);
      expect(tester.widget<PopupMenuItem<dynamic>>(down2).enabled, isFalse);
      await tester.tap(down2);
      await tester.pumpAndSettle();
      expect(host.edits, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Top-bar Done exits edit mode cleanly back to detail view.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-edit-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('playlist-drag-handle-0')), findsNothing);
    },
  );

  testWidgets(
    'stale overflow menu guards CAS version and occurrence identity across external prepend, row unmount, and same-version slot shift',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('t-0', 'Alpha'), _track('t-1', 'Beta'), _track('t-2', 'Gamma')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-stale-menu',
        title: 'Stale Menu',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-stale-menu',
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      // Case A: open menu on row 1 (Beta @ v1), external prepend shifts Alpha into index 1 (v2).
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-1')));
      await tester.pumpAndSettle();
      host.externalEdit(tracks: [_track('t-9', 'Remote First'), ...tracks]);
      await tester.pumpAndSettle();

      // Selecting Remove from the stale menu submits v1 -> CAS conflict, v2 untouched.
      await tester.tap(find.byKey(const ValueKey('playlist-remove-1')));
      await tester.pumpAndSettle();
      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.remove);
      expect(host.edits.last.version, 'v1');
      expect(host.edits.last.position, 1);
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
      expect(host.tracks.map((t) => t.id).toList(), ['t-9', 't-0', 't-1', 't-2']);

      // Case B: open menu on row 3 (Gamma @ v2), external shrink removes rows 1..3 so row 3 unmounts (v3).
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-3')));
      await tester.pumpAndSettle();
      host.externalEdit(tracks: [_track('t-0', 'Alpha')]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Selecting Move Up from the orphaned menu submits v2 -> CAS conflict, v3 untouched, no crash.
      await tester.tap(find.byKey(const ValueKey('playlist-move-up-3')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(host.edits, hasLength(2));
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.version, 'v2');
      expect(host.edits.last.position, 3);
      expect(host.edits.last.target, 2);
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
      expect(host.tracks.map((t) => t.id).toList(), ['t-0']);

      // Case C: defensive occurrence-exact guard when slot track changes without a playlist version bump.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-0')));
      await tester.pumpAndSettle();
      host.externalEdit(tracks: [_track('t-other', 'Replaced')], bumpPlaylistVersion: false);
      await tester.pumpAndSettle();

      final editsBefore = host.edits.length;
      await tester.tap(find.byKey(const ValueKey('playlist-remove-0')));
      await tester.pumpAndSettle();
      expect(host.edits.length, editsBefore);
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
      expect(host.tracks.map((t) => t.id).toList(), ['t-other']);
    },
  );

  testWidgets(
    'overflow menu preserves keyboard activation and screen-reader semantics for all non-drag actions',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        final tracks = [_track('t-0', 'Alpha'), _track('t-1', 'Beta')];
        final host = _FakePlaylistHost(
          library: library,
          playlistId: 'pl-a11y',
          title: 'Accessible List',
          tracks: tracks,
          candidates: tracks,
        )..install(tester);

        final detailKey = GlobalKey<PlaylistDetailState>();
        await tester.pumpWidget(
          _DetailHost(
            detailKey: detailKey,
            library: library,
            playlistId: 'pl-a11y',
            onCommand: (_, _, _) async => true,
            onBack: () {},
            onDeleted: () {},
          ),
        );
        host.attachInitial();
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
        await tester.pumpAndSettle();

        // Verify screen-reader semantics on drag handle and trailing overflow trigger.
        expect(
          tester.getSemantics(find.byKey(const ValueKey('playlist-drag-handle-0'))),
          matchesSemantics(label: 'Drag to reorder Alpha, position 1'),
        );
        expect(find.byTooltip('Track actions for Alpha, position 1'), findsOneWidget);
        expect(
          tester.getSemantics(find.byKey(const ValueKey('playlist-row-actions-0'))),
          matchesSemantics(
            tooltip: 'Track actions for Alpha, position 1',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasExpandedState: true,
            isExpanded: false,
            hasTapAction: true,
            hasFocusAction: true,
            isFocusable: true,
          ),
        );

        // Focus the overflow button and open the menu via keyboard Enter.
        final buttonIcon = find.descendant(
          of: find.byKey(const ValueKey('playlist-row-actions-0')),
          matching: find.byIcon(Icons.more_vert_rounded),
        );
        final focusNode = Focus.of(tester.element(buttonIcon));
        focusNode.requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        final up0 = find.byKey(const ValueKey('playlist-move-up-0'));
        final down0 = find.byKey(const ValueKey('playlist-move-down-0'));
        final remove0 = find.byKey(const ValueKey('playlist-remove-0'));
        expect(up0, findsOneWidget);
        expect(down0, findsOneWidget);
        expect(remove0, findsOneWidget);

        // Verify full descriptive screen-reader labels on every menu item.
        expect(tester.getSemantics(up0).label, 'Move Alpha up');
        expect(tester.getSemantics(down0).label, 'Move Alpha down');
        expect(tester.getSemantics(remove0).label, 'Remove Alpha at position 1');

        // Escape closes the menu without leaving edit mode.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(down0, findsNothing);
        expect(find.byKey(const ValueKey('playlist-drag-handle-0')), findsOneWidget);

        // Reopen via keyboard Space and trigger Move Down via keyboard navigation + Enter.
        focusNode.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(host.edits, hasLength(1));
        expect(host.edits.last.action, PlaylistAction.move);
        expect(host.edits.last.position, 0);
        expect(host.edits.last.target, 1);
        expect(host.tracks.map((t) => t.id).toList(), ['t-1', 't-0']);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'deactivating tab during 200ms drop animation does not optimistically mutate order or mis-target next duplicate edit',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('dup', 'Echo'), _track('mid', 'Bridge'), _track('dup', 'Echo')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-drop-race',
        title: 'Duplicate Race',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      var active = true;
      final detailKey = GlobalKey<PlaylistDetailState>();
      Future<void> pumpHost() => tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-drop-race',
          active: active,
          isActiveOverride: () => active,
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );

      await pumpHost();
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      Future<void> startDragRow0ToRow2AndRelease() async {
        final handle0 = find.byKey(const ValueKey('playlist-drag-handle-0'));
        final row2Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-2')));
        final startCenter = tester.getCenter(handle0);
        final drag = await tester.startGesture(startCenter);
        await tester.pump(const Duration(milliseconds: 50));
        final delta = row2Rect.center.dy - startCenter.dy;
        for (var step = 1; step <= 6; step++) {
          await drag.moveTo(Offset(startCenter.dx, startCenter.dy + delta * step / 6));
          await tester.pump(const Duration(milliseconds: 30));
        }
        await drag.up();
      }

      // Case 1: release drag, then deactivate tab (with widget rebuild) mid-drop animation.
      await startDragRow0ToRow2AndRelease();
      await tester.pump(const Duration(milliseconds: 50));
      expect(host.edits, isEmpty);

      active = false;
      await pumpHost();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(host.edits, isEmpty);
      expect(host.tracks.map((t) => t.id).toList(), ['dup', 'mid', 'dup']);

      // Reactivate tab: displayed order must still match storage [Echo, Bridge, Echo].
      active = true;
      await pumpHost();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Track actions for Echo, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Bridge, position 2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 3'), findsOneWidget);

      // Case 2: exact-frame race where isActive() flips false before didUpdateWidget runs,
      // allowing SliverReorderableList's drop animation to invoke onReorderItem while inactive.
      await startDragRow0ToRow2AndRelease();
      await tester.pump(const Duration(milliseconds: 50));
      active = false;
      // Do NOT call pumpHost() yet so SliverReorderableList finishes its 250ms drop animation
      // and calls _onReorderItem while widget.isActive() is already false.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(host.edits, isEmpty);
      expect(host.tracks.map((t) => t.id).toList(), ['dup', 'mid', 'dup']);

      await pumpHost();
      active = true;
      await pumpHost();
      await tester.pumpAndSettle();

      expect(find.byTooltip('Track actions for Echo, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Bridge, position 2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 3'), findsOneWidget);

      // Next occurrence edit: remove the first duplicate (position 0 -> Echo), NOT Bridge!
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-remove-0')));
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.remove);
      expect(host.edits.last.version, 'v1');
      expect(host.edits.last.position, 0);
      expect(host.tracks.map((t) => t.id).toList(), ['mid', 'dup']);
      expect(find.byTooltip('Track actions for Bridge, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 2'), findsOneWidget);
    },
  );

  testWidgets(
    'deactivating during drop or drag retains pending mid-drag external refresh until reactivation',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('dup', 'Echo'), _track('mid', 'Bridge'), _track('dup', 'Echo')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-drop-pending',
        title: 'Pending Sync',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      var active = true;
      final detailKey = GlobalKey<PlaylistDetailState>();
      Future<void> pumpHost() => tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-drop-pending',
          active: active,
          isActiveOverride: () => active,
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );

      await pumpHost();
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      // Start drag on v1, receive external revision v2 mid-drag, release, then deactivate
      // during the 200ms drop animation.
      final handle0 = find.byKey(const ValueKey('playlist-drag-handle-0'));
      final row2Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-2')));
      final startCenter = tester.getCenter(handle0);
      final drag = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 50));
      final delta = row2Rect.center.dy - startCenter.dy;
      for (var step = 1; step <= 6; step++) {
        await drag.moveTo(Offset(startCenter.dx, startCenter.dy + delta * step / 6));
        await tester.pump(const Duration(milliseconds: 30));
      }

      host.externalEdit(
        title: 'Pending Sync v2',
        tracks: [_track('remote', 'Remote Lead'), ...tracks],
      );
      await tester.pump();

      await drag.up();
      await tester.pump(const Duration(milliseconds: 50));
      active = false;
      await pumpHost();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // No move was submitted while inactive.
      expect(host.edits, isEmpty);
      expect(host.tracks.map((t) => t.id).toList(), ['remote', 'dup', 'mid', 'dup']);

      // Reactivate -> retained pending refresh must reload v2 cleanly.
      active = true;
      await pumpHost();
      await tester.pumpAndSettle();

      expect(find.text('Pending Sync v2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Remote Lead, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Bridge, position 3'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 4'), findsOneWidget);

      // Next occurrence edit removes the trailing duplicate Echo (index 3) at v2.
      await tester.tap(find.byKey(const ValueKey('playlist-row-actions-3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-remove-3')));
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.remove);
      expect(host.edits.last.version, 'v2');
      expect(host.edits.last.position, 3);
      expect(host.tracks.map((t) => t.id).toList(), ['remote', 'dup', 'mid']);

      // Also verify mid-drag external revision + deactivation BEFORE releasing pointer
      // (so cancelPointers() runs while inactive) still retains pending refresh.
      final activeDrag = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('playlist-drag-handle-0'))),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await activeDrag.moveBy(const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 50));

      host.externalEdit(title: 'Synced After Inactive Pointer Cancel');
      await tester.pump();

      active = false;
      await pumpHost();
      await activeDrag.cancel();
      await tester.pumpAndSettle();

      active = true;
      await pumpHost();
      await tester.pumpAndSettle();

      expect(find.text('Synced After Inactive Pointer Cancel'), findsOneWidget);
    },
  );

  testWidgets(
    'cancelled or rejected reorder callbacks never fall back to current version or mutate tracks, while active drop-window CAS conflict is preserved',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final tracks = [_track('dup', 'Echo'), _track('mid', 'Bridge'), _track('dup', 'Echo')];
      final host = _FakePlaylistHost(
        library: library,
        playlistId: 'pl-guards',
        title: 'Guards',
        tracks: tracks,
        candidates: tracks,
      )..install(tester);

      var active = true;
      final detailKey = GlobalKey<PlaylistDetailState>();
      Future<void> pumpHost() => tester.pumpWidget(
        _DetailHost(
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-guards',
          active: active,
          isActiveOverride: () => active,
          onCommand: (_, _, _) async => true,
          onBack: () {},
          onDeleted: () {},
        ),
      );

      await pumpHost();
      host.attachInitial();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();

      // Case A: stray/cancelled onReorderItem after reactivation without an active drag
      // must NOT fall back to _playlist.version or mutate tracks.
      final reorderList = tester.widget<SliverReorderableList>(find.byType(SliverReorderableList));
      reorderList.onReorderItem!(0, 2);
      await tester.pumpAndSettle();

      expect(host.edits, isEmpty);
      expect(find.byTooltip('Track actions for Echo, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Bridge, position 2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 3'), findsOneWidget);

      // Case B: a drag started before another edit begins is rejected by _submitEdit when
      // _mutating is true, with zero optimistic mutation to _tracks.
      final editGate = Completer<void>();
      host.editGate = editGate;
      await tester.tap(find.byKey(const ValueKey('playlist-rename-button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('playlist-rename-input')), 'Guards v2');
      await tester.pump();

      final listBeforeMutating = tester.widget<SliverReorderableList>(
        find.byType(SliverReorderableList),
      );
      listBeforeMutating.onReorderStart?.call(0);

      await tester.tap(find.byKey(const ValueKey('playlist-rename-save')));
      await tester.pump();
      expect(host.edits, hasLength(1));
      expect(host.edits.last.action, PlaylistAction.rename);

      final listWhileMutating = tester.widget<SliverReorderableList>(
        find.byType(SliverReorderableList),
      );
      listWhileMutating.onReorderItem?.call(0, 2);
      await tester.pump();

      // No optimistic mutation occurred and no second edit was submitted.
      expect(host.edits, hasLength(1));
      expect(find.byTooltip('Track actions for Echo, position 1'), findsOneWidget);
      expect(find.byTooltip('Track actions for Bridge, position 2'), findsOneWidget);
      expect(find.byTooltip('Track actions for Echo, position 3'), findsOneWidget);

      editGate.complete();
      host.editGate = null;
      await tester.pumpAndSettle();
      expect(find.text('Guards v2'), findsOneWidget);

      // Case C: active CAS conflict when an external edit arrives during the 200ms drop
      // animation is preserved (submits displayed v2, surfaces conflict, reloads v3).
      final handle0 = find.byKey(const ValueKey('playlist-drag-handle-0'));
      final row2Rect = tester.getRect(find.byKey(const ValueKey('playlist-edit-row-2')));
      final startCenter = tester.getCenter(handle0);
      final drag = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 50));
      final delta = row2Rect.center.dy - startCenter.dy;
      for (var step = 1; step <= 6; step++) {
        await drag.moveTo(Offset(startCenter.dx, startCenter.dy + delta * step / 6));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await drag.up();
      await tester.pump(const Duration(milliseconds: 50));

      // External edit arrives mid-drop animation while tab remains active.
      host.externalEdit(
        title: 'Guards Remote v3',
        tracks: [_track('remote', 'Remote Lead'), ...tracks],
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(host.edits, hasLength(2));
      expect(host.edits.last.action, PlaylistAction.move);
      expect(host.edits.last.version, 'v2');
      expect(find.text('Playlist changed elsewhere. Reloaded latest version.'), findsOneWidget);
      expect(find.text('Guards Remote v3'), findsOneWidget);
      expect(find.byTooltip('Track actions for Remote Lead, position 1'), findsOneWidget);

      // A predicted move can settle back in its original slot after autoscroll.
      // Model Flutter dropping the proxy without an onReorderItem callback.
      final currentList = tester.widget<SliverReorderableList>(find.byType(SliverReorderableList));
      currentList.onReorderStart!(0);
      currentList.onReorderEnd!(3);
      final reads = host.pageCalls.length;
      host.externalEdit(title: 'Settled', tracks: tracks);
      await tester.pumpAndSettle();
      expect(host.pageCalls.length, greaterThan(reads));
      expect(find.text('Settled'), findsOneWidget);
      expect(host.edits, hasLength(2));
    },
  );
}
