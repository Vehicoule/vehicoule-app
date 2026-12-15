import 'package:vehicoule/player_sheet.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

class Assets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => key.endsWith('.jpg')
      ? ByteData.sublistView(
          File('android/app/src/debug/assets/flutter_assets/$key').readAsBytesSync(),
        )
      : rootBundle.load(key);
}

void main() {
  for (final (size, scale, fr, reduced) in [
    (const Size(800, 360), 1.0, true, false),
    (const Size(400, 890), 1.0, true, false),
    (const Size(320, 680), 1.6, false, false),
    (const Size(390, 812), 2.0, true, true),
  ]) {
    testWidgets('Reverse, interrupt, cancel, queue and back $size', (t) async {
      await t.binding.setSurfaceSize(size);
      await t.runAsync(() async {
        for (final (name, path) in [
          ('Google Sans Flex', 'fonts/GoogleSansFlex.ttf'),
          ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
        ]) {
          final f = FontLoader(name)..addFont(rootBundle.load(path));
          await f.load();
        }
      });
      final tracks = [
        for (final a in [
          ('sillage', 'Sillage', 'Lina Mora'),
          ('outside', 'Outside In', 'Milo Jane'),
          ('mauve', 'Mauve', 'Romy Vale'),
          ('altitude', 'Altitude', 'Orée & Milo Jane'),
          ('vallee', 'Vallée', 'Avril'),
          ('rivages', 'Rivages', 'Lina Mora'),
          ('mirage', 'Mirage', 'Lune'),
          ('braise', 'Braise', 'Nora Vale'),
          ('lowlights', 'Low Light', 'Nils Bay'),
          ('daybreak', 'Daybreak', 'Vehicoule'),
        ])
          Track(
            id: a.$1,
            artist: a.$3,
            title: a.$2,
            liked: a.$1 == 'outside',
            artworkAsset: '${a.$1}.jpg',
          ),
      ];
      final k = GlobalKey();
      final bundle = Assets();
      for (final b in [Brightness.light, Brightness.dark]) {
        var track = tracks[5];
        var playing = false;
        var toggles = 0;
        Track? chosen;
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 17400, durationMs: 45000, advancing: true),
        );
        Future<void> mount() => t.pumpWidget(
          RepaintBoundary(
            key: k,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: playerTheme(b),
              locale: Locale(fr ? "fr" : "en"),
              supportedLocales: const [Locale('fr'), Locale('en')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: MediaQuery(
                data: MediaQueryData(
                  disableAnimations: reduced,
                  textScaler: TextScaler.linear(scale),
                  size: size,
                  padding: EdgeInsets.only(top: 44, bottom: 24, left: size.width > 600 ? 34 : 0),
                  devicePixelRatio: 3,
                ),
                child: DefaultAssetBundle(
                  bundle: bundle,
                  child: PlayerSheet(
                    tracks: tracks,
                    current: track,
                    playing: playing,
                    play: (a) => () {
                      chosen = a;
                    },
                    favorite: (_) => () {},
                    progress: progress,
                    onToggle: () {
                      toggles++;
                    },
                    onLike: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await mount();
        await t.pump(const Duration(milliseconds: 450));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await t.pump(const Duration(milliseconds: 450));

        final collapse = find.byTooltip(fr ? 'Réduire' : 'Collapse');
        double top() => t.getTopLeft(collapse).dy;
        final closed = top();
        final start = Offset(89, size.height - 114);
        Future<void> rest() async {
          await t.pump();
          await t.pump(const Duration(seconds: 2));
          await t.pumpAndSettle();
        }

        if (size.width > 600) {
          await t.tapAt(start);
          await rest();
          expect(t.getTopLeft(collapse).dx, greaterThanOrEqualTo(34));
          final heading = find.text('À suivre');
          expect(t.getBottomLeft(heading).dy, lessThan(size.height - 24));
          await t.tap(find.byIcon(Icons.lyrics_outlined));
          await rest();
          expect(find.text('Quand la nuit descend'), findsOneWidget);
          await t.tap(find.byIcon(Icons.lyrics_outlined));
          await rest();
          await t.tap(heading);
          await rest();
          final first = find.descendant(
            of: find.byType(ListView).last,
            matching: find.text('Mirage'),
          );
          expect(t.getBottomLeft(first).dy, lessThan(size.height - 24));
          await t.tap(first);
          await t.pump();
          expect(chosen, tracks[6]);
          await t.pumpWidget(const SizedBox());
          continue;
        }
        final peek = await t.startGesture(start);
        await peek.moveBy(const Offset(0, -32));
        for (var i = 0; i < 32; i++) {
          await peek.moveBy(const Offset(0, -20));
          await t.pump();
          final label = find.text(fr ? 'À suivre' : 'Up next');
          if (label.evaluate().isEmpty) continue;
          final visible = t
              .widgetList<Opacity>(find.ancestor(of: label, matching: find.byType(Opacity)))
              .every((o) => o.opacity > 0);
          if (visible) {
            final row = find.ancestor(of: label, matching: find.byType(InkWell)).first;
            expect(t.getBottomLeft(row).dy, lessThanOrEqualTo(size.height - 24));
          }
        }
        await peek.cancel();
        await rest();
        final hand = await t.startGesture(start);
        await hand.moveBy(const Offset(0, -32));
        await t.pump();
        await hand.moveBy(const Offset(0, -180));
        await t.pump();
        expect(top(), closeTo(closed - 180, .01));
        await hand.moveBy(const Offset(0, 55));
        await t.pump();
        expect(top(), closeTo(closed - 125, .01));
        await hand.cancel();
        await rest();
        expect(top(), closed);
        await t.tapAt(start);
        await t.pump();
        if (!reduced) {
          await t.pump(const Duration(milliseconds: 112));
          final midway = top();
          expect(midway, inExclusiveRange(50, closed));
          final g = await t.startGesture(Offset(120, midway + 30));
          await t.pump(const Duration(milliseconds: 90));
          expect(top(), closeTo(midway, .01));
          await g.moveBy(const Offset(0, 30));
          await t.pump();
          await t.pump(const Duration(milliseconds: 120));
          expect(top(), closeTo(midway + 30, .01));
          await g.moveBy(const Offset(0, 45));
          await t.pump();
          expect(top(), closeTo(midway + 75, .01));
          await g.cancel();
        }
        await rest();
        final panel = top();
        expect(panel, greaterThan(50));
        if (scale > 1) {
          expect(find.byIcon(Icons.expand_less), findsNothing);
          expect(
            t.widget<ListView>(find.byType(ListView).last).childrenDelegate.estimatedChildCount,
            0,
          );
        }
        final stamps = t.getBottomLeft(find.text('0:45')).dy;
        for (final icon in [Icons.shuffle_rounded, Icons.lyrics_outlined]) {
          expect(t.getCenter(find.byIcon(icon)).dy - 24 - stamps, greaterThanOrEqualTo(7.9));
        }
        await t.tap(find.byTooltip(fr ? 'Lire' : 'Play'));
        await rest();
        expect(toggles, 1);

        await t.tap(find.byIcon(Icons.lyrics_outlined));
        await rest();
        expect(top(), closeTo(50, .01));
        expect(find.text(fr ? 'Quand la nuit descend' : 'When the evening falls'), findsOneWidget);
        final pull = await t.startGesture(const Offset(90, 75));
        await pull.moveBy(const Offset(0, 35));
        await t.pump();
        await pull.moveBy(const Offset(0, 52));
        await t.pump();
        await pull.cancel();
        await rest();
        expect(top(), closeTo(50, .01));
        expect(find.text(fr ? 'Quand la nuit descend' : 'When the evening falls'), findsOneWidget);
        expect(find.byIcon(Icons.download_rounded), findsNothing);
        expect(t.getCenter(find.byIcon(Icons.lyrics_outlined)).dy, lessThan(105));
        await t.tap(find.byIcon(Icons.lyrics_outlined));
        await rest();
        expect(top(), panel);
        expect(find.byIcon(Icons.download_rounded), findsOneWidget);
        await t.tap(find.byIcon(Icons.lyrics_outlined));
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        await t.binding.handlePopRoute();
        await rest();
        expect(top(), panel);
        if (scale == 1) {
          final lift = await t.startGesture(t.getCenter(find.text('À suivre')));
          await lift.moveBy(const Offset(0, -35));
          await t.pump();
          await lift.moveBy(const Offset(0, -390));
          await t.pump();
          await lift.up();
          await rest();
        } else {
          await t.tap(find.text(fr ? 'À suivre' : 'Up next'));
          await rest();
        }
        expect(top(), closeTo(50, .01));
        await t.tap(find.text('Mirage').last);
        await rest();
        expect(chosen, tracks[6]);
        await t.drag(find.byType(ListView), const Offset(0, -200));
        await rest();
        expect(top(), closeTo(50, .01));
        expect(t.widget<ListView>(find.byType(ListView)).controller!.offset, greaterThan(0));
        await t.binding.handlePopRoute();
        await rest();
        expect(top(), panel);
        await t.binding.handlePopRoute();
        await rest();
        expect(top(), closed);
        await t.pumpWidget(const SizedBox());
      }
    });
  }
}
