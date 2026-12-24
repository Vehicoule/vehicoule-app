import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_shell_path.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule_blood_sdk/vehicoule_blood_sdk.dart' as sdk;

/// Native macOS integration test for [BloodCoreHost.openNative] with
/// `cleanApp: true`.
///
/// Unlike the persistent-shell path (`cleanApp: false`, which seeds a
/// duplicate-occurrence fixture queue `[42, 43, 42]` on a fresh checkpoint),
/// the clean-app path (`vc_app_open`) starts with an empty library, empty
/// queue, and no playlists. This test proves that:
///
/// 1. A fresh clean-app checkpoint has zero seeded queue entries, zero saved
///    library tracks, and zero playlists.
/// 2. Public API actions (enqueue, playlist create/append, favorite, save,
///    settings) mutate real Blood SQLite v5 state.
/// 3. After `dispose()`, a cold restart on the same checkpoint restores every
///    mutation.
///
/// The test stages ad-hoc signed copies of the real SDK dylibs into an
/// isolated temp directory (macOS AMFI refuses unsigned dylibs under
/// `flutter_tester`), uses an offline provider configuration
/// (`providerLiveMode: false`), and performs bounded cleanup of all temporary
/// artifacts. No network access, no copyrighted media, no SDK rebuild.
///
/// Portability gate:
/// - Non-macOS hosts skip with an explicit reason (portable suite).
/// - macOS without staged SDK dylibs skips with an explicit reason unless
///   `REQUIRE_BLOOD_SDK=1` is set, in which case the test fails loudly so CI
///   cannot silently pass without exercising the real native path.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sdkMacosDir = Directory(
    '${Directory.current.path}/../../../vehicoule-blood/sdk/dist/macos',
  );
  final bloodDylib = File('${sdkMacosDir.path}/libvehicoule_blood.dylib').absolute;
  final ownerDylib = File('${sdkMacosDir.path}/libvehicoule_owner.dylib').absolute;
  final providerDylib = File('${sdkMacosDir.path}/libvehicoule_providers.dylib').absolute;

  final isMacOS = Platform.isMacOS;
  final haveAllDylibs =
      bloodDylib.existsSync() && ownerDylib.existsSync() && providerDylib.existsSync();
  final hasNativeSdk = isMacOS && haveAllDylibs;
  final requireSdk = Platform.environment['REQUIRE_BLOOD_SDK'] == '1';

  final String? skipReason;
  if (!isMacOS) {
    skipReason = 'Blood native clean-app test requires macOS with real SDK dylibs.';
  } else if (!hasNativeSdk && !requireSdk) {
    skipReason =
        'Native Blood SDK dylibs not present at ${sdkMacosDir.path}. '
        'Run from the vehicule Flutter app directory with the sibling '
        'vehicoule-blood checkout, or set REQUIRE_BLOOD_SDK=1 to fail instead of skip.';
  } else {
    skipReason = null;
  }

  group('BloodCoreHost.openNative cleanApp cold-restart', () {
    test(
      'clean app starts empty, mutates via public actions, persists across cold restart',
      () async {
        // Hard fail when the CI gate demands the real SDK but it is absent.
        if (isMacOS && requireSdk && !hasNativeSdk) {
          fail(
            'REQUIRE_BLOOD_SDK=1 but native SDK dylibs are missing at '
            '${sdkMacosDir.path}. Stage the Blood SDK before running this suite.',
          );
        }

        final tempRoot = Directory.systemTemp.createTempSync('vehicoule-blood-clean-test-');
        try {
          // Stage temporary ad-hoc signed copies so macOS AMFI accepts them
          // under flutter_tester without modifying the read-only SDK directory.
          // Matches the staging pattern in blood_host_test.dart.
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

          final checkpoint = selectShellPath(tempRoot.path, 'clean-app-test');
          final trustDir = '${tempRoot.path}/trust';

          const trackId = '1001';
          late final String playlistId;

          // -------------------------------------------------------------------------
          // Session 1: clean-app start, assert empty state, mutate, dispose.
          // -------------------------------------------------------------------------
          final host1 = BloodCoreHost.openNative(
            sessionId: 9001,
            ownerLibraryPath: stagedOwner,
            providerLibraryPath: stagedProvider,
            supportDirectory: tempRoot.path,
            checkpointPath: checkpoint,
            providerTrustDir: trustDir,
            // Exercise the default production opener.
            providerLiveMode: false,
            audioBridge: NoopBloodAudioBridge(),
            positionTickInterval: null,
          );

          try {
            await host1.start();
            await host1.continuationPreference.setEnabled(true);
            expect(host1.continueWithSimilarTracks, isTrue);

            // --- Assert no seeded queue -----------------------------------------
            final q0 = await host1.playbackApi.queueSnapshot(
              host1.queueRevision,
              host1.libraryRevision,
            );
            expect(q0, isNotNull, reason: 'queueSnapshot returned null on clean start');
            expect(q0!.entries, isEmpty, reason: 'cleanApp:true must not seed a fixture queue');
            expect(q0.currentIndex, isNull);
            expect(q0.currentEntryId, isNull);

            // --- Assert no seeded library ---------------------------------------
            final lib0 = await host1.playbackApi.musicPage(host1.libraryRevision, 0, 50);
            expect(lib0, isNotNull, reason: 'musicPage returned null on clean start');
            expect(lib0!.tracks, isEmpty, reason: 'cleanApp:true must not seed a saved library');

            // --- Assert no seeded playlists -------------------------------------
            final plDir0 = await host1.playbackApi.playlists(host1.libraryRevision, 0, 50);
            expect(plDir0, isNotNull, reason: 'playlists returned null on clean start');
            expect(plDir0!.items, isEmpty, reason: 'cleanApp:true must not seed playlists');

            // --- Register track metadata (clean app has no seed catalog) ---------
            host1.registerTrackMeta(
              const BloodTrackMeta(
                id: trackId,
                title: 'Clean Signal',
                artist: 'Test Ensemble',
                album: 'Clean Album',
                albumId: 'album:clean-album',
                artistId: 'artist:test-ensemble',
                durationMs: 180000,
                discNumber: 1,
                trackNumber: 1,
              ),
            );

            // --- Mutate: enqueue track via public action --------------------------
            final enqueued = await host1.enqueueTrack(trackId);
            expect(enqueued, isNotNull, reason: 'enqueueTrack failed on clean app');

            final q1 = await host1.playbackApi.queueSnapshot(
              host1.queueRevision,
              host1.libraryRevision,
            );
            expect(q1, isNotNull);
            expect(q1!.entries.map((e) => e.track.id).toList(), <String>[trackId]);

            // --- Mutate: create playlist via public action ------------------------
            final created = await host1.playbackApi.editPlaylist(
              host1.libraryRevision,
              PlaylistEdit(action: PlaylistAction.create, title: 'Clean Playlist'),
            );
            expect(created, isNotNull);
            expect(created!.stale, isFalse);
            expect(created.problem, isNull);
            playlistId = created.id!;

            // --- Mutate: append track to playlist via public action ---------------
            var dir = await host1.playbackApi.playlists(host1.libraryRevision, 0, 50);
            expect(dir, isNotNull);
            expect(dir!.items, hasLength(1));
            expect(dir.items.single.title, 'Clean Playlist');
            final rev = dir.items.single.version;

            final appended = await host1.playbackApi.editPlaylist(
              host1.libraryRevision,
              PlaylistEdit(
                action: PlaylistAction.append,
                id: playlistId,
                version: rev,
                trackId: trackId,
              ),
            );
            expect(appended, isNotNull);
            expect(appended!.stale, isFalse);
            expect(appended.problem, isNull);

            // --- Mutate: favorite the track via public action ---------------------
            expect(
              await host1.playbackApi.send(
                PlaybackCommand(
                  action: PlaybackAction.favorite,
                  mediaId: trackId,
                  playing: false,
                  liked: false,
                ),
              ),
              isNull,
              reason: 'favorite command returned a problem',
            );

            // --- Mutate: save track to library via public action ------------------
            final saved = await host1.searchBackend.saveSearchHit(
              const SearchHitItem(
                id: trackId,
                providerId: '',
                pluginId: '',
                providerName: 'Library',
                kind: SearchKind.tracks,
                title: 'Clean Signal',
                artists: 'Test Ensemble',
                album: 'Clean Album',
                durationMs: 180000,
                isLocal: true,
              ),
            );
            expect(saved.problem, isNull, reason: 'saveSearchHit failed: ${saved.problem}');
            expect(saved.savedId, trackId);

            // --- Mutate: update settings via public action ------------------------
            final updatedSettings = await host1.playbackApi.updateAppSettings(
              AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
            );
            expect(updatedSettings, isNotNull);
            expect(updatedSettings!.problem, isNull);
            expect(updatedSettings.settings!.theme, AppThemeMode.graphite);
            expect(updatedSettings.settings!.language, AppLanguageMode.fr);
          } finally {
            await host1.dispose();
          }

          // Record a positive sample through the real wire without an audio device.
          final owner = sdk.WireOwner(
            DynamicLibrary.open(stagedOwner),
            9010,
            checkpoint: checkpoint,
            cleanApp: true,
          );
          final client = sdk.BridgeClient(owner.exchange);
          try {
            await client.connect('9010');
            await client.attach();
            final queue = await client.queueListPaged();
            final playback = await client.play(queue.entries.first.entry);
            await client.reportPosition(playback.active!.load, '15000');
          } finally {
            await client.close();
            client.detach();
            await owner.close();
          }

          // -------------------------------------------------------------------------
          // Session 2: cold restart on the same checkpoint, verify persistence.
          // -------------------------------------------------------------------------
          final host2 = BloodCoreHost.openNative(
            sessionId: 9002,
            ownerLibraryPath: stagedOwner,
            providerLibraryPath: stagedProvider,
            supportDirectory: tempRoot.path,
            checkpointPath: checkpoint,
            providerTrustDir: trustDir,
            cleanApp: true,
            providerLiveMode: false,
            audioBridge: NoopBloodAudioBridge(),
            positionTickInterval: null,
          );

          try {
            await host2.start();
            expect(host2.continueWithSimilarTracks, isTrue);
            final history = await host2.playbackApi.listeningPage(
              host2.libraryRevision,
              0,
              20,
              ListeningView.history,
              null,
            );
            expect(history!.tracks.single.id, trackId);
            expect(history.tracks.single.listening!.startedAtMs, isNull);

            // --- Verify queue persisted across cold restart -----------------------
            final q2 = await host2.playbackApi.queueSnapshot(
              host2.queueRevision,
              host2.libraryRevision,
            );
            expect(q2, isNotNull, reason: 'queueSnapshot returned null after restart');
            expect(
              q2!.entries.map((e) => e.track.id).toList(),
              contains(trackId),
              reason: 'enqueued track did not survive cold restart',
            );

            // --- Verify playlist persisted across cold restart --------------------
            final plDir2 = await host2.playbackApi.playlists(host2.libraryRevision, 0, 50);
            expect(plDir2, isNotNull, reason: 'playlists returned null after restart');
            expect(plDir2!.items, hasLength(1));
            expect(plDir2.items.single.title, 'Clean Playlist');
            expect(plDir2.items.single.id, playlistId);

            // --- Verify playlist contents persisted across cold restart -----------
            final plPage = await host2.playbackApi.playlistPage(
              host2.libraryRevision,
              playlistId,
              0,
              50,
            );
            expect(plPage, isNotNull, reason: 'playlistPage returned null after restart');
            expect(plPage!.playlist?.title, 'Clean Playlist');
            expect(
              plPage.tracks.map((t) => t.id).toList(),
              contains(trackId),
              reason: 'playlist track did not survive cold restart',
            );

            // --- Verify saved library persisted across cold restart ---------------
            final lib2 = await host2.playbackApi.musicPage(host2.libraryRevision, 0, 50);
            expect(lib2, isNotNull, reason: 'musicPage returned null after restart');
            final savedTrack = lib2!.tracks.firstWhere(
              (t) => t.id == trackId,
              orElse: () => throw TestFailure('saved track $trackId missing after restart'),
            );
            expect(savedTrack.title, 'Clean Signal');
            expect(savedTrack.artist, 'Test Ensemble');
            expect(savedTrack.liked, isTrue, reason: 'favorite flag did not survive cold restart');

            // --- Verify settings persisted across cold restart --------------------
            final restoredSettings = await host2.playbackApi.appSettings();
            expect(restoredSettings, isNotNull, reason: 'appSettings returned null');
            expect(restoredSettings!.problem, isNull);
            expect(restoredSettings.settings!.theme, AppThemeMode.graphite);
            expect(restoredSettings.settings!.language, AppLanguageMode.fr);
          } finally {
            await host2.dispose();
          }
        } finally {
          // Bounded cleanup: remove all staged dylibs, checkpoint, trust dir,
          // and track metadata. Only delete the temp root we created.
          if (tempRoot.existsSync()) {
            tempRoot.deleteSync(recursive: true);
          }
        }
      },
      skip: skipReason,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
