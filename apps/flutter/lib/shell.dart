import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'home.dart';
import 'playback.g.dart';
import 'strings.dart';
import 'theme.dart';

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
  String? _query;
  final _scroll = ScrollController();
  final _results = ScrollController(keepScrollOffset: false);
  ThemeMode _mode = ThemeMode.system;
  ThemeData? _theme;

  @override
  void dispose() {
    _scroll.dispose();
    _results.dispose();
    super.dispose();
  }

  void _navigate(int index) {
    setState(() {
      _tab = index;
      _query = null;
    });
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: _theme ?? Theme.of(context),
    child: Builder(builder: _page),
  );

  Widget _page(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final top = media.padding.top + 6;
    final header = top + 65;
    final bannerHeight = math.max(320.0, header + 64 + 8 * media.textScaler.scale(16));
    final home = _world == 0 && _tab == 0;
    final featured = home && _query == null && widget.tracks.length >= 5;
    final dark = theme.brightness == Brightness.dark;
    final query = _query?.trim().toLowerCase();
    Widget feed({bool search = false}) => MusicHome(
      scroll: search ? _results : _scroll,
      header: search ? top + math.max(65.0, media.textScaler.scale(16) * 2 + 24) : header,
      bannerHeight: bannerHeight,
      searching: search,
      tracks: !search
          ? widget.tracks
          : widget.tracks
                .where((t) => '${t.title} ${t.artist}'.toLowerCase().contains(query!))
                .toList(),
      current: widget.current,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );
    return PopScope(
      canPop: _query == null && _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _navigate(_query == null ? 0 : _tab);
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
                Visibility(visible: home && query == null, maintainState: true, child: feed()),
                if (query != null && _world == 0)
                  feed(search: true)
                else if (!home)
                  Center(child: Text(s.noContent)),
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
                    Positioned(
                      top: top,
                      left: 14,
                      right: 14,
                      child: query != null
                          ? SearchBar(
                              autoFocus: true,
                              hintText: s.search,
                              leading: BackButton(onPressed: () => _navigate(_tab)),
                              onChanged: (value) => setState(() => _query = value),
                            )
                          : BackdropGroup(child: _header(context, solid)),
                    ),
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
              if (widget.miniPlayer != null && media.viewInsets.bottom == 0) widget.miniPlayer!,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: NavigationBar(
                  height: 64,
                  elevation: 0,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
                  selectedIndex: _tab,
                  onDestinationSelected: _navigate,
                  destinations: [
                    NavigationDestination(icon: const Icon(Icons.home_rounded), label: s.home),
                    NavigationDestination(icon: const Icon(Icons.apps_rounded), label: s.explore),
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
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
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
        return Row(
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
                        spacing: 4,
                        children: [
                          Icon(icons[i], size: 22, semanticLabel: name),
                          if (label && amount > 0)
                            Flexible(
                              child: ExcludeSemantics(
                                child: Opacity(
                                  opacity: amount,
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.fade,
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
                style: IconButton.styleFrom(foregroundColor: face),
                tooltip: s.search,
                onPressed: () => setState(() => _query = ''),
                icon: Icon(Icons.search_rounded, color: face),
              ),
              PopupMenuButton<ThemeMode>(
                style: IconButton.styleFrom(foregroundColor: face),
                tooltip: s.settings,
                icon: Icon(Icons.settings_outlined, size: 22, color: face),
                position: PopupMenuPosition.under,
                padding: EdgeInsets.zero,
                offset: const Offset(3, 11),
                clipBehavior: Clip.antiAlias,
                onSelected: (mode) => setState(() {
                  _mode = mode;
                  if (mode == ThemeMode.system) {
                    _theme = null;
                  } else {
                    _theme = playerTheme(
                      mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
                    );
                  }
                }),
                itemBuilder: (_) => [
                  for (final (mode, title) in [
                    (ThemeMode.system, s.system),
                    (ThemeMode.light, 'Zinc'),
                    (ThemeMode.dark, 'Graphite'),
                  ])
                    CheckedPopupMenuItem(value: mode, checked: _mode == mode, child: Text(title)),
                ],
              ),
            ]),
          ],
        );
      },
    );
  }
}
