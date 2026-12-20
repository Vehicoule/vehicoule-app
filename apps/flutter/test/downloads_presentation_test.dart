import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/downloads/downloads_page.dart';
import 'package:vehicoule/downloads/downloads_strings.dart';
import 'package:vehicoule/downloads/downloads_widgets.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/text.dart';

OfflineEntry _entry({
  required String id,
  String version = 'v1',
  required String title,
  String artist = 'Artist',
  OfflineUniverse universe = OfflineUniverse.music,
  OfflineStatus status = OfflineStatus.completed,
  int downloadedBytes = 12 * 1024 * 1024,
  int? totalBytes = 28 * 1024 * 1024,
  int reclaimableBytes = 12 * 1024 * 1024,
  bool playable = true,
  bool canCancel = false,
  bool canRetry = false,
  bool canRemove = true,
}) => OfflineEntry(
  id: id,
  version: version,
  item: Track(id: 'media-$id', title: title, artist: artist, liked: false),
  universe: universe,
  status: status,
  downloadedBytes: downloadedBytes,
  totalBytes: totalBytes,
  reclaimableBytes: reclaimableBytes,
  playable: playable,
  canCancel: canCancel,
  canRetry: canRetry,
  canRemove: canRemove,
);

Widget _wrapPage({
  required bool dark,
  required Locale locale,
  double textScale = 1.0,
  required Widget child,
  Widget? bottomNavigationBar,
}) => MaterialApp(
  locale: locale,
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, body) => MediaQuery.withClampedTextScaling(minScaleFactor: textScale, child: body!),
  home: Scaffold(body: child, bottomNavigationBar: bottomNavigationBar),
);

DownloadsPage _buildDownloadsPage({
  required ScrollController scroll,
  List<OfflineEntry> transfers = const [],
  bool transfersMore = false,
  bool transfersExpanded = true,
  List<OfflineEntry> copies = const [],
  String? confirmRemoveId,
  String? confirmRemoveVersion,
  DownloadsNotice? notice,
  VoidCallback? onDismissNotice,
  ValueChanged<OfflineEntry>? onRequestRemove,
}) => DownloadsPage(
  scroll: scroll,
  header: 68,
  transfers: transfers,
  transfersBusy: false,
  transfersFailed: false,
  transfersMore: transfersMore,
  transfersExpanded: transfersExpanded,
  onToggleTransfers: () {},
  onLoadMoreTransfers: () {},
  onRetryTransfers: () {},
  onCancelTransfer: (_) {},
  onRetryTransfer: (_) {},
  copies: copies,
  copiesBusy: false,
  copiesFailed: false,
  copiesMore: false,
  onLoadMoreCopies: () {},
  onRetryCopies: () {},
  actions: TrackActions(
    current: null,
    playing: false,
    playbackIdentity: null,
    play: (_) => () {},
    favorite: (_) => () {},
  ),
  stampedTrackFor: (entry) => entry.item,
  onPlayCopy: (_) => () {},
  onFavoriteCopy: (_) => () {},
  onRequestRemove: onRequestRemove ?? (_) {},
  confirmRemoveId: confirmRemoveId,
  confirmRemoveVersion: confirmRemoveVersion,
  onConfirmRemove: (_) {},
  onCancelRemove: () {},
  cancelDisabled: false,
  retryDisabled: false,
  transferRemoveDisabled: false,
  copyRemoveDisabled: false,
  cancellingEntryId: null,
  cancellingEntryVersion: null,
  retryingEntryId: null,
  retryingEntryVersion: null,
  removingEntryId: null,
  removingEntryVersion: null,
  scope: 'test-scope',
  notice: notice,
  onDismissNotice: onDismissNotice,
);

BorderRadius _materialCardRadius(WidgetTester tester, Finder finder) {
  final material = tester.widget<Material>(finder);
  final shape = material.shape! as RoundedSuperellipseBorder;
  return shape.borderRadius as BorderRadius;
}

void main() {
  group('Downloads localization formatting & badge strings', () {
    Future<Strings> stringsFor(WidgetTester tester, Locale locale) async {
      late Strings result;
      await tester.pumpWidget(
        _wrapPage(
          dark: false,
          locale: locale,
          child: Builder(
            builder: (context) {
              result = Strings.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      return result;
    }

    testWidgets('formats percent spacing accurately for EN vs FR', (tester) async {
      final en = await stringsFor(tester, const Locale('en'));
      final fr = await stringsFor(tester, const Locale('fr'));

      expect(en.downloadsProgressLabel(12 * 1024 * 1024, 28 * 1024 * 1024), '12 MB / 28 MB · 43%');
      expect(fr.downloadsProgressLabel(12 * 1024 * 1024, 28 * 1024 * 1024), '12 Mo / 28 Mo · 43 %');
    });

    testWidgets(
      'formats short localized count badges and full summaries including additional pages',
      (tester) async {
        final en = await stringsFor(tester, const Locale('en'));
        final fr = await stringsFor(tester, const Locale('fr'));

        expect(en.downloadsTransfersBadge(4, hasMore: false), '4');
        expect(en.downloadsTransfersBadge(40, hasMore: true), '40+');
        expect(en.downloadsTransfersBadge(1200, hasMore: true), '1,200+');
        expect(en.downloadsTransfersSummary(4, hasMore: false), '4 transfers');
        expect(en.downloadsTransfersSummary(40, hasMore: true), '40+ transfers');

        expect(fr.downloadsTransfersBadge(4, hasMore: false), '4');
        expect(fr.downloadsTransfersBadge(40, hasMore: true), '40+');
        expect(fr.downloadsTransfersBadge(1200, hasMore: true), '1 200+');
        expect(fr.downloadsTransfersSummary(4, hasMore: false), '4 transferts');
        expect(fr.downloadsTransfersSummary(40, hasMore: true), '40+ transferts');
      },
    );
  });

  group('Missing/unverified copies and completed-but-missing transfers', () {
    for (final (dark, locale) in [(false, const Locale('en')), (true, const Locale('fr'))]) {
      testWidgets(
        'hides historical downloadedBytes when reclaimableBytes == 0 and labels completed-but-missing transfer unavailable (${locale.languageCode})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(390, 844);
          addTearDown(tester.view.reset);

          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          final isFr = locale.languageCode == 'fr';

          final completedMissingTransfer = _entry(
            id: 'tr-missing',
            title: 'Unverified Completed Transfer',
            artist: 'Archive',
            universe: OfflineUniverse.music,
            status: OfflineStatus.completed,
            downloadedBytes: 28 * 1024 * 1024,
            totalBytes: 28 * 1024 * 1024,
            reclaimableBytes: 0,
            playable: false,
            canRemove: true,
          );
          final activeTransfer = _entry(
            id: 'tr-active',
            title: 'Active Stream',
            artist: 'Sora',
            universe: OfflineUniverse.music,
            status: OfflineStatus.downloading,
            downloadedBytes: 12 * 1024 * 1024,
            totalBytes: 28 * 1024 * 1024,
            reclaimableBytes: 12 * 1024 * 1024,
            playable: false,
            canCancel: true,
            canRemove: false,
          );
          final missingMusicCopy = _entry(
            id: 'cp-missing-music',
            title: 'Missing Music Copy',
            artist: 'Noor',
            universe: OfflineUniverse.music,
            status: OfflineStatus.completed,
            downloadedBytes: 28400000,
            totalBytes: 28400000,
            reclaimableBytes: 0,
            playable: false,
          );
          final missingVideoCopy = _entry(
            id: 'cp-missing-video',
            title: 'Missing Video Copy',
            artist: 'Studio Nord',
            universe: OfflineUniverse.video,
            status: OfflineStatus.completed,
            downloadedBytes: 120 * 1024 * 1024,
            totalBytes: 120 * 1024 * 1024,
            reclaimableBytes: 0,
            playable: false,
          );
          final verifiedCopy = _entry(
            id: 'cp-verified',
            title: 'Verified Master',
            artist: 'Lina',
            universe: OfflineUniverse.music,
            status: OfflineStatus.completed,
            downloadedBytes: 34200000,
            totalBytes: 34200000,
            reclaimableBytes: 34200000,
            playable: true,
          );

          await tester.pumpWidget(
            _wrapPage(
              dark: dark,
              locale: locale,
              child: _buildDownloadsPage(
                scroll: scroll,
                transfers: [activeTransfer, completedMissingTransfer],
                copies: [verifiedCopy, missingMusicCopy, missingVideoCopy],
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Active transfer uses locale-accurate percent spacing.
          expect(find.text(isFr ? '12 Mo / 28 Mo · 43 %' : '12 MB / 28 MB · 43%'), findsOneWidget);

          // Completed-but-missing transfer is labeled unavailable in error color, never Completed/100%.
          final missingTransferRow = find.byKey(
            const ValueKey(('downloads-transfer-row', 'tr-missing')),
          );
          await tester.scrollUntilVisible(missingTransferRow, 180);
          await tester.pumpAndSettle();
          final unavailableStatus = find.descendant(
            of: missingTransferRow,
            matching: find.text(isFr ? 'Indisponible' : 'Unavailable'),
          );
          expect(unavailableStatus, findsOneWidget);
          expect(
            find.descendant(
              of: missingTransferRow,
              matching: find.text(isFr ? 'Terminé' : 'Completed'),
            ),
            findsNothing,
          );
          expect(
            find.descendant(of: missingTransferRow, matching: find.textContaining('100')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: missingTransferRow,
              matching: find.text(
                isFr
                    ? 'Fichier hors ligne introuvable ou non vérifié'
                    : 'Offline file missing or unverified',
              ),
            ),
            findsOneWidget,
          );
          final colors = Theme.of(tester.element(unavailableStatus)).colorScheme;
          expect(tester.widget<Text>(unavailableStatus).style?.color, colors.error);

          // Verified copy displays reclaimable size; missing copies with 0 reclaimableBytes do not display downloadedBytes.
          final verifiedRow = find.byKey(const ValueKey(('downloads-copy-row', 'cp-verified')));
          await tester.scrollUntilVisible(verifiedRow, 200);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: verifiedRow, matching: find.text(isFr ? '32,6 Mo' : '32.6 MB')),
            findsOneWidget,
          );

          final missingMusicRow = find.byKey(
            const ValueKey(('downloads-copy-row', 'cp-missing-music')),
          );
          await tester.scrollUntilVisible(missingMusicRow, 200);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: missingMusicRow, matching: find.textContaining(isFr ? 'Mo' : 'MB')),
            findsNothing,
          );
          final musicHint = find.descendant(
            of: missingMusicRow,
            matching: find.text(
              isFr
                  ? 'Fichier hors ligne introuvable ou non vérifié'
                  : 'Offline file missing or unverified',
            ),
          );
          expect(musicHint, findsOneWidget);
          expect(tester.widget<Text>(musicHint).style?.color, colors.error);

          final missingVideoRow = find.byKey(
            const ValueKey(('downloads-copy-row', 'cp-missing-video')),
          );
          await tester.scrollUntilVisible(missingVideoRow, 200);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: missingVideoRow, matching: find.textContaining(isFr ? 'Mo' : 'MB')),
            findsNothing,
          );
          final videoHint = find.descendant(
            of: missingVideoRow,
            matching: find.text(
              isFr
                  ? 'Fichier hors ligne introuvable ou non vérifié'
                  : 'Offline file missing or unverified',
            ),
          );
          expect(videoHint, findsOneWidget);
          expect(tester.widget<Text>(videoHint).style?.color, colors.error);
        },
      );
    }
  });

  group('Transfers badge, full semantics, and heading alignment', () {
    testWidgets(
      'shows short badge (4 / 40+), preserves full semantics, and aligns headings to gutter + 6',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);

        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        final semantics = tester.ensureSemantics();
        try {
          final transfers = List.generate(
            40,
            (i) => _entry(
              id: 't-$i',
              title: 'Transfer $i',
              status: OfflineStatus.queued,
              playable: false,
              canCancel: true,
              canRemove: false,
            ),
          );
          final copies = [_entry(id: 'c-0', title: 'Copy 0')];

          await tester.pumpWidget(
            _wrapPage(
              dark: true,
              locale: const Locale('fr'),
              child: _buildDownloadsPage(
                scroll: scroll,
                transfers: transfers,
                transfersMore: true,
                transfersExpanded: false,
                copies: copies,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Badge text is concise ("40+"), not redundant ("40+ transferts").
          final badge = find.byKey(const ValueKey('downloads-transfers-badge'));
          expect(find.descendant(of: badge, matching: find.text('40+')), findsOneWidget);
          expect(find.text('40+ transferts'), findsNothing);

          // Semantics preserves the full localized description.
          final toggle = find.byKey(const ValueKey('downloads-transfers-toggle'));
          final node = tester.getSemantics(toggle);
          expect(node.label, 'Transferts, 40+ transferts');
          expect(node.flagsCollection.isExpanded, Tristate.isFalse);

          // Headings share exact horizontal alignment (gutter + 6.0).
          final expectedX = compactGutter(390) + 6.0;
          expect(tester.getTopLeft(find.text('Téléchargements')).dx, closeTo(expectedX, 0.5));
          expect(tester.getTopLeft(find.text('Transferts')).dx, closeTo(expectedX, 0.5));
          expect(tester.getTopLeft(find.text('Copies hors ligne')).dx, closeTo(expectedX, 0.5));
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('Confirmation panel spacing, adjacent outer corners, and thumbnail alignment', () {
    testWidgets(
      'gives confirmation panel 8dp spacing both sides and outer card corners on adjacent rows in both Transfers and Copies',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);

        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        final transfers = [
          _entry(
            id: 't-0',
            title: 'Transfer Zero',
            status: OfflineStatus.failed,
            playable: false,
            canRetry: true,
            canRemove: true,
          ),
          _entry(
            id: 't-1',
            title: 'Transfer One',
            status: OfflineStatus.cancelled,
            playable: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        final copies = [
          _entry(id: 'c-0', title: 'Copy Zero', artist: 'Artist Zero'),
          _entry(id: 'c-1', title: 'Copy One', artist: 'Artist One'),
        ];

        // 1. Confirming first transfer row
        await tester.pumpWidget(
          _wrapPage(
            dark: true,
            locale: const Locale('en'),
            child: _buildDownloadsPage(
              scroll: scroll,
              transfers: transfers,
              copies: copies,
              confirmRemoveId: 't-0',
              confirmRemoveVersion: 'v1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final t0 = find.byKey(const ValueKey(('downloads-transfer-row', 't-0')));
        final t1 = find.byKey(const ValueKey(('downloads-transfer-row', 't-1')));
        final panel = find.byKey(const ValueKey('downloads-remove-confirm-panel'));
        expect(panel, findsOneWidget);

        expect(tester.getTopLeft(panel).dy - tester.getBottomLeft(t0).dy, closeTo(8.0, 0.1));
        expect(tester.getTopLeft(t1).dy - tester.getBottomLeft(panel).dy, closeTo(8.0, 0.1));

        final t0Radius = _materialCardRadius(tester, t0);
        final t1Radius = _materialCardRadius(tester, t1);
        expect(t0Radius.bottomLeft, const Radius.circular(AppRadius.card));
        expect(t0Radius.bottomRight, const Radius.circular(AppRadius.card));
        expect(t1Radius.topLeft, const Radius.circular(AppRadius.card));
        expect(t1Radius.topRight, const Radius.circular(AppRadius.card));

        // 2. Confirming first copy row
        await tester.pumpWidget(
          _wrapPage(
            dark: false,
            locale: const Locale('en'),
            child: _buildDownloadsPage(
              scroll: scroll,
              transfers: transfers,
              transfersExpanded: false,
              copies: copies,
              confirmRemoveId: 'c-0',
              confirmRemoveVersion: 'v1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final c0 = find.byKey(const ValueKey(('downloads-copy-row', 'c-0')));
        final c1 = find.byKey(const ValueKey(('downloads-copy-row', 'c-1')));
        expect(panel, findsOneWidget);

        expect(tester.getTopLeft(panel).dy - tester.getBottomLeft(c0).dy, closeTo(8.0, 0.1));
        expect(tester.getTopLeft(c1).dy - tester.getBottomLeft(panel).dy, closeTo(8.0, 0.1));

        final c0Radius = _materialCardRadius(tester, c0);
        final c1Radius = _materialCardRadius(tester, c1);
        expect(c0Radius.bottomLeft, const Radius.circular(AppRadius.card));
        expect(c0Radius.bottomRight, const Radius.circular(AppRadius.card));
        expect(c1Radius.topLeft, const Radius.circular(AppRadius.card));
        expect(c1Radius.topRight, const Radius.circular(AppRadius.card));

        // Top-aligned thumbnail sits at 9dp top inset concentrically with card top-left corner.
        final c0Cover = find.descendant(of: c0, matching: find.byType(ClipRSuperellipse)).first;
        expect(tester.getTopLeft(c0Cover).dy - tester.getTopLeft(c0).dy, closeTo(9.0, 0.1));
        final c0CoverRadius =
            tester.widget<ClipRSuperellipse>(c0Cover).borderRadius as BorderRadius;
        expect(c0CoverRadius.topLeft, Radius.circular(AppRadius.concentric(AppRadius.card, 9.0)));
        expect(c0CoverRadius.bottomLeft, const Radius.circular(AppRadius.thumbInner));
      },
    );
  });

  group('Docked dismissible live-region notice while scrolled down & at large text', () {
    for (final (label, dark, locale, size, textScale) in [
      ('Zinc EN 390x844 1.0x', false, const Locale('en'), const Size(390, 844), 1.0),
      ('Graphite FR 320x640 1.8x', true, const Locale('fr'), const Size(320, 640), 1.8),
    ]) {
      testWidgets(
        'remains visible above mini-player without jumping scroll or hiding list controls ($label)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);

          final scroll = ScrollController();
          addTearDown(scroll.dispose);

          final semantics = tester.ensureSemantics();
          try {
            final copies = List.generate(
              18,
              (i) =>
                  _entry(id: 'copy-$i', title: 'Offline Copy Track Number $i', artist: 'Artist $i'),
            );

            DownloadsNotice? activeNotice;
            late StateSetter setHostState;

            await tester.pumpWidget(
              StatefulBuilder(
                builder: (_, setState) {
                  setHostState = setState;
                  return _wrapPage(
                    dark: dark,
                    locale: locale,
                    textScale: textScale,
                    bottomNavigationBar: const SizedBox(
                      key: ValueKey('test-mini-player'),
                      height: 64,
                      child: ColoredBox(color: Colors.black12),
                    ),
                    child: _buildDownloadsPage(
                      scroll: scroll,
                      copies: copies,
                      notice: activeNotice,
                      onRequestRemove: (_) => setState(() {
                        activeNotice = (
                          message: locale.languageCode == 'fr'
                              ? 'Copie hors ligne supprimée. L’élément reste enregistré dans votre bibliothèque.'
                              : 'Offline copy removed. The item remains saved in your library.',
                          tone: DownloadsNoticeTone.info,
                        );
                      }),
                      onDismissNotice: () => setState(() => activeNotice = null),
                    ),
                  );
                },
              ),
            );
            await tester.pumpAndSettle();

            // Only one Scrollable inside DownloadsPage.
            expect(
              find.descendant(of: find.byType(DownloadsPage), matching: find.byType(Scrollable)),
              findsOneWidget,
            );

            // Scroll far down to the last copy and trigger an action notice.
            final lastRemove = find.byKey(const ValueKey(('downloads-remove', 'copy-17')));
            await tester.scrollUntilVisible(lastRemove, 260);
            await tester.pumpAndSettle();
            final offsetBefore = scroll.offset;
            expect(offsetBefore, greaterThan(400));

            await tester.tap(lastRemove);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // Scroll position is preserved (no forced jump to top).
            expect(scroll.offset, greaterThan(300));

            // Notice is visible, strictly above mini-player, and exposes live-region semantics.
            final noticeFinder = find.byKey(const ValueKey('downloads-notice'));
            final dismissFinder = find.byKey(const ValueKey('downloads-notice-dismiss'));
            final miniPlayerFinder = find.byKey(const ValueKey('test-mini-player'));
            expect(noticeFinder, findsOneWidget);

            final noticeRect = tester.getRect(noticeFinder);
            final miniPlayerRect = tester.getRect(miniPlayerFinder);
            expect(noticeRect.top, greaterThanOrEqualTo(0));
            expect(noticeRect.bottom, lessThanOrEqualTo(miniPlayerRect.top));
            expect(tester.getSize(dismissFinder).shortestSide, greaterThanOrEqualTo(48));

            final noticeSemantics = tester.getSemantics(
              find.descendant(of: noticeFinder, matching: find.byType(Text)),
            );
            expect(noticeSemantics.flagsCollection.isLiveRegion, isTrue);

            // User can still scroll the final row's controls cleanly above the docked notice.
            scroll.jumpTo(scroll.position.maxScrollExtent);
            await tester.pumpAndSettle();
            final lastRemoveRect = tester.getRect(lastRemove);
            expect(lastRemoveRect.bottom, lessThanOrEqualTo(noticeRect.top));

            // Dismissing removes the notice without jumping back to top.
            await tester.tap(dismissFinder);
            await tester.pumpAndSettle();
            expect(noticeFinder, findsNothing);
            expect(scroll.offset, greaterThan(300));

            // Sanity check setHostState stays usable for warning/error tones without overflow.
            setHostState(() {
              activeNotice = (
                message: locale.languageCode == 'fr'
                    ? 'Suppression impossible : la copie hors ligne a changé. Actualisez et réessayez.'
                    : 'Could not remove: the offline copy changed. Refresh and try again.',
                tone: DownloadsNoticeTone.error,
              );
            });
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(tester.getRect(noticeFinder).bottom, lessThanOrEqualTo(miniPlayerRect.top));
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  });
}
