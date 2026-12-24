import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/search/search_controller.dart';
import 'package:vehicoule/search/search_hit_tile.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

// ─── Fixtures ───

SearchHitItem _localHit({
  String id = 'local-1',
  String title = 'Local Track',
  SearchKind kind = SearchKind.tracks,
  String artists = 'Local Artist',
  String album = 'Local Album',
  String? artworkAsset,
}) => SearchHitItem(
  id: id,
  providerId: '',
  pluginId: '',
  providerName: '',
  kind: kind,
  title: title,
  artists: artists,
  album: album,
  durationMs: 213000,
  artworkAsset: artworkAsset,
  isLocal: true,
);

SearchHitItem _remoteHit({
  String id = 'remote-1',
  String title = 'Remote Track',
  SearchKind kind = SearchKind.tracks,
}) => SearchHitItem(
  id: id,
  providerId: 'prov-1',
  pluginId: 'plugin-a',
  providerName: 'StreamCo',
  kind: kind,
  title: title,
  artists: 'Remote Artist',
  album: 'Remote Album',
  durationMs: 180000,
);

class _FakeSearchBackend implements SearchBackend {
  SearchResponse Function(String query, SearchKind kind)? unifiedResponder;
  SearchResponse Function(String query, SearchKind kind)? localResponder;

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async {
    final responder = unifiedResponder;
    if (responder != null) return responder(query, kind);
    return SearchResponse(query: query);
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    final responder = localResponder;
    if (responder != null) return responder(query, kind);
    return SearchResponse(query: query);
  }

  @override
  Future<void> cancelSearch() async {}

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) async =>
      SaveSearchHitResult(savedId: 'saved-${hit.id}');
}

Widget _wrapPage(
  UnifiedSearchController controller, {
  ValueChanged<SearchHitItem>? onPlayLocal,
  ValueChanged<SearchHitItem>? onOpenLocal,
  ValueChanged<SearchHitItem>? onPlayRemote,
  ValueChanged<SearchHitItem>? onOpenRemote,
}) {
  return MaterialApp(
    theme: playerTheme(Brightness.light),
    locale: const Locale('en'),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('fr')],
    home: SearchPage(
      controller: controller,
      onBack: () {},
      onPlayLocal: onPlayLocal,
      onOpenLocal: onOpenLocal,
      onPlayRemote: onPlayRemote,
      onOpenRemote: onOpenRemote,
    ),
  );
}

Widget _wrapTile(
  SearchHitItem hit,
  UnifiedSearchController controller, {
  ValueChanged<SearchHitItem>? onPlayLocal,
  ValueChanged<SearchHitItem>? onOpenLocal,
  ValueChanged<SearchHitItem>? onPlayRemote,
  ValueChanged<SearchHitItem>? onOpenRemote,
}) {
  return MaterialApp(
    theme: playerTheme(Brightness.light),
    locale: const Locale('en'),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('fr')],
    home: Scaffold(
      body: SearchHitTile(
        hit: hit,
        controller: controller,
        onPlayLocal: onPlayLocal,
        onOpenLocal: onOpenLocal,
        onPlayRemote: onPlayRemote,
        onOpenRemote: onOpenRemote,
      ),
    ),
  );
}

// ─── LibraryFlow host for openLocalSearchHit tests ───

class _StubLibraryApi extends PlaybackApi {
  _StubLibraryApi({required this.albums, required this.artists, required this.tracksByParent});

  final List<MusicDestination> albums;
  final List<MusicDestination> artists;
  final Map<String, List<Track>> tracksByParent;

  @override
  Future<MusicPage> musicPage(int revision, int offset, int limit) async => MusicPage(
    tracks: const [],
    overview: MusicOverview(
      savedTracks: 10,
      likedTracks: 0,
      hasHistory: false,
      hasAlbums: albums.isNotEmpty,
      hasArtists: artists.isNotEmpty,
    ),
  );

  @override
  Future<DirectoryPage> directoryPage(
    int revision,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) async {
    final source = artists ? this.artists : albums;
    final filtered = favoritesOnly ? source.where((d) => d.liked).toList() : source;
    return DirectoryPage(items: filtered.skip(offset).take(limit).toList());
  }

  @override
  Future<MusicPage> detailPage(int revision, String parentId, int offset, int limit) async {
    final tracks = tracksByParent[parentId] ?? const <Track>[];
    return MusicPage(tracks: tracks.skip(offset).take(limit).toList());
  }
}

class _LibraryFlowHost extends StatefulWidget {
  const _LibraryFlowHost({required this.library, required this.flowKey, this.active = true});

  final MusicLibrary library;
  final GlobalKey<LibraryFlowState> flowKey;
  final bool active;

  @override
  State<_LibraryFlowHost> createState() => _LibraryFlowHostState();
}

class _LibraryFlowHostState extends State<_LibraryFlowHost> {
  @override
  Widget build(BuildContext context) {
    return MusicLibraryScope(
      notifier: widget.library,
      command: (reader, action, track) async => true,
      child: LibraryFlow(
        key: widget.flowKey,
        header: 72,
        isActive: () => widget.active,
        tracks: const [],
        actions: TrackActions(
          current: null,
          playing: false,
          playbackIdentity: ('test', null, false),
          play: (_) => null,
          favorite: (_) => null,
        ),
        builder: (page, bar) => Stack(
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
                    color: shellChromeColors(Theme.of(context).colorScheme).capsuleSolid,
                    child: TopBarIconButton(
                      chrome: shellChromeColors(Theme.of(context).colorScheme),
                      tooltip: 'Back',
                      icon: Icons.arrow_back_rounded,
                      onPressed: bar.onBack,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Widget _wrapLibraryHost(Widget child) => MaterialApp(
  theme: playerTheme(Brightness.light),
  locale: const Locale('en'),
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  supportedLocales: const [Locale('en'), Locale('fr')],
  home: Scaffold(body: child),
);

// ─── Tests ───

void main() {
  group('SearchHitTile onOpenLocal', () {
    testWidgets('local album tap triggers onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(
        _wrapTile(
          _localHit(kind: SearchKind.albums, title: 'Local Album'),
          controller,
          onOpenLocal: (hit) => opened = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Album'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.albums);
      expect(opened!.title, 'Local Album');
    });

    testWidgets('local artist tap triggers onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(
        _wrapTile(
          _localHit(kind: SearchKind.artists, title: 'Local Artist'),
          controller,
          onOpenLocal: (hit) => opened = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Artist'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.artists);
    });

    testWidgets('local playlist tap triggers onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(
        _wrapTile(
          _localHit(kind: SearchKind.playlists, title: 'Local Playlist'),
          controller,
          onOpenLocal: (hit) => opened = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Playlist'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.playlists);
    });

    testWidgets('local track tap triggers onPlayLocal, not onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? played;
      SearchHitItem? opened;
      await tester.pumpWidget(
        _wrapTile(
          _localHit(kind: SearchKind.tracks, title: 'Local Track'),
          controller,
          onPlayLocal: (hit) => played = hit,
          onOpenLocal: (hit) => opened = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Track'));
      await tester.pumpAndSettle();

      expect(played, isNotNull);
      expect(opened, isNull);
    });

    testWidgets('local album without onOpenLocal is not tappable', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _wrapTile(_localHit(kind: SearchKind.albums, title: 'Local Album'), controller),
      );
      await tester.pumpAndSettle();

      final tile = tester.widget<SearchHitTile>(find.byType(SearchHitTile));
      expect(tile.onOpenLocal, isNull);
      // The InkWell should have no onTap when no callback is provided.
      final inkWell = tester.widget<InkWell>(find.byType(InkWell));
      expect(inkWell.onTap, isNull);
    });

    testWidgets('remote album tap still triggers onOpenRemote, not onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? openedLocal;
      SearchHitItem? openedRemote;
      await tester.pumpWidget(
        _wrapTile(
          _remoteHit(kind: SearchKind.albums, title: 'Remote Album'),
          controller,
          onOpenLocal: (hit) => openedLocal = hit,
          onOpenRemote: (hit) => openedRemote = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remote Album'));
      await tester.pumpAndSettle();

      expect(openedLocal, isNull);
      expect(openedRemote, isNotNull);
      expect(openedRemote!.kind, SearchKind.albums);
    });

    testWidgets('remote track tap still triggers onPlayRemote', (tester) async {
      final backend = _FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? played;
      await tester.pumpWidget(
        _wrapTile(
          _remoteHit(kind: SearchKind.tracks, title: 'Remote Track'),
          controller,
          onPlayRemote: (hit) => played = hit,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remote Track'));
      await tester.pumpAndSettle();

      expect(played, isNotNull);
      expect(played!.kind, SearchKind.tracks);
    });
  });

  group('SearchPage onOpenLocal', () {
    testWidgets('local album hit tap passes through onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: [_localHit(kind: SearchKind.albums, title: 'Local Album')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(_wrapPage(controller, onOpenLocal: (hit) => opened = hit));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Album'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.albums);
    });

    testWidgets('local artist hit tap passes through onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: [_localHit(kind: SearchKind.artists, title: 'Local Artist')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(_wrapPage(controller, onOpenLocal: (hit) => opened = hit));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Artist'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.artists);
    });

    testWidgets('local playlist hit tap passes through onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: [_localHit(kind: SearchKind.playlists, title: 'Local Playlist')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? opened;
      await tester.pumpWidget(_wrapPage(controller, onOpenLocal: (hit) => opened = hit));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Playlist'));
      await tester.pumpAndSettle();

      expect(opened, isNotNull);
      expect(opened!.kind, SearchKind.playlists);
    });

    testWidgets('local track hit still uses onPlayLocal, not onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: [_localHit(kind: SearchKind.tracks, title: 'Local Track')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? played;
      SearchHitItem? opened;
      await tester.pumpWidget(
        _wrapPage(
          controller,
          onPlayLocal: (hit) => played = hit,
          onOpenLocal: (hit) => opened = hit,
        ),
      );
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Track'));
      await tester.pumpAndSettle();

      expect(played, isNotNull);
      expect(opened, isNull);
    });

    testWidgets('remote hits are unaffected by onOpenLocal', (tester) async {
      final backend = _FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        remoteHits: [_remoteHit(kind: SearchKind.albums, title: 'Remote Album')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      SearchHitItem? openedLocal;
      SearchHitItem? openedRemote;
      await tester.pumpWidget(
        _wrapPage(
          controller,
          onOpenLocal: (hit) => openedLocal = hit,
          onOpenRemote: (hit) => openedRemote = hit,
        ),
      );
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remote Album'));
      await tester.pumpAndSettle();

      expect(openedLocal, isNull);
      expect(openedRemote, isNotNull);
    });
  });

  group('LibraryFlowState.openLocalSearchHit', () {
    testWidgets('returns false for non-local hits', (tester) async {
      final api = _StubLibraryApi(albums: [], artists: [], tracksByParent: {});
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final remoteHit = _remoteHit(kind: SearchKind.albums);
      expect(state.openLocalSearchHit(remoteHit), isFalse);
    });

    testWidgets('returns false for local track hits', (tester) async {
      final api = _StubLibraryApi(albums: [], artists: [], tracksByParent: {});
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final trackHit = _localHit(kind: SearchKind.tracks);
      expect(state.openLocalSearchHit(trackHit), isFalse);
    });

    testWidgets('returns false when flow is inactive', (tester) async {
      final api = _StubLibraryApi(albums: [], artists: [], tracksByParent: {});
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey, active: false)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final albumHit = _localHit(kind: SearchKind.albums, id: 'album-1');
      expect(state.openLocalSearchHit(albumHit), isFalse);
    });

    testWidgets('album hit opens album detail navigation', (tester) async {
      final album = MusicDestination(
        id: 'album-1',
        title: 'Test Album',
        artist: false,
        liked: false,
        subtitle: 'Test Artist',
      );
      final api = _StubLibraryApi(
        albums: [album],
        artists: [],
        tracksByParent: {
          'album-1': [Track(id: 't1', title: 'Track 1', artist: 'Test Artist', liked: false)],
        },
      );
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final albumHit = _localHit(
        kind: SearchKind.albums,
        id: 'album-1',
        title: 'Test Album',
        artists: 'Test Artist',
      );
      final handled = state.openLocalSearchHit(albumHit);
      await tester.pumpAndSettle();

      expect(handled, isTrue);
      // The detail page should be visible with the album title.
      expect(find.text('Test Album'), findsWidgets);
    });

    testWidgets('artist hit opens artist detail navigation', (tester) async {
      final artist = MusicDestination(
        id: 'artist-1',
        title: 'Test Artist',
        artist: true,
        liked: false,
      );
      final api = _StubLibraryApi(
        albums: [],
        artists: [artist],
        tracksByParent: {
          'artist-1': [Track(id: 't1', title: 'Track 1', artist: 'Test Artist', liked: false)],
        },
      );
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final artistHit = _localHit(kind: SearchKind.artists, id: 'artist-1', title: 'Test Artist');
      final handled = state.openLocalSearchHit(artistHit);
      await tester.pumpAndSettle();

      expect(handled, isTrue);
      expect(find.text('Test Artist'), findsWidgets);
    });

    testWidgets('playlist hit opens the selected playlist by ID', (tester) async {
      final api = _StubLibraryApi(albums: [], artists: [], tracksByParent: {});
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final playlistHit = _localHit(
        kind: SearchKind.playlists,
        id: 'playlist-1',
        title: 'Test Playlist',
      );
      final handled = state.openLocalSearchHit(playlistHit);
      await tester.pumpAndSettle();

      expect(handled, isTrue);
      expect(tester.widget<PlaylistDetail>(find.byType(PlaylistDetail)).playlistId, 'playlist-1');
    });

    testWidgets('returns false when reader is not attached', (tester) async {
      final api = _StubLibraryApi(albums: [], artists: [], tracksByParent: {});
      final library = MusicLibrary(api);
      addTearDown(library.dispose);
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        _wrapLibraryHost(_LibraryFlowHost(library: library, flowKey: flowKey)),
      );
      // Do NOT call library.attach() — reader stays null.
      await tester.pumpAndSettle();

      final state = flowKey.currentState!;
      final albumHit = _localHit(kind: SearchKind.albums, id: 'album-1');
      expect(state.openLocalSearchHit(albumHit), isFalse);
    });
  });
}
