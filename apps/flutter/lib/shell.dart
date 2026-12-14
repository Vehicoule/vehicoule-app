import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'home.dart';
import 'playback.g.dart';
import 'strings.dart';

class CompactShell extends StatefulWidget {
  const CompactShell({
    super.key,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    this.miniPlayer,
    this.message,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final Widget? miniPlayer;
  final String? message;

  @override
  State<CompactShell> createState() => _CompactShellState();
}

class _CompactShellState extends State<CompactShell> {
  int _tab = 0;
  int _world = 0;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _navigate(int index) => setState(() => _tab = index);

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final top = media.padding.top + 6;
    final header = top + 65;
    final bannerHeight = math.max(320.0, header + 64 + 8 * media.textScaler.scale(16));
    final home = _world == 0 && _tab == 0;
    final featured = home && widget.tracks.length >= 5;
    final dark = theme.brightness == Brightness.dark;
    final feed = MusicHome(
      scroll: _scroll,
      header: header,
      bannerHeight: bannerHeight,
      tracks: widget.tracks,
      current: widget.current,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _navigate(0);
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: ListenableBuilder(
            listenable: _scroll,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Visibility(visible: home, maintainState: true, child: feed),
                if (!home) Center(child: Text(s.noContent)),
              ],
            ),
            builder: (context, child) {
              final offset = _scroll.hasClients ? _scroll.offset : 0.0;
              final solid = featured
                  ? 1 - MusicHome.bannerOpacity(bannerHeight - header - offset)
                  : 1.0;
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value:
                    (dark || solid < .35 ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                        .copyWith(
                          statusBarColor: Colors.transparent,
                          systemNavigationBarColor: Colors.transparent,
                          systemNavigationBarIconBrightness: dark
                              ? Brightness.light
                              : Brightness.dark,
                        ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    child!,
                    Positioned(top: top, left: 14, right: 14, child: _header(context, solid)),
                  ],
                ),
              );
            },
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.message != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(padding: const EdgeInsets.all(8), child: Text(widget.message!)),
                ),
              AnimatedSize(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : Durations.medium2,
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: widget.miniPlayer ?? const SizedBox(width: double.infinity),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: NavigationBar(
                  height: 76,
                  indicatorColor: theme.colorScheme.surface,
                  elevation: 0,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  selectedIndex: _tab,
                  onDestinationSelected: _navigate,
                  destinations: [
                    NavigationDestination(icon: const Icon(Icons.home_rounded), label: s.home),
                    NavigationDestination(
                      icon: const Icon(Icons.explore_rounded),
                      label: s.explore,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.library_books_rounded),
                      label: s.library,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, double solid) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final face = solid > .5 ? colors.onSurface : Colors.white;
    final active = solid > .5 ? colors.onPrimary : Colors.black;
    const icons = [
      Icons.music_note_rounded,
      Icons.smart_display_rounded,
      Icons.auto_stories_rounded,
    ];
    Widget group(List<Widget> buttons) => ClipRSuperellipse(
      borderRadius: BorderRadius.circular(26),
      child: BackdropFilter.grouped(
        enabled: solid < 1,
        filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
        child: Material(
          animationDuration: Duration.zero,
          color: Color.lerp(const Color(0x94080a0e), colors.surfaceContainerLow, solid),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final label = bounds.maxWidth >= 332 && MediaQuery.textScalerOf(context).scale(14) <= 17;
        return BackdropGroup(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              group([
                for (final (i, name) in s.universes.indexed)
                  Semantics(
                    selected: _world == i,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: label && _world == i ? 1 : 0),
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : Durations.medium2,
                      curve: Curves.easeOutCubic,
                      builder: (context, amount, _) => TextButton(
                        style: TextButton.styleFrom(
                          backgroundColor: _world == i ? face : Colors.transparent,
                          foregroundColor: _world == i ? active : face,
                          padding: EdgeInsets.zero,
                          fixedSize: Size(label ? 48 + 64 * amount : 48, 48),
                          animationDuration: Duration.zero,
                          minimumSize: const Size.square(48),
                        ),
                        onPressed: () => setState(() => _world = i),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icons[i], size: 22, semanticLabel: name),
                            if (label)
                              Flexible(
                                child: ExcludeSemantics(
                                  child: ClipRect(
                                    child: Align(
                                      widthFactor: amount,
                                      alignment: Alignment.centerLeft,
                                      child: Opacity(
                                        opacity: amount,
                                        child: Padding(
                                          padding: const EdgeInsets.only(left: 4),
                                          child: Text(
                                            name,
                                            maxLines: 1,
                                            softWrap: false,
                                            overflow: TextOverflow.fade,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ]),
              group([
                IconButton(
                  tooltip: s.search,
                  onPressed: null,
                  disabledColor: face,
                  icon: const Icon(Icons.search_rounded),
                ),
                IconButton(
                  tooltip: s.settings,
                  onPressed: null,
                  disabledColor: face,
                  icon: const Icon(Icons.settings_outlined, size: 22),
                ),
              ]),
            ],
          ),
        );
      },
    );
  }
}
