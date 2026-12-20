import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'player_test_support.dart';

const _playlistPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage';
const _candidatesChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistCandidates';
const _editChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist';

Track _track(String id, String title, {String artist = 'Lina Mora', String? artworkAsset}) =>
    Track(id: id, title: title, artist: artist, liked: false, artworkAsset: artworkAsset);

class _StoredPlaylist {
  _StoredPlaylist({required this.title, required List<Track> tracks, this.artworkAsset})
    : tracks = List<Track>.of(tracks);

  String title;
  String version = 'v1';
  int versionSeq = 1;
  bool deleted = false;
  String? artworkAsset;
  final List<Track> tracks;

  void bumpVersion() => version = 'v${++versionSeq}';
}

class _FakePlaylistHost {
  _FakePlaylistHost({required this.library, required this.playlists, required this.candidates});

  final MusicLibrary library;
  final Map<String, _StoredPlaylist> playlists;
  final List<Track> candidates;
  int _revision = 1;

  void attachInitial() => library.attach(_revision);

  void detachLibrary() => library.value = null;

  void reattachLibrary() {
    _revision++;
    library.attach(_revision);
  }

  void externalEdit(
    String playlistId, {
    String? title,
    List<Track>? tracks,
    String? artworkAsset,
    bool updateArtwork = false,
  }) {
    final stored = playlists[playlistId]!;
    if (title != null) stored.title = title;
    if (tracks != null) {
      stored.tracks
        ..clear()
        ..addAll(tracks);
    }
    if (updateArtwork) stored.artworkAsset = artworkAsset;
    stored.bumpVersion();
    _revision++;
    library.attach(_revision);
  }

  void externalDelete(String playlistId) {
    playlists[playlistId]!.deleted = true;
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
      if (rev != _revision) return codec.encodeMessage([null]);
      final stored = playlists[id];
      if (stored == null || stored.deleted) {
        return codec.encodeMessage([
          PlaylistPage(tracks: [], problem: PlaybackProblem.unavailable),
        ]);
      }
      final slice = offset >= stored.tracks.length
          ? <Track>[]
          : stored.tracks.sublist(offset, (offset + limit).clamp(0, stored.tracks.length));
      final playlist = MusicPlaylist(
        id: id,
        title: stored.title,
        version: stored.version,
        count: stored.tracks.length,
        artworkAsset: stored.artworkAsset,
      );
      return codec.encodeMessage([PlaylistPage(playlist: playlist, tracks: slice)]);
    });

    messenger.setMockMessageHandler(_candidatesChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final rev = args[0]! as int;
      final offset = args[1]! as int;
      final limit = args[2]! as int;
      if (rev != _revision) return codec.encodeMessage([null]);
      final slice = offset >= candidates.length
          ? <Track>[]
          : candidates.sublist(offset, (offset + limit).clamp(0, candidates.length));
      return codec.encodeMessage([MusicPage(tracks: slice)]);
    });

    messenger.setMockMessageHandler(_editChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      final edit = args[1]! as PlaylistEdit;
      final stored = playlists[edit.id];
      if (stored == null || stored.deleted || edit.version != stored.version) {
        return codec.encodeMessage([PlaylistResult(stale: true)]);
      }

      switch (edit.action) {
        case PlaylistAction.create:
          return codec.encodeMessage([PlaylistResult(stale: false, id: edit.id)]);
        case PlaylistAction.rename:
          stored.title = edit.title!.trim();
          stored.bumpVersion();
        case PlaylistAction.append:
          final found = candidates.firstWhere(
            (t) => t.id == edit.trackId,
            orElse: () => _track(edit.trackId!, edit.trackId!),
          );
          stored.tracks.add(found);
          stored.bumpVersion();
        case PlaylistAction.remove:
          final pos = edit.position!;
          if (pos < 0 || pos >= stored.tracks.length) {
            return codec.encodeMessage([PlaylistResult(stale: true)]);
          }
          stored.tracks.removeAt(pos);
          stored.bumpVersion();
        case PlaylistAction.move:
          final pos = edit.position!;
          final target = edit.target!;
          if (pos < 0 ||
              pos >= stored.tracks.length ||
              target < 0 ||
              target >= stored.tracks.length) {
            return codec.encodeMessage([PlaylistResult(stale: true)]);
          }
          final item = stored.tracks.removeAt(pos);
          stored.tracks.insert(target, item);
          stored.bumpVersion();
        case PlaylistAction.delete:
          stored.deleted = true;
          stored.tracks.clear();
          stored.bumpVersion();
      }

      _revision++;
      library.attach(_revision);
      return codec.encodeMessage([PlaylistResult(stale: false, id: edit.id)]);
    });

    addTearDown(() {
      messenger.setMockMessageHandler(_playlistPageChannel, null);
      messenger.setMockMessageHandler(_candidatesChannel, null);
      messenger.setMockMessageHandler(_editChannel, null);
    });
  }
}

class _ScrollTestHost extends StatefulWidget {
  const _ScrollTestHost({
    super.key,
    required this.detailKey,
    required this.library,
    required this.playlistId,
    this.locale = const Locale('en'),
    this.brightness = Brightness.light,
    this.textScale = 1.0,
  });

  final GlobalKey<PlaylistDetailState> detailKey;
  final MusicLibrary library;
  final String playlistId;
  final Locale locale;
  final Brightness brightness;
  final double textScale;

  @override
  State<_ScrollTestHost> createState() => _ScrollTestHostState();
}

class _ScrollTestHostState extends State<_ScrollTestHost> {
  TopBarSpec? lastBar;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      locale: widget.locale,
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(widget.brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(widget.textScale)),
        child: DefaultAssetBundle(bundle: ArtworkBundle(), child: child!),
      ),
      home: Scaffold(
        body: MusicLibraryScope(
          notifier: widget.library,
          command: (_, _, _) async => true,
          child: PlaylistDetail(
            key: widget.detailKey,
            playlistId: widget.playlistId,
            header: AppSpace.topHeaderClearance,
            isActive: () => true,
            onBack: () {},
            onDeleted: () {},
            actions: TrackActions(
              current: null,
              playing: false,
              playbackIdentity: 'playlist-scroll-test',
              play: (_) => null,
              favorite: (_) => null,
            ),
            builder: (page, bar) {
              lastBar = bar;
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
                          key: const ValueKey('test-floating-top-bar'),
                          top: AppSpace.topChromeOffset,
                          left: AppSpace.gutterMax,
                          right: AppSpace.gutterMax,
                          child: FloatingTopBar(
                            leading: TopBarCapsule(
                              materialKey: const ValueKey('test-leading-capsule'),
                              chrome: chrome,
                              solid: bar.solid,
                              color: bar.solid == null ? chrome.capsuleSolid : null,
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
                                    materialKey: const ValueKey('test-trailing-capsule'),
                                    chrome: chrome,
                                    solid: bar.solid,
                                    color: bar.solid == null ? chrome.capsuleSolid : null,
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

ScrollPosition _feedPosition(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byKey(const ValueKey('playlist-detail-feed')),
    matching: find.byType(Scrollable),
  );
  expect(scrollable, findsOneWidget);
  return tester.state<ScrollableState>(scrollable).position;
}

Future<double> _scrollIntoCompactHeader(WidgetTester tester, {double target = 420.0}) async {
  final pos = _feedPosition(tester);
  final desired = target.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
  pos.jumpTo(desired);
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('playlist-compact-edit')), findsOneWidget);
  return _feedPosition(tester).pixels;
}

void main() {
  testWidgets(
    'scrolled compact edit starts at top below floating top bar, preserves edit offset across picker and edits, and restores detail offset on Done and Back',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final art = playerTracks().first.artworkAsset;
      final tracks = [for (var i = 0; i < 18; i++) _track('t-$i', 'Track $i', artworkAsset: art)];
      final candidates = [
        for (var i = 0; i < 10; i++) _track('c-$i', 'Candidate $i', artworkAsset: art),
      ];
      final host = _FakePlaylistHost(
        library: library,
        playlists: {
          'pl-1': _StoredPlaylist(title: 'Night Drive', tracks: tracks, artworkAsset: art),
        },
        candidates: candidates,
      )..install(tester);

      final hostKey = GlobalKey<_ScrollTestHostState>();
      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _ScrollTestHost(key: hostKey, detailKey: detailKey, library: library, playlistId: 'pl-1'),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      // At top over artwork, floating top bar starts translucent (solid == 0.0).
      final chrome = shellChromeColors(playerTheme(Brightness.light).colorScheme);
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(0.0, 0.01));
      expect(
        tester.widget<Material>(find.byKey(const ValueKey('test-leading-capsule'))).color,
        chrome.capsuleOverHero,
      );

      // Scroll down into the compact header -> top bar turns solid.
      final scrolledDetailOffset = await _scrollIntoCompactHeader(tester, target: 460.0);
      expect(scrolledDetailOffset, greaterThan(300.0));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));
      expect(
        tester.widget<Material>(find.byKey(const ValueKey('test-leading-capsule'))).color,
        chrome.capsuleSolid,
      );

      // Enter edit mode via the real compact edit button.
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();

      // Edit mode always opens at top with SubpageHeaderBar clear below the floating top bar.
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));
      final topBarRect = tester.getRect(find.byKey(const ValueKey('test-floating-top-bar')));
      final editHeaderRect = tester.getRect(find.byType(SubpageHeaderBar));
      expect(editHeaderRect.top, greaterThanOrEqualTo(topBarRect.bottom - 0.5));

      // Scroll edit mode down to an arbitrary offset.
      final editPos = _feedPosition(tester);
      final targetEditOffset = 220.0.clamp(editPos.minScrollExtent, editPos.maxScrollExtent);
      editPos.jumpTo(targetEditOffset);
      await tester.pumpAndSettle();
      final editOffsetBeforePicker = _feedPosition(tester).pixels;
      expect(editOffsetBeforePicker, greaterThan(150.0));

      // Open candidate picker via top-bar add, append a track, then return via Back.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-add')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('playlist-picker-feed')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('playlist-picker-add-c-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('top-bar-back')));
      await tester.pumpAndSettle();

      // Edit offset stays intact after closing picker.
      expect(find.byKey(const ValueKey('playlist-picker-feed')), findsNothing);
      expect(_feedPosition(tester).pixels, closeTo(editOffsetBeforePicker, 1.0));

      // Perform a normal drag-reorder edit while scrolled -> edit offset stays intact.
      final dragHandle = find.byKey(const ValueKey('playlist-drag-handle-4'));
      final targetRow = find.byKey(const ValueKey('playlist-edit-row-5'));
      expect(dragHandle, findsOneWidget);
      expect(targetRow, findsOneWidget);
      final startCenter = tester.getCenter(dragHandle);
      final endCenter = tester.getCenter(targetRow);
      final gesture = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 50));
      final dy = endCenter.dy - startCenter.dy;
      for (var step = 1; step <= 6; step++) {
        await gesture.moveTo(Offset(startCenter.dx, startCenter.dy + dy * step / 6));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(editOffsetBeforePicker, 1.0));

      // External revision / rename while editing also preserves current edit offset.
      host.externalEdit('pl-1', title: 'Night Drive Extended');
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(editOffsetBeforePicker, 1.0));

      // Exit edit via top-bar Done -> restores previous detail scroll offset & solid top bar.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
      await tester.pumpAndSettle();
      expect(find.byType(SubpageHeaderBar), findsNothing);
      expect(_feedPosition(tester).pixels, closeTo(scrolledDetailOffset, 1.0));
      expect(find.byKey(const ValueKey('playlist-compact-edit')), findsOneWidget);
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));

      // Enter edit again from compact header -> starts fresh at 0.0 (not previous edit offset).
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));

      // Scroll edit mode, then exit via top-bar Back -> restores detail offset identically.
      _feedPosition(tester).jumpTo(180.0);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('top-bar-back')));
      await tester.pumpAndSettle();
      expect(find.byType(SubpageHeaderBar), findsNothing);
      expect(_feedPosition(tester).pixels, closeTo(scrolledDetailOffset, 1.0));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));

      // Enter edit once more and exit via programmatic system pop() -> also restores detail offset.
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
      expect(detailKey.currentState!.pop(), isTrue);
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(scrolledDetailOffset, 1.0));
    },
  );

  testWidgets(
    'restores clamped detail offset when playlist shrinks in edit mode and keeps top-bar solidity accurate',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final art = playerTracks().first.artworkAsset;
      final tracks = [for (var i = 0; i < 20; i++) _track('t-$i', 'Song $i', artworkAsset: art)];
      final host = _FakePlaylistHost(
        library: library,
        playlists: {
          'pl-clamp': _StoredPlaylist(title: 'Roadtrip', tracks: tracks, artworkAsset: art),
        },
        candidates: const [],
      )..install(tester);

      final hostKey = GlobalKey<_ScrollTestHostState>();
      final detailKey = GlobalKey<PlaylistDetailState>();
      await tester.pumpWidget(
        _ScrollTestHost(
          key: hostKey,
          detailKey: detailKey,
          library: library,
          playlistId: 'pl-clamp',
        ),
      );
      host.attachInitial();
      await tester.pumpAndSettle();

      // Enter edit from top (offset 0, translucent over photo) -> solid in edit -> translucent again on Done.
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(0.0, 0.01));
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(0.0, 0.01));

      // Scroll deep past what a short list can hold, then enter edit via compact button.
      final deepOffset = await _scrollIntoCompactHeader(tester, target: 900.0);
      expect(deepOffset, greaterThan(500.0));
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));

      // Shrink playlist to 2 tracks while editing -> detail maxScrollExtent will be far below deepOffset.
      host.externalEdit('pl-clamp', tracks: tracks.take(2).toList());
      await tester.pumpAndSettle();

      // Exit edit via top-bar Done -> offset clamps cleanly to the new maxScrollExtent without overflow.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
      await tester.pumpAndSettle();
      final posAfterShrink = _feedPosition(tester);
      expect(posAfterShrink.pixels, lessThanOrEqualTo(posAfterShrink.maxScrollExtent));
      expect(posAfterShrink.pixels, greaterThanOrEqualTo(posAfterShrink.minScrollExtent));
      expect(posAfterShrink.pixels, closeTo(posAfterShrink.maxScrollExtent, 1.0));
      expect(tester.takeException(), isNull);

      // Now empty the playlist completely while editing -> clamps back to 0.0 and top bar returns translucent over photo.
      await tester.tap(find.byKey(const ValueKey('playlist-edit-button')));
      await tester.pumpAndSettle();
      host.externalEdit('pl-clamp', tracks: const []);
      await tester.pumpAndSettle();
      expect(detailKey.currentState!.pop(), isTrue);
      await tester.pumpAndSettle();
      final posEmpty = _feedPosition(tester);
      expect(posEmpty.pixels, closeTo(0.0, 0.5));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(0.0, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow 320dp + 2.0x text scale in Zinc and Graphite opens scrolled compact edit clear below top bar and restores on Done and Back',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final art = playerTracks().first.artworkAsset;
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        final tracks = [
          for (var i = 0; i < 16; i++)
            _track('t-$i', 'Sillage $i', artist: 'Lina Mora', artworkAsset: art),
        ];
        final host = _FakePlaylistHost(
          library: library,
          playlists: {
            'pl-narrow': _StoredPlaylist(
              title: 'Route de nuit & phares bas',
              tracks: tracks,
              artworkAsset: art,
            ),
          },
          candidates: tracks,
        )..install(tester);

        final hostKey = GlobalKey<_ScrollTestHostState>();
        final detailKey = GlobalKey<PlaylistDetailState>();
        await tester.pumpWidget(
          _ScrollTestHost(
            key: hostKey,
            detailKey: detailKey,
            library: library,
            playlistId: 'pl-narrow',
            locale: const Locale('fr'),
            brightness: brightness,
            textScale: 2.0,
          ),
        );
        host.attachInitial();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Scroll down to compact header and tap real compact edit button.
        final savedOffset = await _scrollIntoCompactHeader(tester, target: 420.0);
        expect(savedOffset, greaterThan(200.0));
        await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Edit mode starts at top and edit title sits below the floating top bar.
        expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
        final topBarRect = tester.getRect(find.byKey(const ValueKey('test-floating-top-bar')));
        final headerRect = tester.getRect(find.byType(SubpageHeaderBar));
        expect(
          headerRect.top,
          greaterThanOrEqualTo(topBarRect.bottom - 0.5),
          reason: 'Edit title must not open behind floating top bar in $brightness',
        );

        // Done restores detail offset cleanly.
        await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(_feedPosition(tester).pixels, closeTo(savedOffset, 1.0));
        expect(find.byKey(const ValueKey('playlist-compact-edit')), findsOneWidget);

        // Re-enter via compact edit and exit via Back -> also restores detail offset cleanly.
        await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
        await tester.pumpAndSettle();
        expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
        await tester.tap(find.byKey(const ValueKey('top-bar-back')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(_feedPosition(tester).pixels, closeTo(savedOffset, 1.0));
      }
    },
  );

  testWidgets(
    'resets scroll and saved detail offset across playlistId switch, reader detach/reattach, and external delete',
    (tester) async {
      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      final art = playerTracks().first.artworkAsset;
      final tracksA = [for (var i = 0; i < 18; i++) _track('a-$i', 'Alpha $i', artworkAsset: art)];
      final tracksB = [for (var i = 0; i < 18; i++) _track('b-$i', 'Beta $i', artworkAsset: art)];
      final host = _FakePlaylistHost(
        library: library,
        playlists: {
          'pl-a': _StoredPlaylist(title: 'Playlist A', tracks: tracksA, artworkAsset: art),
          'pl-b': _StoredPlaylist(title: 'Playlist B', tracks: tracksB, artworkAsset: art),
        },
        candidates: const [],
      )..install(tester);

      final hostKey = GlobalKey<_ScrollTestHostState>();
      final detailKey = GlobalKey<PlaylistDetailState>();
      Future<void> pumpPlaylist(String id) => tester.pumpWidget(
        _ScrollTestHost(key: hostKey, detailKey: detailKey, library: library, playlistId: id),
      );

      await pumpPlaylist('pl-a');
      host.attachInitial();
      await tester.pumpAndSettle();

      // Scroll Playlist A deep and enter edit mode so _savedDetailOffset is non-zero.
      await _scrollIntoCompactHeader(tester, target: 460.0);
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      expect(find.byType(SubpageHeaderBar), findsOneWidget);

      // Switch playlistId on the same widget -> resets edit mode & starts Playlist B at top (0.0).
      await pumpPlaylist('pl-b');
      await tester.pumpAndSettle();
      expect(find.byType(SubpageHeaderBar), findsNothing);
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(0.0, 0.01));

      // Scroll Playlist B deep, enter edit, then detach & reattach reader -> saved offset clears cleanly.
      await _scrollIntoCompactHeader(tester, target: 440.0);
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      host.detachLibrary();
      await tester.pumpAndSettle();
      host.reattachLibrary();
      await tester.pumpAndSettle();

      // Exiting edit after detach/reattach must not restore stale pre-detach offset.
      await tester.tap(find.byKey(const ValueKey('top-bar-playlist-done')));
      await tester.pumpAndSettle();
      expect(_feedPosition(tester).pixels, closeTo(0.0, 0.5));

      // Scroll deep, enter edit, then externally delete -> not-found resets edit and solidifies top bar.
      await _scrollIntoCompactHeader(tester, target: 440.0);
      await tester.tap(find.byKey(const ValueKey('playlist-compact-edit')));
      await tester.pumpAndSettle();
      host.externalDelete('pl-b');
      await tester.pumpAndSettle();
      expect(find.text('This playlist is no longer available.'), findsOneWidget);
      expect(hostKey.currentState!.lastBar!.solid!.value, closeTo(1.0, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'hero edit pill uses L5 over-photo white translucent background and white ink in Zinc and Graphite, and tonal surface without artwork',
    (tester) async {
      final art = playerTracks().first.artworkAsset;
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        final host = _FakePlaylistHost(
          library: library,
          playlists: {
            'pl-art': _StoredPlaylist(
              title: 'Route de nuit',
              tracks: [_track('t-1', 'Sillage', artworkAsset: art)],
              artworkAsset: art,
            ),
            'pl-plain': _StoredPlaylist(
              title: 'Sans pochette',
              tracks: [_track('t-2', 'Prelude')],
              artworkAsset: null,
            ),
          },
          candidates: const [],
        )..install(tester);

        final detailKey = GlobalKey<PlaylistDetailState>();
        await tester.pumpWidget(
          _ScrollTestHost(
            detailKey: detailKey,
            library: library,
            playlistId: 'pl-art',
            brightness: brightness,
          ),
        );
        host.attachInitial();
        await tester.pumpAndSettle();

        final pillFinder = find.byKey(const ValueKey('playlist-edit-button'));
        expect(pillFinder, findsOneWidget);
        final overPhotoPill = tester.widget<ExpressivePillButton>(pillFinder);
        expect(overPhotoPill.background, Colors.white.withValues(alpha: 0.22));
        expect(overPhotoPill.foreground, Colors.white);

        final filledButton = tester.widget<FilledButton>(
          find.descendant(of: pillFinder, matching: find.byType(FilledButton)),
        );
        expect(
          filledButton.style?.backgroundColor?.resolve(const <WidgetState>{}),
          Colors.white.withValues(alpha: 0.22),
        );
        expect(filledButton.style?.foregroundColor?.resolve(const <WidgetState>{}), Colors.white);

        // Switch to playlist without artwork -> uses theme surfaceContainerHigh + onSurface.
        await tester.pumpWidget(
          _ScrollTestHost(
            detailKey: detailKey,
            library: library,
            playlistId: 'pl-plain',
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();

        final expectedColors = playerTheme(brightness).colorScheme;
        final plainPill = tester.widget<ExpressivePillButton>(pillFinder);
        expect(plainPill.background, expectedColors.surfaceContainerHigh);
        expect(plainPill.foreground, expectedColors.onSurface);
      }
    },
  );
}
