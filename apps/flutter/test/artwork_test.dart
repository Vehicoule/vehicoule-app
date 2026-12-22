import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/artwork/artwork_scope.dart';
import 'package:vehicoule/artwork/artwork_source.dart';
import 'package:vehicoule/artwork/artwork_store.dart';
import 'package:vehicoule/artwork/host_artwork_image.dart';
import 'package:vehicoule/artwork/pigeon_artwork_source.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';

import 'player_test_support.dart';

class _FakeArtworkApi extends ArtworkApi {
  _FakeArtworkApi(this.handler);

  final Future<ArtworkBytes?> Function(String mediaId) handler;
  final List<String> calls = <String>[];

  @override
  Future<ArtworkBytes?> artworkBytes(String mediaId) {
    calls.add(mediaId);
    return handler(mediaId);
  }
}

class _FakeSource implements ArtworkByteSource {
  _FakeSource(this.handler);

  final Future<ArtworkPayload?> Function(String mediaId) handler;
  final List<String> calls = <String>[];

  @override
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId) {
    calls.add(mediaId);
    return handler(mediaId);
  }
}

ArtworkPayload _payload(int byteCount) => ArtworkPayload(
  bytes: Uint8List.fromList(List.generate(byteCount, (i) => i % 251)),
  accentR: 10,
  accentG: 20,
  accentB: 30,
  accentIsFallback: false,
);

Uint8List _fixtureBytes(String relativePath) =>
    Uint8List.fromList(File(relativePath).readAsBytesSync());

/// Real 256x256 PNG shipped with the macOS runner assets.
const _pngFixture = 'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png';

/// Real 400x400 JPEG served to widget tests through [ArtworkBundle].
const _jpgFixture = 'android/app/src/debug/assets/flutter_assets/sillage.jpg';

Widget _host(Widget child, {ArtworkStore? store}) {
  final scoped = store == null ? child : ArtworkScope(store: store, child: child);
  return MediaQuery(
    data: const MediaQueryData(size: Size(400, 800), devicePixelRatio: 1.0),
    child: Directionality(textDirection: TextDirection.ltr, child: scoped),
  );
}

/// Engine-side decoding runs on the real event loop, outside the fake async
/// clock of widget tests. Resolves [provider] and waits on the real loop until
/// the first frame or an error arrives, returning the [ImageInfo] or the error.
Future<Object?> _resolveOnRealLoop(WidgetTester tester, ImageProvider provider) =>
    tester.runAsync(() async {
      final completer = Completer<Object>();
      final stream = provider.resolve(const ImageConfiguration());
      late final ImageStreamListener listener;
      listener = ImageStreamListener(
        (info, sync) {
          if (!completer.isCompleted) completer.complete(info);
        },
        onError: (error, stack) {
          if (!completer.isCompleted) completer.complete(error);
        },
      );
      stream.addListener(listener);
      final result = await completer.future;
      stream.removeListener(listener);
      return result;
    });

void main() {
  group('parseMediaArtworkId', () {
    test('returns null for null, empty, prefix-only and non-media refs', () {
      expect(parseMediaArtworkId(null), isNull);
      expect(parseMediaArtworkId(''), isNull);
      expect(parseMediaArtworkId('media:'), isNull);
      expect(parseMediaArtworkId('sillage.jpg'), isNull);
      expect(parseMediaArtworkId('assets/media:track-1.png'), isNull);
      expect(parseMediaArtworkId('xmedia:track-1'), isNull);
    });

    test('returns the opaque media ID after the prefix', () {
      expect(parseMediaArtworkId('media:track-1'), 'track-1');
      expect(parseMediaArtworkId('media:abc123'), 'abc123');
      expect(parseMediaArtworkId('media:media:x'), 'media:x');
    });
  });

  group('ArtworkStore', () {
    test('singleflight dedupes concurrent loads for the same media ID', () async {
      final pending = Completer<ArtworkPayload?>();
      final source = _FakeSource((id) => pending.future);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final first = store.load('a');
      final second = store.load('a');
      expect(source.calls, <String>['a']);

      pending.complete(_payload(8));
      final results = await Future.wait(<Future<ArtworkPayload?>>[first, second]);
      expect(results[0], isNotNull);
      expect(identical(results[0], results[1]), isTrue);
      expect(source.calls, <String>['a']);

      // The shared result is cached for later loads.
      expect(identical(await store.load('a'), results[0]), isTrue);
      expect(source.calls, <String>['a']);
    });

    test('different media IDs load independently', () async {
      final source = _FakeSource((id) async => _payload(8));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final results = await Future.wait(<Future<ArtworkPayload?>>[
        store.load('a'),
        store.load('b'),
      ]);
      expect(results, everyElement(isNotNull));
      expect(source.calls, <String>['a', 'b']);
    });

    test('caches positive hits', () async {
      final source = _FakeSource((id) async => _payload(8));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final first = await store.load('a');
      final second = await store.load('a');
      expect(identical(first, second), isTrue);
      expect(source.calls, <String>['a']);
    });

    test('caches negative misses so artless tracks never re-hit the source', () async {
      final source = _FakeSource((id) async => null);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      expect(await store.load('a'), isNull);
      expect(await store.load('a'), isNull);
      expect(source.calls, <String>['a']);
    });

    test('evicts the least recently used entry over the byte budget', () async {
      final source = _FakeSource((id) async => _payload(60));
      final store = ArtworkStore(source, maxEntries: 100, maxBytes: 100);
      addTearDown(store.dispose);

      await store.load('a'); // 60 bytes cached.
      await store.load('b'); // 120 > 100: evicts 'a'.
      expect(source.calls, <String>['a', 'b']);

      await store.load('b'); // Still cached.
      expect(source.calls, <String>['a', 'b']);

      await store.load('a'); // Refetched; evicts 'b'.
      expect(source.calls, <String>['a', 'b', 'a']);

      await store.load('b'); // Was evicted.
      expect(source.calls, <String>['a', 'b', 'a', 'b']);
    });

    test('evicts over the entry budget, counting cached misses', () async {
      final source = _FakeSource((id) async => id == 'miss' ? null : _payload(8));
      final store = ArtworkStore(source, maxEntries: 2, maxBytes: 1024 * 1024);
      addTearDown(store.dispose);

      await store.load('a');
      await store.load('miss');
      await store.load('b'); // Entry budget evicts 'a'.
      expect(source.calls, <String>['a', 'miss', 'b']);

      await store.load('miss'); // Cached miss still served.
      expect(source.calls, <String>['a', 'miss', 'b']);

      await store.load('a'); // Refetched.
      expect(source.calls, <String>['a', 'miss', 'b', 'a']);
    });

    test('cache hits refresh the LRU order', () async {
      final source = _FakeSource((id) async => _payload(8));
      final store = ArtworkStore(source, maxEntries: 2, maxBytes: 1024 * 1024);
      addTearDown(store.dispose);

      await store.load('a');
      await store.load('b');
      await store.load('a'); // Hit: 'a' becomes most recently used.
      await store.load('c'); // Evicts 'b', not 'a'.
      expect(source.calls, <String>['a', 'b', 'c']);

      await store.load('a'); // Still cached.
      expect(source.calls, <String>['a', 'b', 'c']);

      await store.load('b'); // Was evicted.
      expect(source.calls, <String>['a', 'b', 'c', 'b']);
    });

    test('payloads over the byte budget are returned but never cached', () async {
      final source = _FakeSource((id) async => _payload(200));
      final store = ArtworkStore(source, maxEntries: 10, maxBytes: 100);
      addTearDown(store.dispose);

      expect(await store.load('a'), isNotNull);
      expect(await store.load('a'), isNotNull);
      expect(source.calls, <String>['a', 'a']);
    });

    test('evict drops a cached entry so the next load refetches', () async {
      final source = _FakeSource((id) async => _payload(8));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await store.load('a');
      store.evict('a');
      store.evict('missing'); // No-op, does not throw.
      await store.load('a');
      expect(source.calls, <String>['a', 'a']);
    });

    test('epochFor stays strictly monotonic across evict then clear', () {
      final store = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);

      final e0 = store.epochFor('a');
      store.evict('a');
      final e1 = store.epochFor('a');
      store.clear();
      final e2 = store.epochFor('a');
      store.evict('a');
      final e3 = store.epochFor('a');

      expect(e1, greaterThan(e0));
      expect(e2, greaterThan(e1));
      expect(e3, greaterThan(e2));
    });

    test('evict invalidates an in-flight load without caching its result', () async {
      final pending = Completer<ArtworkPayload?>();
      var call = 0;
      final source = _FakeSource((id) => ++call == 1 ? pending.future : Future.value(_payload(8)));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final inflight = store.load('a');
      store.evict('a');
      expect(await inflight, isNull);

      pending.complete(_payload(8));
      await Future<void>.delayed(Duration.zero);

      // The invalidated result was never cached: the next load refetches.
      expect(await store.load('a'), isNotNull);
      expect(source.calls, <String>['a', 'a']);
    });

    test('clear drops cached hits and misses', () async {
      final source = _FakeSource((id) async => id == 'miss' ? null : _payload(8));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await store.load('a');
      await store.load('miss');
      store.clear();
      await store.load('a');
      await store.load('miss');
      expect(source.calls, <String>['a', 'miss', 'a', 'miss']);
    });

    test('clear invalidates in-flight loads without caching their results', () async {
      final pending = Completer<ArtworkPayload?>();
      var call = 0;
      final source = _FakeSource((id) => ++call == 1 ? pending.future : Future.value(_payload(8)));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final inflight = store.load('a');
      store.clear();
      expect(await inflight, isNull);

      pending.complete(_payload(8));
      await Future<void>.delayed(Duration.zero);

      expect(await store.load('a'), isNotNull);
      expect(source.calls, <String>['a', 'a']);
    });

    test('dispose clears cached entries and stops serving loads', () async {
      final source = _FakeSource((id) async => _payload(8));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await store.load('a');
      store.dispose();
      expect(await store.load('a'), isNull);
      expect(await store.load('b'), isNull);
      expect(source.calls, <String>['a']);
    });

    test('dispose invalidates in-flight loads without caching their results', () async {
      final pending = Completer<ArtworkPayload?>();
      final source = _FakeSource((id) => pending.future);
      final store = ArtworkStore(source);

      final inflight = store.load('a');
      store.dispose();
      expect(await inflight, isNull);

      pending.complete(_payload(8));
      await Future<void>.delayed(Duration.zero);

      expect(await store.load('a'), isNull);
      expect(source.calls, <String>['a']);
    });

    test('source errors propagate and are not cached', () async {
      final source = _FakeSource((id) async => throw StateError('boom'));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await expectLater(store.load('a'), throwsStateError);
      await expectLater(store.load('a'), throwsStateError);
      expect(source.calls, <String>['a', 'a']);
    });

    test('concurrent waiters share one failed source call', () async {
      final pending = Completer<ArtworkPayload?>();
      final source = _FakeSource((id) => pending.future);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final first = store.load('a');
      final second = store.load('a');
      final firstCheck = expectLater(first, throwsStateError);
      final secondCheck = expectLater(second, throwsStateError);
      expect(source.calls, <String>['a']);

      pending.completeError(StateError('boom'));
      await firstCheck;
      await secondCheck;
      expect(source.calls, <String>['a']);
    });
  });

  group('HostArtworkImage', () {
    test('keys compare by store, media ID and target width', () {
      final store = ArtworkStore(_FakeSource((id) async => null));
      final otherStore = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);
      addTearDown(otherStore.dispose);

      final key = HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 64);
      final same = HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 64);
      expect(key, same);
      expect(key.hashCode, same.hashCode);
      expect(key, isNot(HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 32)));
      expect(key, isNot(HostArtworkImage(store: store, mediaId: 'track-2', targetWidth: 64)));
      expect(key, isNot(HostArtworkImage(store: otherStore, mediaId: 'track-1', targetWidth: 64)));
    });
  });

  group('ArtworkScope', () {
    testWidgets('maybeOf exposes the mounted store only', (tester) async {
      final store = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);

      late ArtworkStore? withScope;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              withScope = ArtworkScope.maybeOf(context);
              return const SizedBox.shrink();
            },
          ),
          store: store,
        ),
      );
      expect(withScope, same(store));

      late ArtworkStore? withoutScope;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              withoutScope = ArtworkScope.maybeOf(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(withoutScope, isNull);
    });
  });

  group('Cover and CoverBackdrop host artwork wiring', () {
    testWidgets('Cover renders real decoded PNG bytes for media: refs', (tester) async {
      final source = _FakeSource(
        (id) async => ArtworkPayload(
          bytes: _fixtureBytes(_pngFixture),
          accentR: 1,
          accentG: 2,
          accentB: 3,
          accentIsFallback: false,
        ),
      );
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50), store: store));
      await tester.pumpAndSettle();

      // 50 logical px at devicePixelRatio 1.0 quantizes to the 64 px bucket.
      final provider = HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 64);
      final result = await _resolveOnRealLoop(tester, provider);
      expect(result, isA<ImageInfo>());
      final info = result as ImageInfo;
      expect(info.image.width, 64);
      expect(info.image.height, 64);

      await tester.pumpAndSettle();
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, provider);
      expect(image.key, const ValueKey<String?>('media:track-1'));
      expect(image.gaplessPlayback, isTrue);
      expect(image.excludeFromSemantics, isTrue);
      final renderImage = tester.renderObject<RenderImage>(find.byType(RawImage));
      expect(renderImage.image, isNotNull);
      expect(renderImage.image!.width, 64);
      expect(renderImage.image!.height, 64);
      expect(find.byIcon(Icons.music_note_rounded), findsNothing);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);
    });

    testWidgets('CoverBackdrop renders real decoded artwork at the quantized width', (
      tester,
    ) async {
      final source = _FakeSource(
        (id) async => ArtworkPayload(
          bytes: _fixtureBytes(_jpgFixture),
          accentR: 0,
          accentG: 0,
          accentB: 0,
          accentIsFallback: true,
        ),
      );
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(
        _host(
          SizedBox(
            width: 220,
            height: 220,
            child: CoverBackdrop(artworkAsset: 'media:track-1', decodeWidth: 220),
          ),
          store: store,
        ),
      );
      await tester.pumpAndSettle();

      // 220 px quantizes to the 224 px bucket.
      final result = await _resolveOnRealLoop(
        tester,
        HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 224),
      );
      expect(result, isA<ImageInfo>());
      expect((result as ImageInfo).image.width, 224);

      await tester.pumpAndSettle();
      final renderImage = tester.renderObject<RenderImage>(find.byType(RawImage));
      expect(renderImage.image, isNotNull);
      expect(renderImage.image!.width, 224);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);
    });

    testWidgets('identical keys share one decoded image and one source call', (tester) async {
      final source = _FakeSource(
        (id) async => ArtworkPayload(
          bytes: _fixtureBytes(_pngFixture),
          accentR: 0,
          accentG: 0,
          accentB: 0,
          accentIsFallback: true,
        ),
      );
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(
        _host(
          const Column(
            children: [
              Cover(asset: 'media:track-1', size: 50),
              Cover(asset: 'media:track-1', size: 50),
            ],
          ),
          store: store,
        ),
      );
      await tester.pumpAndSettle();
      await _resolveOnRealLoop(
        tester,
        HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 64),
      );
      await tester.pumpAndSettle();

      final renderImages = find
          .byType(RawImage)
          .evaluate()
          .map((element) => element.renderObject! as RenderImage)
          .toList();
      expect(renderImages, hasLength(2));
      expect(renderImages[0].image, isNotNull);
      // Each listener receives a clone handle, so the shared decode shows up
      // as clone-related images rather than one identical instance.
      expect(renderImages[0].image!.isCloneOf(renderImages[1].image!), isTrue);
      expect(source.calls, <String>['track-1']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Cover falls back to the placeholder icon when the source returns null', (
      tester,
    ) async {
      final source = _FakeSource((id) async => null);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50), store: store));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);

      // The cached miss serves rebuilds without re-hitting the source.
      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50), store: store));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);
    });

    testWidgets('Cover falls back to the placeholder icon when the source throws', (tester) async {
      final source = _FakeSource((id) async => throw StateError('boom'));
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50), store: store));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);
    });

    testWidgets('Cover falls back to the placeholder icon for corrupt bytes', (tester) async {
      final source = _FakeSource(
        (id) async => ArtworkPayload(
          bytes: Uint8List.fromList('definitely not an image'.codeUnits),
          accentR: 0,
          accentG: 0,
          accentB: 0,
          accentIsFallback: true,
        ),
      );
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50), store: store));
      await tester.pumpAndSettle();

      final result = await _resolveOnRealLoop(
        tester,
        HostArtworkImage(store: store, mediaId: 'track-1', targetWidth: 64),
      );
      expect(result, isNot(isA<ImageInfo>()));

      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Cover renders the placeholder for media: refs without a mounted scope', (
      tester,
    ) async {
      final source = _FakeSource((id) async => null);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      await tester.pumpWidget(_host(Cover(asset: 'media:track-1', size: 50)));
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(source.calls, isEmpty);
    });

    testWidgets('CoverBackdrop falls back to black87 without artwork', (tester) async {
      final source = _FakeSource((id) async => null);
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      final black87 = find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color == Colors.black87,
      );
      Widget backdrop(String? asset) => SizedBox(
        width: 100,
        height: 100,
        child: CoverBackdrop(artworkAsset: asset, decodeWidth: 100),
      );

      // Source miss with a mounted scope: the Image errorBuilder renders black87.
      await tester.pumpWidget(_host(backdrop('media:track-1'), store: store));
      await tester.pumpAndSettle();
      expect(black87, findsOneWidget);
      expect(tester.takeException(), isNull);

      // No scope mounted: no Image is attempted at all.
      await tester.pumpWidget(_host(backdrop('media:track-1')));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(black87, findsOneWidget);
      expect(tester.takeException(), isNull);

      // A null artwork asset keeps the original placeholder.
      await tester.pumpWidget(_host(backdrop(null)));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(black87, findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(source.calls, <String>['track-1']);
    });

    testWidgets('bundled assets keep the AssetImage + ResizeImage + Expando path', (tester) async {
      final store = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);

      late ImageProvider first;
      late ImageProvider second;
      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: ArtworkBundle(),
          child: _host(
            Builder(
              builder: (context) {
                first = Cover.thumbnail(context, 'sillage.jpg', 50);
                second = Cover.thumbnail(context, 'sillage.jpg', 50);
                return Cover(asset: 'sillage.jpg', size: 50);
              },
            ),
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(first, isA<ResizeImage>());
      expect((first as ResizeImage).width, 64);
      expect(identical(first, second), isTrue);
      // Even with a scope mounted, bundled assets never become HostArtworkImage.
      final image = tester.widget<Image>(find.byType(Image));
      expect(identical(image.image, first), isTrue);

      // The bundled path still decodes for real through the asset bundle.
      final result = await _resolveOnRealLoop(tester, first);
      expect(result, isA<ImageInfo>());
      expect((result as ImageInfo).image.width, 64);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('media: thumbnails quantize to 32 px buckets and reuse equal keys', (tester) async {
      final store = ArtworkStore(_FakeSource((id) async => null));
      final otherStore = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);
      addTearDown(otherStore.dispose);

      late List<HostArtworkImage> bucketed;
      late HostArtworkImage sameA;
      late HostArtworkImage sameB;
      late HostArtworkImage otherMedia;
      late ImageProvider? resolvedMedia;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              bucketed = [
                for (final size in <double>[2, 50, 100.1, 101.9])
                  Cover.thumbnail(context, 'media:track-1', size) as HostArtworkImage,
              ];
              sameA = Cover.thumbnail(context, 'media:track-1', 50) as HostArtworkImage;
              sameB = Cover.thumbnail(context, 'media:track-1', 50) as HostArtworkImage;
              otherMedia = Cover.thumbnail(context, 'media:track-2', 50) as HostArtworkImage;
              resolvedMedia = Cover.resolveImage(context, 'media:track-1', 50);
              return const SizedBox.shrink();
            },
          ),
          store: store,
        ),
      );

      expect(bucketed.map((p) => p.targetWidth).toList(), <int>[32, 64, 128, 128]);
      expect(bucketed.map((p) => p.mediaId).toList(), everyElement('track-1'));
      expect(sameA, sameB);
      expect(sameA.hashCode, sameB.hashCode);
      expect(sameA, isNot(otherMedia));
      expect(resolvedMedia, isA<HostArtworkImage>());

      // A different store produces a different key.
      late HostArtworkImage otherStoreKey;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              otherStoreKey = Cover.thumbnail(context, 'media:track-1', 50) as HostArtworkImage;
              return const SizedBox.shrink();
            },
          ),
          store: otherStore,
        ),
      );
      expect(otherStoreKey, isNot(sameA));

      // Without a scope, media: refs resolve to null while bundled assets resolve.
      late ImageProvider? mediaWithoutScope;
      late ImageProvider? bundledWithoutScope;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              mediaWithoutScope = Cover.resolveImage(context, 'media:track-1', 50);
              bundledWithoutScope = Cover.resolveImage(context, 'sillage.jpg', 50);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(mediaWithoutScope, isNull);
      expect(bundledWithoutScope, isA<ResizeImage>());
    });

    test('PigeonArtworkSource maps ArtworkBytes and rejects empty bytes', () async {
      final api = _FakeArtworkApi((id) async {
        if (id == 'hit') {
          return ArtworkBytes(
            bytes: Uint8List.fromList(<int>[1, 2, 3]),
            accentR: 10,
            accentG: 20,
            accentB: 30,
            accentIsFallback: false,
          );
        }
        if (id == 'empty') {
          return ArtworkBytes(
            bytes: Uint8List(0),
            accentR: 0,
            accentG: 0,
            accentB: 0,
            accentIsFallback: true,
          );
        }
        return null;
      });
      final source = PigeonArtworkSource(api);

      final hit = await source.loadMediaArtwork('hit');
      expect(hit, isNotNull);
      expect(hit!.bytes, Uint8List.fromList(<int>[1, 2, 3]));
      expect(hit.accentR, 10);
      expect(hit.accentG, 20);
      expect(hit.accentB, 30);
      expect(hit.accentIsFallback, isFalse);

      expect(await source.loadMediaArtwork('empty'), isNull);
      expect(await source.loadMediaArtwork('missing'), isNull);
      expect(api.calls, <String>['hit', 'empty', 'missing']);
    });

    testWidgets('VehicouleApp mounts ArtworkScope from artworkApi and artworkThumbnail degrades', (
      tester,
    ) async {
      final api = _FakeArtworkApi((id) async => null);
      ArtworkStore? mountedStore;

      await tester.pumpWidget(
        VehicouleApp(
          artworkApi: api,
          home: Builder(
            builder: (context) {
              mountedStore = ArtworkScope.maybeOf(context);
              return SizedBox.square(
                dimension: 80,
                child: artworkThumbnail(
                  context,
                  artworkAsset: 'media:missing-album',
                  size: 80,
                  fallbackIcon: Icons.album_rounded,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(mountedStore, isNotNull);
      expect(api.calls, <String>['missing-album']);
      expect(find.byIcon(Icons.album_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ArtworkScope resolves from routes pushed onto the root Navigator', (tester) async {
      final api = _FakeArtworkApi((id) async => null);
      ArtworkStore? homeStore;
      ArtworkStore? pushedRouteStore;
      ArtworkStore? sheetStore;

      await tester.pumpWidget(
        VehicouleApp(
          artworkApi: api,
          home: Builder(
            builder: (context) {
              homeStore = ArtworkScope.maybeOf(context);
              return Scaffold(
                body: Center(
                  child: Builder(
                    builder: (context) => TextButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (context) {
                              pushedRouteStore = ArtworkScope.maybeOf(context);
                              return Scaffold(
                                body: Builder(
                                  builder: (context) => TextButton(
                                    onPressed: () {
                                      showModalBottomSheet<void>(
                                        context: context,
                                        builder: (context) {
                                          sheetStore = ArtworkScope.maybeOf(context);
                                          return const SizedBox(height: 200);
                                        },
                                      );
                                    },
                                    child: const Text('open sheet'),
                                  ),
                                ),
                              );
                            },
                          ),
                        );
                      },
                      child: const Text('push'),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(homeStore, isNotNull);

      // Push a route onto the root Navigator.
      await tester.tap(find.text('push'));
      await tester.pumpAndSettle();
      expect(pushedRouteStore, isNotNull);
      expect(identical(pushedRouteStore, homeStore), isTrue);

      // Open a modal bottom sheet from the pushed route.
      await tester.tap(find.text('open sheet'));
      await tester.pumpAndSettle();
      expect(sheetStore, isNotNull);
      expect(identical(sheetStore, homeStore), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('HostArtworkImage clamps downscaling and never upscales small images', (
      tester,
    ) async {
      final bytes = _fixtureBytes(_pngFixture); // 256x256 PNG
      final store = ArtworkStore(
        _FakeSource(
          (id) async => ArtworkPayload(
            bytes: bytes,
            accentR: 1,
            accentG: 2,
            accentB: 3,
            accentIsFallback: false,
          ),
        ),
      );
      addTearDown(store.dispose);

      // targetWidth > intrinsic width (512 > 256): stays at intrinsic 256 px (no upscale).
      final noUpscale = await _resolveOnRealLoop(
        tester,
        HostArtworkImage(store: store, mediaId: 'clamp-track', targetWidth: 512),
      );
      expect(noUpscale, isA<ImageInfo>());
      expect((noUpscale as ImageInfo).image.width, 256);

      // targetWidth < intrinsic width (64 < 256): downscales to 64 px.
      final downscaled = await _resolveOnRealLoop(
        tester,
        HostArtworkImage(store: store, mediaId: 'clamp-track', targetWidth: 64),
      );
      expect(downscaled, isA<ImageInfo>());
      expect((downscaled as ImageInfo).image.width, 64);
    });

    testWidgets(
      'empty media: reference renders placeholder without hitting source or asset bundle',
      (tester) async {
        final source = _FakeSource((id) async => null);
        final store = ArtworkStore(source);
        addTearDown(store.dispose);

        await tester.pumpWidget(_host(const Cover(asset: 'media:', size: 50), store: store));
        await tester.pumpAndSettle();

        expect(find.byType(Image), findsNothing);
        expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
        expect(source.calls, isEmpty);
        expect(await store.load(''), isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Cover recovers after transient host error evicts ImageCache entry', (
      tester,
    ) async {
      final png = _fixtureBytes(_pngFixture);
      var attempts = 0;
      final source = _FakeSource((id) async {
        attempts++;
        if (attempts == 1) throw StateError('transient IO error');
        return ArtworkPayload(
          bytes: png,
          accentR: 12,
          accentG: 34,
          accentB: 56,
          accentIsFallback: false,
        );
      });
      final store = ArtworkStore(source);
      addTearDown(store.dispose);

      // First mount fails transiently and renders placeholder.
      await tester.pumpWidget(_host(const Cover(asset: 'media:flaky', size: 64), store: store));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Unmount and remount the same cover: evicted ImageCache key retries and succeeds.
      await tester.pumpWidget(_host(const SizedBox.shrink(), store: store));
      await tester.pumpWidget(_host(const Cover(asset: 'media:flaky', size: 64), store: store));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.byIcon(Icons.music_note_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PlaybackShell clears ArtworkStore and rotates epoch on libraryRevision change', (
      tester,
    ) async {
      final png = _fixtureBytes(_pngFixture);
      var hasArtwork = false;
      final source = _FakeSource((id) async {
        if (!hasArtwork) return null;
        return ArtworkPayload(
          bytes: png,
          accentR: 9,
          accentG: 8,
          accentB: 7,
          accentIsFallback: false,
        );
      });
      final store = ArtworkStore(source);
      addTearDown(store.dispose);
      final events = StreamController<PlaybackEvent>();
      addTearDown(events.close);

      await tester.pumpWidget(
        VehicouleApp(
          artworkStore: store,
          home: PlaybackShell(events: events.stream, send: (_) async => null),
        ),
      );
      events.add(Connection(ready: true));
      events.add(
        Player(
          selected: true,
          playing: false,
          seekable: true,
          track: Track(
            id: 'reimport-1',
            title: 'Track',
            artist: 'Band',
            liked: false,
            artworkAsset: 'media:reimport-1',
          ),
          choices: const [],
          libraryRevision: 1,
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(source.calls, <String>['reimport-1']);
      final epochBefore = store.epochFor('reimport-1');

      // Re-import bumps libraryRevision to 2; ArtworkStore clears and rotates epoch.
      hasArtwork = true;
      events.add(
        Player(
          selected: true,
          playing: false,
          seekable: true,
          track: Track(
            id: 'reimport-1',
            title: 'Track',
            artist: 'Band',
            liked: false,
            artworkAsset: 'media:reimport-1',
          ),
          choices: const [],
          libraryRevision: 2,
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();

      expect(store.epochFor('reimport-1'), greaterThan(epochBefore));
      expect(source.calls.length, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('PlayerSheet handles media: artwork hit, miss fallback, and up-next precache', (
      tester,
    ) async {
      final png = _fixtureBytes(_pngFixture);
      final source = _FakeSource((id) async {
        if (id == 'present') {
          return ArtworkPayload(
            bytes: png,
            accentR: 10,
            accentG: 20,
            accentB: 30,
            accentIsFallback: false,
          );
        }
        return null;
      });
      final store = ArtworkStore(source);
      addTearDown(store.dispose);
      final progress = ValueNotifier<Position?>(null);
      addTearDown(progress.dispose);

      final tracks = <Track>[
        Track(
          id: 'present',
          title: 'Has Art',
          artist: 'Artist',
          liked: false,
          artworkAsset: 'media:present',
        ),
        Track(
          id: 'missing-1',
          title: 'Missing Next',
          artist: 'Artist',
          liked: false,
          artworkAsset: 'media:missing-1',
        ),
        Track(
          id: 'missing-2',
          title: 'Missing Peek',
          artist: 'Artist',
          liked: false,
          artworkAsset: 'media:missing-2',
        ),
      ];

      await tester.pumpWidget(
        VehicouleApp(
          artworkStore: store,
          home: Scaffold(
            body: PlayerSheet(
              tracks: tracks,
              current: tracks[0],
              playing: false,
              showDetails: true,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();

      expect(source.calls, containsAll(<String>['present', 'missing-1', 'missing-2']));
      expect(tester.takeException(), isNull);

      // Switch current track to one whose media: artwork is missing -> graceful fallback.
      await tester.pumpWidget(
        VehicouleApp(
          artworkStore: store,
          home: Scaffold(
            body: PlayerSheet(
              tracks: tracks,
              current: tracks[1],
              playing: false,
              showDetails: true,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'HostArtworkImage respects targetHeight for BoxFit.cover on tall and landscape artwork',
      (tester) async {
        final squareBytes = _fixtureBytes(_jpgFixture); // 400x400
        final landscapeBytes = await tester.runAsync(() async {
          final recorder = PictureRecorder();
          final canvas = Canvas(recorder);
          canvas.drawRect(const Rect.fromLTWH(0, 0, 320, 180), Paint()..color = Colors.blue);
          final picture = recorder.endRecording();
          final img = await picture.toImage(320, 180);
          final data = await img.toByteData(format: ImageByteFormat.png);
          img.dispose();
          picture.dispose();
          return data!.buffer.asUint8List();
        });

        final store = ArtworkStore(
          _FakeSource((id) async {
            final bytes = id == 'landscape' ? landscapeBytes! : squareBytes;
            return ArtworkPayload(
              bytes: bytes,
              accentR: 1,
              accentG: 2,
              accentB: 3,
              accentIsFallback: false,
            );
          }),
        );
        addTearDown(store.dispose);

        // Tall container (128x256) with 400x400 square image: must decode at 256x256, not 128x128.
        final tallResult = await _resolveOnRealLoop(
          tester,
          HostArtworkImage(store: store, mediaId: 'square', targetWidth: 128, targetHeight: 256),
        );
        expect(tallResult, isA<ImageInfo>());
        final tallImage = (tallResult as ImageInfo).image;
        expect(tallImage.width, 256);
        expect(tallImage.height, 256);

        // Square container (128x128) with 320x180 (16:9) landscape image:
        // scale = max(128/320, 128/180) = 128/180 -> 228x128 (NOT 128x72).
        final landscapeResult = await _resolveOnRealLoop(
          tester,
          HostArtworkImage(store: store, mediaId: 'landscape', targetWidth: 128, targetHeight: 128),
        );
        expect(landscapeResult, isA<ImageInfo>());
        final landscapeImage = (landscapeResult as ImageInfo).image;
        expect(landscapeImage.height, 128);
        expect(landscapeImage.width, greaterThanOrEqualTo(227));

        // Never upscales when intrinsic height < targetHeight (320x180 in 256x256 stays 320x180).
        final noUpscale = await _resolveOnRealLoop(
          tester,
          HostArtworkImage(store: store, mediaId: 'landscape', targetWidth: 256, targetHeight: 256),
        );
        expect(noUpscale, isA<ImageInfo>());
        final fullImage = (noUpscale as ImageInfo).image;
        expect(fullImage.width, 320);
        expect(fullImage.height, 180);
      },
    );

    testWidgets('Cover and CoverBackdrop quantize targetHeight and use FilterQuality.medium', (
      tester,
    ) async {
      final store = ArtworkStore(_FakeSource((id) async => null));
      addTearDown(store.dispose);

      await tester.pumpWidget(
        _host(
          Column(
            children: const [
              Cover(asset: 'media:track-1', size: 50),
              SizedBox(
                width: 120,
                height: 200,
                child: CoverBackdrop(
                  artworkAsset: 'media:track-2',
                  decodeWidth: 120,
                  decodeHeight: 200,
                ),
              ),
            ],
          ),
          store: store,
        ),
      );
      await tester.pump();

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images.length, 2);
      expect(images[0].filterQuality, FilterQuality.medium);
      expect(images[1].filterQuality, FilterQuality.medium);

      final coverProvider = images[0].image as HostArtworkImage;
      expect(coverProvider.targetWidth, 64);
      expect(coverProvider.targetHeight, 64);

      final backdropProvider = images[1].image as HostArtworkImage;
      expect(backdropProvider.targetWidth, 128);
      expect(backdropProvider.targetHeight, 224);
    });
  });
}
