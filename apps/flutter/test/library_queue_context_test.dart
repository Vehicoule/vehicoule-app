import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

Track _track(String id, {int? discNumber}) =>
    Track(id: id, title: 'Track $id', artist: 'Artist', liked: false, discNumber: discNumber);

TrackActions _actions({void Function(Track)? onPlay}) => TrackActions(
  current: null,
  playing: false,
  playbackIdentity: 'queue-context-test',
  play: (track) =>
      () => onPlay?.call(track),
  favorite: (track) => null,
);

Widget _wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(Brightness.light),
  locale: const Locale('en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  builder: (context, inner) => DefaultAssetBundle(bundle: ArtworkBundle(), child: inner!),
  home: Scaffold(body: child),
);

class _PlaylistLibrary extends MusicLibrary {
  _PlaylistLibrary(this.tracks) : super(PlaybackApi());

  final List<Track> tracks;

  @override
  Future<PlaylistPage?> playlistPage(MusicReader reader, String id, int offset, int limit) async {
    return PlaylistPage(
      playlist: MusicPlaylist(id: id, title: 'Playlist', version: 'v1', count: tracks.length),
      tracks: tracks.skip(offset).take(limit).toList(),
    );
  }
}

void main() {
  test('scope without a contextual callback preserves the original command', () async {
    final library = MusicLibrary(PlaybackApi())..attach(4);
    addTearDown(library.dispose);
    final reader = library.value!;
    final track = _track('a');
    final calls = <(PlaybackAction, Track)>[];
    final scope = MusicLibraryScope(
      notifier: library,
      command: (reader, action, track) async {
        calls.add((action, track));
        return true;
      },
      child: const SizedBox.shrink(),
    );

    expect(await scope.commandInContext(reader, PlaybackAction.start, track, ['a', 'b']), isTrue);
    expect(calls, [(PlaybackAction.start, track)]);
    expect(() => queueContextSuffix([track], 1), throwsArgumentError);
  });

  testWidgets('album row sends its exact duplicate occurrence and a 51-ID bounded suffix', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(500, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final tracks = [
      _track('a'),
      _track('b'),
      _track('a'),
      _track('c'),
      _track('a'),
      for (var i = 5; i < 60; i++) _track('t$i'),
    ];
    final basePlayed = <String>[];
    List<String>? context;
    Track? tapped;

    await tester.pumpWidget(
      _wrap(
        DestinationDetail(
          destination: MusicDestination(id: 'album', title: 'Album', artist: false, liked: false),
          tracks: tracks,
          actions: _actions(onPlay: (track) => basePlayed.add(track.id)),
          onPlayWithContext: (track, queueIds) {
            tapped = track;
            context = List<String>.of(queueIds);
          },
          header: 72,
          scroll: scroll,
          onFavorite: null,
          onLoadMore: null,
          loading: false,
          failed: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey(('a', 1))));
    await tester.pump();

    expect(tapped, same(tracks[2]));
    expect(context, ['a', 'c', 'a', for (var i = 5; i < 53; i++) 't$i']);
    expect(context, hasLength(51));
    expect(basePlayed, isEmpty);
  });

  testWidgets('album suffix follows displayed order across disc groups', (tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    List<String>? context;

    await tester.pumpWidget(
      _wrap(
        DestinationDetail(
          destination: MusicDestination(id: 'album', title: 'Album', artist: false, liked: false),
          tracks: [
            _track('a', discNumber: 1),
            _track('x', discNumber: 2),
            _track('b', discNumber: 1),
            _track('a', discNumber: 2),
          ],
          actions: _actions(),
          onPlayWithContext: (track, queueIds) => context = queueIds,
          header: 72,
          scroll: scroll,
          discs: const [1, 2],
          onFavorite: null,
          onLoadMore: null,
          loading: false,
          failed: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('b')));
    await tester.pump();

    expect(context, ['b', 'x', 'a']);
  });

  testWidgets('playlist row sends the tapped duplicate occurrence with playlist identity', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(500, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tracks = [_track('a'), _track('b'), _track('a'), _track('c'), _track('a')];
    final library = _PlaylistLibrary(tracks)..attach(1);
    addTearDown(library.dispose);
    var fallbackCalls = 0;
    List<String>? context;
    Track? tapped;

    await tester.pumpWidget(
      _wrap(
        MusicLibraryScope(
          notifier: library,
          command: (reader, action, track) async {
            fallbackCalls++;
            return true;
          },
          commandWithContext: (reader, action, track, queueIds) async {
            tapped = track;
            context = List<String>.of(queueIds);
            return true;
          },
          child: PlaylistDetail(
            playlistId: 'pl',
            header: 72,
            actions: _actions(),
            isActive: () => true,
            onBack: () {},
            onDeleted: () {},
            builder: (page, bar) => page,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey(('playlist-occurrence', 'a', 1))));
    await tester.pumpAndSettle();

    expect(fallbackCalls, 0);
    expect(tapped?.id, 'a');
    expect(tapped?.playlistId, 'pl');
    expect(context, ['a', 'c', 'a']);
  });
}
