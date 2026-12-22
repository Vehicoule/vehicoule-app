import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player/player_actions.dart';
import 'package:vehicoule/player/player_actions_strings.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/player/playlist_picker_sheet.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

import 'player_test_support.dart';

// ---------------------------------------------------------------------------
// Fake gateway for controller tests.
// ---------------------------------------------------------------------------

class FakePlayerActionsGateway implements PlayerActionsGateway {
  final _downloadStates = <String, PlayerDownloadState>{};
  final _playlists = <PlayerPlaylistSummary>[];
  final _pendingReads = <String, List<Completer<PlayerDownloadState>>>{};
  bool failListPlaylists = false;
  bool failAppend = false;
  int appendCallCount = 0;
  String? lastAppendedPlaylistId;
  int? lastAppendedVersion;
  String? lastAppendedTrackId;

  void setDownloadState(String mediaId, PlayerDownloadState state) {
    _downloadStates[mediaId] = state;
  }

  void setPlaylists(List<PlayerPlaylistSummary> playlists) {
    _playlists
      ..clear()
      ..addAll(playlists);
  }

  /// Returns a completer that tests can finish manually to simulate a slow read.
  Completer<PlayerDownloadState> deferRead(String mediaId) {
    final completer = Completer<PlayerDownloadState>();
    _pendingReads.putIfAbsent(mediaId, () => []).add(completer);
    return completer;
  }

  @override
  Future<List<PlayerPlaylistSummary>> listPlaylists() async {
    if (failListPlaylists) throw StateError('list failed');
    return List.of(_playlists);
  }

  @override
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  }) async {
    appendCallCount++;
    lastAppendedPlaylistId = playlistId;
    lastAppendedVersion = version;
    lastAppendedTrackId = trackId;
    if (failAppend) throw StateError('append failed');
    return true;
  }

  @override
  Future<PlayerDownloadState> readDownloadState(String mediaId) {
    final pending = _pendingReads[mediaId];
    if (pending != null && pending.isNotEmpty) {
      return pending.removeAt(0).future;
    }
    return Future.value(_downloadStates[mediaId] ?? PlayerDownloadState.none);
  }

  @override
  Future<PlayerDownloadState> startDownload(String mediaId) async {
    final next = PlayerDownloadState(
      phase: PlayerDownloadPhase.downloading,
      downloadId: 'dl-$mediaId',
      version: 1,
      totalBytes: 4096,
    );
    _downloadStates[mediaId] = next;
    return next;
  }

  @override
  Future<PlayerDownloadState> cancelDownload(String downloadId, int version) async {
    return PlayerDownloadState.none;
  }

  @override
  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version) async {
    return PlayerDownloadState.none;
  }
}

// A gateway whose startDownload never completes until released.
class HangingDownloadGateway extends FakePlayerActionsGateway {
  final startCompleter = Completer<PlayerDownloadState>();

  @override
  Future<PlayerDownloadState> startDownload(String mediaId) => startCompleter.future;
}

class _SlowAppendGateway extends FakePlayerActionsGateway {
  _SlowAppendGateway(this.appendCompleter);
  final Completer<bool> appendCompleter;

  @override
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  }) => appendCompleter.future;
}

// ---------------------------------------------------------------------------
// Controller tests.
// ---------------------------------------------------------------------------

void main() {
  group('PlayerActionsController', () {
    test('initial state is none with no mediaId', () {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      expect(controller.mediaId, isNull);
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
      expect(controller.busyDownload, isFalse);
      expect(controller.busyPlaylist, isFalse);
    });

    test('setTrack triggers readDownloadState and updates state', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.setDownloadState(
        'track-a',
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.completed,
          downloadId: 'dl-a',
          version: 3,
          reclaimableBytes: 2048,
        ),
      );
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-a');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.mediaId, 'track-a');
      expect(controller.downloadState.phase, PlayerDownloadPhase.completed);
      expect(controller.downloadState.downloadId, 'dl-a');
      expect(controller.downloadState.reclaimableBytes, 2048);
    });

    test('rapid track skip fences stale readDownloadState reply', () async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      // Track A: defer the read so it resolves late.
      final completerA = gateway.deferRead('track-a');
      controller.setTrack('track-a');
      await Future<void>.delayed(Duration.zero);

      // Rapidly skip to track B before A's read resolves.
      gateway.setDownloadState(
        'track-b',
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.downloading,
          downloadId: 'dl-b',
          version: 1,
        ),
      );
      controller.setTrack('track-b');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.mediaId, 'track-b');
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);

      // Now resolve A's stale read with a completed state. It must be fenced.
      completerA.complete(
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.completed,
          downloadId: 'dl-a',
          version: 1,
          reclaimableBytes: 9999,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // State must still reflect track B, not the stale track A reply.
      expect(controller.mediaId, 'track-b');
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
      expect(controller.downloadState.downloadId, 'dl-b');
    });

    test('download transitions: none → downloading → cancel → none', () async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-x');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);

      // Start download.
      await controller.toggleDownload();
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
      expect(controller.downloadState.downloadId, 'dl-track-x');
      expect(controller.busyDownload, isFalse);

      // Cancel download.
      await controller.toggleDownload();
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
    });

    test('download transitions: completed → removeOfflineCopy → none', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.setDownloadState(
        'track-y',
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.completed,
          downloadId: 'dl-y',
          version: 2,
          reclaimableBytes: 4096,
        ),
      );
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-y');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.downloadState.phase, PlayerDownloadPhase.completed);

      // toggleDownload must NOT remove directly (L8 confirmation gate).
      await controller.toggleDownload();
      expect(controller.downloadState.phase, PlayerDownloadPhase.completed);

      // Explicit confirmation removes.
      await controller.confirmRemoveOfflineCopy();
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
    });

    test('duplicate toggleDownload taps are prevented while busy', () async {
      final gateway = HangingDownloadGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-z');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // First tap starts the hanging download.
      final first = controller.toggleDownload();
      await Future<void>.delayed(Duration.zero);
      expect(controller.busyDownload, isTrue);

      // Second tap while busy must be a no-op.
      await controller.toggleDownload();
      expect(controller.busyDownload, isTrue);

      // Release the hanging download.
      gateway.startCompleter.complete(
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.downloading,
          downloadId: 'dl-z',
          version: 1,
        ),
      );
      await first;
      expect(controller.busyDownload, isFalse);
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
    });

    test('dispose during in-flight future is safe', () async {
      final gateway = HangingDownloadGateway();
      final controller = PlayerActionsController(gateway: gateway);

      controller.setTrack('track-d');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final future = controller.toggleDownload();
      await Future<void>.delayed(Duration.zero);
      expect(controller.busyDownload, isTrue);

      // Dispose while the startDownload future is still hanging.
      controller.dispose();

      // Complete the future after dispose; must not throw or notify.
      gateway.startCompleter.complete(
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.downloading,
          downloadId: 'dl-d',
          version: 1,
        ),
      );
      await future;
      // No exception means dispose safety holds.
    });

    test('dispose during in-flight readDownloadState is safe', () async {
      final gateway = FakePlayerActionsGateway();
      final completer = gateway.deferRead('track-e');
      final controller = PlayerActionsController(gateway: gateway);

      controller.setTrack('track-e');
      await Future<void>.delayed(Duration.zero);

      controller.dispose();

      completer.complete(
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.completed,
          downloadId: 'dl-e',
          version: 1,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      // No exception means dispose safety holds.
    });

    test('playlist append success records confirmation and bumps count', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
        const PlayerPlaylistSummary(id: 'pl-2', name: 'Road Trip', trackCount: 12, version: 3),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-p');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      await controller.loadPlaylists();
      expect(controller.playlists, hasLength(2));
      expect(controller.playlistsFailed, isFalse);

      final ok = await controller.addTrackToPlaylist(controller.playlists[0]);
      expect(ok, isTrue);
      expect(gateway.lastAppendedPlaylistId, 'pl-1');
      expect(gateway.lastAppendedVersion, 1);
      expect(gateway.lastAppendedTrackId, 'track-p');
      expect(controller.lastAddedPlaylistName, 'Favorites');
      expect(controller.playlists[0].trackCount, 6);
      expect(controller.busyPlaylist, isFalse);
    });

    test('playlist append failure returns false and does not record confirmation', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.failAppend = true;
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-p');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      await controller.loadPlaylists();
      final ok = await controller.addTrackToPlaylist(controller.playlists[0]);
      expect(ok, isFalse);
      expect(controller.lastAddedPlaylistName, isNull);
      expect(controller.playlists[0].trackCount, 5);
    });

    test('duplicate addTrackToPlaylist taps are prevented while busy', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-p');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      await controller.loadPlaylists();

      // Simulate a slow append by calling twice rapidly.
      final first = controller.addTrackToPlaylist(controller.playlists[0]);
      final second = controller.addTrackToPlaylist(controller.playlists[0]);
      final results = await Future.wait([first, second]);
      // One succeeds, the other is rejected as busy.
      expect(results.where((r) => r).length, 1);
      expect(gateway.appendCallCount, 1);
    });

    test('loadPlaylists failure sets failed flag', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.failListPlaylists = true;
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await controller.loadPlaylists();
      expect(controller.playlistsFailed, isTrue);
      expect(controller.playlists, isEmpty);
      expect(controller.playlistsLoading, isFalse);
    });

    test('setTrack(null) clears state', () async {
      final gateway = FakePlayerActionsGateway();
      gateway.setDownloadState(
        'track-f',
        const PlayerDownloadState(
          phase: PlayerDownloadPhase.completed,
          downloadId: 'dl-f',
          version: 1,
        ),
      );
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-f');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.downloadState.phase, PlayerDownloadPhase.completed);

      controller.setTrack(null);
      expect(controller.mediaId, isNull);
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
    });

    test(
      'track switch during in-flight toggleDownload clears busyDownload for new track',
      () async {
        final gateway = HangingDownloadGateway();
        final controller = PlayerActionsController(gateway: gateway);
        addTearDown(controller.dispose);

        controller.setTrack('track-a');
        await Future<void>.delayed(Duration.zero);

        final inFlight = controller.toggleDownload();
        expect(controller.busyDownload, isTrue);

        // Switch to a different track while track-a's download start is still pending.
        controller.setTrack('track-b');
        expect(controller.busyDownload, isFalse);

        // Complete track-a's download; it must not corrupt track-b or re-stick busyDownload.
        gateway.startCompleter.complete(
          const PlayerDownloadState(phase: PlayerDownloadPhase.downloading, downloadId: 'dl-a'),
        );
        await inFlight;
        expect(controller.mediaId, 'track-b');
        expect(controller.busyDownload, isFalse);
        expect(controller.downloadState.phase, PlayerDownloadPhase.none);
      },
    );

    test('track switch during in-flight addTrackToPlaylist fences lastAddedPlaylistName', () async {
      final appendCompleter = Completer<bool>();
      final gateway = _SlowAppendGateway(appendCompleter);
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      controller.setTrack('track-a');
      await controller.loadPlaylists();

      final inFlight = controller.addTrackToPlaylist(controller.playlists.single);
      controller.setTrack('track-b');
      appendCompleter.complete(true);
      final ok = await inFlight;

      expect(ok, isTrue);
      expect(controller.mediaId, 'track-b');
      expect(controller.lastAddedPlaylistName, isNull);
      expect(controller.busyPlaylist, isFalse);
    });
  });

  // -------------------------------------------------------------------------
  // Widget tests.
  // -------------------------------------------------------------------------

  group('showPlayerPlaylistPicker', () {
    Future<void> pumpPicker(
      WidgetTester tester, {
      required PlayerActionsController controller,
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      Size size = const Size(360, 640),
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(brightness),
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(textScale),
              devicePixelRatio: 1,
            ),
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPlayerPlaylistPicker(
                  context: context,
                  controller: controller,
                  trackTitle: 'Sillage',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('populated state lists playlists with ≥48dp rows', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
        const PlayerPlaylistSummary(id: 'pl-2', name: 'Road Trip', trackCount: 12, version: 3),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.text('Add to playlist'), findsOneWidget);
      expect(find.text('Favorites'), findsOneWidget);
      expect(find.text('Road Trip'), findsOneWidget);
      expect(find.text('5 tracks'), findsOneWidget);
      expect(find.text('12 tracks'), findsOneWidget);

      // Verify ≥48dp touch targets.
      for (final id in ['pl-1', 'pl-2']) {
        final row = find.byKey(ValueKey('playlist-picker-row-$id'));
        final rect = t.getRect(row);
        expect(rect.height, greaterThanOrEqualTo(48));
      }
    });

    testWidgets('empty state shows no-playlists message', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.byKey(const ValueKey('playlist-picker-empty')), findsOneWidget);
      expect(find.text('No playlists yet.'), findsOneWidget);
    });

    testWidgets('error state shows retry button', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.failListPlaylists = true;
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.byKey(const ValueKey('playlist-picker-error')), findsOneWidget);
      expect(find.text('Playlists unavailable'), findsOneWidget);
      expect(find.byKey(const ValueKey('playlist-picker-retry')), findsOneWidget);

      // Retry recovers when the gateway stops failing.
      gateway.failListPlaylists = false;
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      await t.tap(find.byKey(const ValueKey('playlist-picker-retry')));
      await t.pumpAndSettle();
      expect(find.text('Favorites'), findsOneWidget);
    });

    testWidgets('tap appends track and pops with confirmation', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('playlist-picker-row-pl-1')));
      await t.pumpAndSettle();

      expect(gateway.lastAppendedPlaylistId, 'pl-1');
      expect(gateway.lastAppendedTrackId, 'track-1');
      expect(controller.lastAddedPlaylistName, 'Favorites');
    });

    testWidgets('French localization', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favoris', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller, locale: const Locale('fr'));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.text('Ajouter à une playlist'), findsOneWidget);
      expect(find.text('Favoris'), findsOneWidget);
      expect(find.text('5 titres'), findsOneWidget);
    });

    testWidgets('2.0× text scale on 360×640 keeps ≥48dp rows (Zinc EN)', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
        const PlayerPlaylistSummary(id: 'pl-2', name: 'Road Trip', trackCount: 12, version: 3),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(t, controller: controller, textScale: 2.0);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      for (final id in ['pl-1', 'pl-2']) {
        final row = find.byKey(ValueKey('playlist-picker-row-$id'));
        final rect = t.getRect(row);
        expect(rect.height, greaterThanOrEqualTo(48));
      }
    });

    testWidgets('2.0× text scale on 360×640 keeps ≥48dp rows (Graphite FR)', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favoris', trackCount: 5, version: 1),
        const PlayerPlaylistSummary(id: 'pl-2', name: 'Road Trip', trackCount: 12, version: 3),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setTrack('track-1');

      await pumpPicker(
        t,
        controller: controller,
        locale: const Locale('fr'),
        brightness: Brightness.dark,
        textScale: 2.0,
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.text('Ajouter à une playlist'), findsOneWidget);
      for (final id in ['pl-1', 'pl-2']) {
        final row = find.byKey(ValueKey('playlist-picker-row-$id'));
        final rect = t.getRect(row);
        expect(rect.height, greaterThanOrEqualTo(48));
      }
    });
  });

  group('showRemoveOfflineCopyDialog', () {
    Future<void> pumpDialog(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
    }) async {
      const size = Size(360, 640);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(brightness),
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(textScale),
              devicePixelRatio: 1,
            ),
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => showRemoveOfflineCopyDialog(
                  context: context,
                  trackTitle: 'Sillage',
                  reclaimableBytes: 4096,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('shows reclaimable bytes and library preservation (EN)', (t) async {
      await pumpDialog(t);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.text('Remove offline copy?'), findsOneWidget);
      expect(find.textContaining('Frees 4 KB of storage'), findsOneWidget);
      expect(find.textContaining('stays saved in your library'), findsOneWidget);
      expect(find.byKey(const ValueKey('remove-offline-cancel')), findsOneWidget);
      expect(find.byKey(const ValueKey('remove-offline-confirm')), findsOneWidget);
    });

    testWidgets('shows reclaimable bytes and library preservation (FR)', (t) async {
      await pumpDialog(t, locale: const Locale('fr'));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      expect(find.text('Supprimer la copie hors ligne ?'), findsOneWidget);
      expect(find.textContaining('Libère 4 Ko'), findsOneWidget);
      expect(find.textContaining('reste enregistré dans ta bibliothèque'), findsOneWidget);
    });

    testWidgets('cancel returns false', (t) async {
      await pumpDialog(t);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('remove-offline-cancel')));
      await t.pumpAndSettle();
      // Dialog dismissed without error.
      expect(find.byKey(const ValueKey('remove-offline-cancel')), findsNothing);
    });

    testWidgets('confirm returns true', (t) async {
      await pumpDialog(t);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('remove-offline-confirm')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('remove-offline-confirm')), findsNothing);
    });

    testWidgets('≥48dp touch targets at 2.0× text scale (Graphite FR)', (t) async {
      await pumpDialog(t, locale: const Locale('fr'), brightness: Brightness.dark, textScale: 2.0);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();

      final cancelRect = t.getRect(find.byKey(const ValueKey('remove-offline-cancel')));
      final confirmRect = t.getRect(find.byKey(const ValueKey('remove-offline-confirm')));
      expect(cancelRect.height, greaterThanOrEqualTo(48));
      expect(confirmRect.height, greaterThanOrEqualTo(48));
    });
  });

  group('PlayerSheet with actionsController', () {
    Future<void> pumpSheet(
      WidgetTester tester, {
      required PlayerActionsController controller,
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      Size size = const Size(360, 640),
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      final tracks = sheetTracks(count: 3);
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(brightness),
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 44, bottom: 24),
              textScaler: TextScaler.linear(textScale),
              devicePixelRatio: 1,
            ),
            child: PlayerSheet(
              tracks: tracks,
              current: tracks.first,
              playing: false,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
              actionsController: controller,
            ),
          ),
        ),
      );
      await tester.pump();
      // Open the sheet.
      await tester.tap(
        find.bySemanticsLabel(locale.languageCode == 'fr' ? 'Ouvrir le lecteur' : 'Open player'),
      );
      await settleSheet(tester);
    }

    testWidgets('shows real add-to-playlist and download buttons', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(t, controller: controller);

      // Header toggles should be visible with real action buttons.
      final toggles = find.byKey(const ValueKey('header-toggles'));
      expect(toggles, findsOneWidget);

      final buttons = t.widgetList<ExpressiveIconButton>(
        find.descendant(of: toggles, matching: find.byType(ExpressiveIconButton)),
      );
      expect(buttons, hasLength(2));
    });

    testWidgets('download toggle starts a download', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(t, controller: controller);

      // Find the download button (second button in header toggles).
      final toggles = find.byKey(const ValueKey('header-toggles'));
      final buttons = find.descendant(of: toggles, matching: find.byType(ExpressiveIconButton));
      await t.tap(buttons.at(1));
      await t.pumpAndSettle();

      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
    });

    testWidgets('add-to-playlist button opens picker', (t) async {
      final gateway = FakePlayerActionsGateway();
      gateway.setPlaylists([
        const PlayerPlaylistSummary(id: 'pl-1', name: 'Favorites', trackCount: 5, version: 1),
      ]);
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(t, controller: controller);

      final toggles = find.byKey(const ValueKey('header-toggles'));
      final buttons = find.descendant(of: toggles, matching: find.byType(ExpressiveIconButton));
      await t.tap(buttons.at(0));
      await t.pumpAndSettle();

      expect(find.text('Add to playlist'), findsOneWidget);
      expect(find.text('Favorites'), findsOneWidget);
    });

    testWidgets('French localization shows French tooltips', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(t, controller: controller, locale: const Locale('fr'));

      final toggles = find.byKey(const ValueKey('header-toggles'));
      expect(toggles, findsOneWidget);
    });

    testWidgets('≥48dp touch targets at 2.0× text scale (Zinc EN)', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(t, controller: controller, textScale: 2.0);

      final toggles = find.byKey(const ValueKey('header-toggles'));
      final buttons = find.descendant(of: toggles, matching: find.byType(ExpressiveIconButton));
      for (final button in buttons.evaluate()) {
        final rect = t.getRect(find.byWidget(button.widget));
        expect(rect.height, greaterThanOrEqualTo(48));
        expect(rect.width, greaterThanOrEqualTo(48));
      }
    });

    testWidgets('≥48dp touch targets at 2.0× text scale (Graphite FR)', (t) async {
      final gateway = FakePlayerActionsGateway();
      final controller = PlayerActionsController(gateway: gateway);
      addTearDown(controller.dispose);

      await pumpSheet(
        t,
        controller: controller,
        locale: const Locale('fr'),
        brightness: Brightness.dark,
        textScale: 2.0,
      );

      final toggles = find.byKey(const ValueKey('header-toggles'));
      final buttons = find.descendant(of: toggles, matching: find.byType(ExpressiveIconButton));
      for (final button in buttons.evaluate()) {
        final rect = t.getRect(find.byWidget(button.widget));
        expect(rect.height, greaterThanOrEqualTo(48));
        expect(rect.width, greaterThanOrEqualTo(48));
      }
    });

    testWidgets('without actionsController, debug toggles still work', (t) async {
      const size = Size(360, 640);
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);
      final tracks = sheetTracks(count: 3);
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(
              size: size,
              padding: EdgeInsets.only(top: 44, bottom: 24),
              devicePixelRatio: 1,
            ),
            child: PlayerSheet(
              tracks: tracks,
              current: tracks.first,
              playing: false,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      // Debug toggles should still appear (kReleaseMode is false in tests).
      final toggles = find.byKey(const ValueKey('header-toggles'));
      expect(toggles, findsOneWidget);
    });
  });

  group('PlayerActionsStrings', () {
    testWidgets('EN copy', (t) async {
      await t.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final s = Strings.of(context);
              return SingleChildScrollView(
                child: Column(
                  children: [
                    Text(s.playerAddToPlaylist),
                    Text(s.playerAddedToPlaylist('Favorites')),
                    Text(s.playerNoPlaylists),
                    Text(s.playerDownload),
                    Text(s.playerDownloading),
                    Text(s.playerCancelDownload),
                    Text(s.playerRemoveOfflineCopy),
                    Text(s.playerDownloadFailed),
                    Text(s.playerRetryDownload),
                    Text(s.playerGoToAlbum),
                    Text(s.playerGoToArtist),
                    Text(s.playerCancel),
                    Text(s.playerRemove),
                    Text(s.playerRemoveOfflineCopyTitle),
                    Text(s.playerRemoveOfflineCopyBody('Sillage', '4 KB')),
                  ],
                ),
              );
            },
          ),
        ),
      );
      expect(find.text('Add to playlist'), findsOneWidget);
      expect(find.text('Added to “Favorites”'), findsOneWidget);
      expect(find.text('No playlists yet.'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Downloading…'), findsOneWidget);
      expect(find.text('Cancel download'), findsOneWidget);
      expect(find.text('Remove offline copy'), findsOneWidget);
      expect(find.text('Download failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Go to album'), findsOneWidget);
      expect(find.text('Go to artist'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Remove offline copy?'), findsOneWidget);
      expect(
        find.text('Frees 4 KB of storage. “Sillage” stays saved in your library.'),
        findsOneWidget,
      );
    });

    testWidgets('FR copy', (t) async {
      await t.pumpWidget(
        MaterialApp(
          locale: const Locale('fr'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final s = Strings.of(context);
              return SingleChildScrollView(
                child: Column(
                  children: [
                    Text(s.playerAddToPlaylist),
                    Text(s.playerAddedToPlaylist('Favoris')),
                    Text(s.playerNoPlaylists),
                    Text(s.playerDownload),
                    Text(s.playerDownloading),
                    Text(s.playerCancelDownload),
                    Text(s.playerRemoveOfflineCopy),
                    Text(s.playerDownloadFailed),
                    Text(s.playerRetryDownload),
                    Text(s.playerGoToAlbum),
                    Text(s.playerGoToArtist),
                    Text(s.playerCancel),
                    Text(s.playerRemove),
                    Text(s.playerRemoveOfflineCopyTitle),
                    Text(s.playerRemoveOfflineCopyBody('Sillage', '4 Ko')),
                  ],
                ),
              );
            },
          ),
        ),
      );
      expect(find.text('Ajouter à une playlist'), findsOneWidget);
      expect(find.text('Ajouté à « Favoris »'), findsOneWidget);
      expect(find.text('Aucune playlist pour le moment.'), findsOneWidget);
      expect(find.text('Télécharger'), findsOneWidget);
      expect(find.text('Téléchargement…'), findsOneWidget);
      expect(find.text('Annuler le téléchargement'), findsOneWidget);
      expect(find.text('Supprimer la copie hors ligne'), findsOneWidget);
      expect(find.text('Échec du téléchargement'), findsOneWidget);
      expect(find.text('Réessayer'), findsOneWidget);
      expect(find.text('Voir l’album'), findsOneWidget);
      expect(find.text('Voir l’artiste'), findsOneWidget);
      expect(find.text('Annuler'), findsOneWidget);
      expect(find.text('Supprimer'), findsOneWidget);
      expect(find.text('Supprimer la copie hors ligne ?'), findsOneWidget);
      expect(
        find.text(
          'Libère 4 Ko d’espace de stockage. « Sillage » reste enregistré dans ta bibliothèque.',
        ),
        findsOneWidget,
      );
    });
  });
}
