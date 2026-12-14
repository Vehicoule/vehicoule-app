import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'mini_player.dart';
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
  int _universe = 0;
  String? _query;
  String? _artist;
  bool _favorites = false;
  final _scroll = ScrollController(keepScrollOffset: false);
  ThemeMode _mode = ThemeMode.system;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _navigate(int index) {
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    setState(() {
      _tab = index;
      _query = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final brightness = switch (_mode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      _ => Theme.of(context).brightness,
    };
    return Theme(
      data: _mode == ThemeMode.system ? Theme.of(context) : playerTheme(brightness),
      child: LayoutBuilder(builder: _page),
    );
  }

  Widget _page(BuildContext context, BoxConstraints bounds) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final media = MediaQuery.of(context);
    final width = bounds.maxWidth - media.padding.horizontal;
    final top = media.padding.top + 6;
    final scale = media.textScaler.scale(16) / 16;
    final header = top + math.max(56.0, 24 * scale + 12) + 10;
    final banner = math.max(bounds.maxHeight * .30, header + 50 + 92 * scale);
    final featured = _tab == 0 && _universe == 0 && _query == null && widget.tracks.length >= 5;
    final scroll = _scroll;
    final dark = theme.brightness == Brightness.dark;
    return PopScope(
      canPop: _query == null && _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _navigate(_query == null ? 0 : _tab);
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ListenableBuilder(
                listenable: scroll,
                builder: (_, child) {
                  final offset = scroll.hasClients ? scroll.offset : 0.0;
                  final lightIcons = dark || (featured && banner - offset > top);
                  return AnnotatedRegion<SystemUiOverlayStyle>(
                    value: (lightIcons ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                        .copyWith(
                          statusBarColor: Colors.transparent,
                          systemNavigationBarColor: Colors.transparent,
                          systemNavigationBarIconBrightness: dark
                              ? Brightness.light
                              : Brightness.dark,
                        ),
                    child: Stack(
                      children: [
                        if (featured && offset < banner)
                          Positioned(
                            top: -offset,
                            left: 0,
                            right: 0,
                            height: banner,
                            child: child!,
                          ),
                      ],
                    ),
                  );
                },
                child: featured
                    ? ClipRRect(
                        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
                        child: _Photo(widget.tracks.first, banner: true),
                      )
                    : null,
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(12, header, 12, 0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(26),
                  child: ListView(
                    controller: scroll,
                    padding: EdgeInsets.zero,
                    children: [
                      if (_universe != 0)
                        _heading(context, s.noContent)
                      else if (featured)
                        ..._home(context, banner - header, scale, width)
                      else
                        ..._browse(context),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: top,
                left: 16,
                right: 16,
                height: header - top - 10,
                child: _header(context, scale, width),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          bottom: false,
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
                padding: EdgeInsets.symmetric(horizontal: width * .12),
                child: NavigationBar(
                  height: 54,
                  elevation: 0,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  indicatorColor: colors.secondaryContainer,
                  labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
                  selectedIndex: _tab,
                  onDestinationSelected: _navigate,
                  destinations: [
                    NavigationDestination(icon: const Icon(Icons.home_rounded), label: s.home),
                    NavigationDestination(icon: const Icon(Icons.apps_rounded), label: s.explore),
                    NavigationDestination(
                      icon: const Icon(Icons.library_music_rounded),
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

  Widget _header(BuildContext context, double scale, double width) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    const icons = [Icons.music_note_rounded, Icons.movie_rounded, Icons.menu_book_rounded];
    if (_query != null) {
      return SearchBar(
        autoFocus: true,
        hintText: s.search,
        leading: BackButton(onPressed: () => _navigate(_tab)),
        onChanged: (value) => setState(() => _query = value),
      );
    }
    final label = width >= (s.search.length > 7 ? 395 : 350) * scale;
    final buttonStyle = FilledButton.styleFrom(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      textStyle: Theme.of(context).textTheme.titleMedium!.copyWith(fontWeight: FontWeight.w500),
      minimumSize: const Size(54, 56),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              height: double.infinity,
              child: Material(
                color: colors.surface,
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                child: PopupMenuButton<int>(
                  tooltip: s.universes[_universe],
                  initialValue: _universe,
                  onSelected: (index) {
                    setState(() => _universe = index);
                    _navigate(_tab);
                  },
                  itemBuilder: (_) => [
                    for (final (i, title) in s.universes.indexed)
                      PopupMenuItem(
                        value: i,
                        child: Row(spacing: 10, children: [Icon(icons[i]), Text(title)]),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        if (width > 380 || scale < 1.5) Icon(icons[_universe]),
                        Flexible(
                          child: Text(
                            s.universes[_universe],
                            style: Theme.of(context).textTheme.titleMedium!
                                .copyWith(fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: () {
            _scroll.jumpTo(0);
            setState(() => _query = '');
          },
          style: buttonStyle.copyWith(
            padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: label ? 20 : 14)),
            shape: const WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: BorderRadius.horizontal(
                  left: Radius.circular(36),
                  right: Radius.circular(4),
                ),
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Icon(Icons.search_rounded, semanticLabel: label ? null : s.search, size: 24),
              if (label) Text(s.search),
            ],
          ),
        ),
        const SizedBox(width: 2),
        Material(
          color: colors.surface,
          borderRadius: const BorderRadius.horizontal(
            left: Radius.circular(4),
            right: Radius.circular(36),
          ),
          clipBehavior: Clip.antiAlias,
          child: PopupMenuButton<ThemeMode>(
            tooltip: s.settings,
            initialValue: _mode,
            onSelected: (mode) => setState(() => _mode = mode),
            itemBuilder: (_) => [
              PopupMenuItem(value: ThemeMode.system, child: Text(s.system)),
              const PopupMenuItem(value: ThemeMode.light, child: Text('Zinc')),
              const PopupMenuItem(value: ThemeMode.dark, child: Text('Graphite')),
            ],
            child: const SizedBox(width: 56, child: Icon(Icons.settings_outlined)),
          ),
        ),
      ],
    );
  }

  List<Widget> _home(BuildContext context, double height, double scale, double width) {
    final s = Strings.of(context);
    final tracks = widget.tracks;
    final lead = tracks.first;
    final active = widget.current?.id == lead.id && widget.playing;
    final theme = Theme.of(context);
    final roomy = scale > 1.22 || width < 355;
    final text = theme.textTheme;
    final listen = DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: theme.scaffoldBackgroundColor,
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: FilledButton.icon(
          onPressed: widget.play(lead),
          icon: Icon(active ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 24),
          label: Text(active ? s.pause : s.listen),
          style: FilledButton.styleFrom(
            minimumSize: const Size(144, 56),
            textStyle: text.titleMedium!.copyWith(fontWeight: FontWeight.w500),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          ),
        ),
      ),
    );
    return [
      SizedBox(
        height: height - 32,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                s.discovery,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge!.copyWith(color: Colors.white),
              ),
              Text(
                lead.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.displayMedium!.copyWith(
                  fontSize: roomy ? 37 : 46,
                  color: Colors.white,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -1.6,
                  height: 1.15,
                ),
              ),
              Text(
                lead.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium!.copyWith(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
      if (roomy)
        Align(alignment: Alignment.centerRight, child: listen)
      else
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Transform.translate(
                offset: const Offset(0, 20),
                child: _heading(context, s.repeat, top: 0),
              ),
            ),
            listen,
          ],
        ),
      if (roomy) _heading(context, s.repeat, top: 4) else const SizedBox(height: 20),
      ..._rows(context, tracks.sublist(1, 3)),
      _heading(context, s.forYou),
      _pair(context, tracks[3], tracks[4]),
      if (tracks.length > 5) ...[const SizedBox(height: 12), _card(context, tracks[5], wide: true)],
      if (tracks.length > 6) ...[_heading(context, s.more), ..._rows(context, tracks.sublist(6))],
    ];
  }

  List<Widget> _browse(BuildContext context) {
    final s = Strings.of(context);
    final query = _query?.trim().toLowerCase();
    final tracks = widget.tracks.where((t) {
      if (query != null) return '${t.title} ${t.artist}'.toLowerCase().contains(query);
      if (_tab == 1) return _artist == null || t.artist == _artist;
      return _tab != 2 || !_favorites || t.liked;
    }).toList();
    if (_tab == 2) tracks.sort((a, b) => a.title.compareTo(b.title));
    return [
      if (query == null && _tab != 0) ...[
        _heading(context, _tab == 1 ? s.explore : s.library, top: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              if (_tab == 1)
                for (final name in <String?>{null, ...widget.tracks.map((t) => t.artist)})
                  ChoiceChip(
                    label: Text(name ?? s.all),
                    selected: _artist == name,
                    onSelected: (_) => setState(() => _artist = name),
                  )
              else
                FilterChip(
                  label: Text(s.favorites),
                  selected: _favorites,
                  avatar: const Icon(Icons.favorite_rounded),
                  onSelected: (v) => setState(() => _favorites = v),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
      ],
      if (tracks.isEmpty && widget.message == null && (query != null || _tab != 0))
        _heading(context, s.noResults),
      if (_tab == 1 && query == null)
        for (var i = 0; i < tracks.length; i += 2)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _pair(context, tracks[i], tracks.elementAtOrNull(i + 1)),
          )
      else
        ..._rows(context, tracks),
    ];
  }

  Widget _heading(BuildContext context, String title, {double top = 24}) => Padding(
    padding: EdgeInsets.fromLTRB(6, top, 6, 10),
    child: Text(
      title,
      style: Theme.of(context).textTheme.headlineSmall!
          .copyWith(fontWeight: FontWeight.w500, letterSpacing: -.7),
    ),
  );

  Iterable<Widget> _rows(BuildContext context, List<Track> tracks) sync* {
    final theme = Theme.of(context);
    final s = Strings.of(context);
    const outer = Radius.circular(18);
    const inner = Radius.circular(4);
    for (final (index, t) in tracks.indexed) {
      final current = t.id == widget.current?.id;
      final play = widget.play(t);
      yield Padding(
        padding: EdgeInsets.only(top: index == 0 ? 0 : 2),
        child: Material(
          color: current ? theme.colorScheme.surfaceContainerHigh : theme.colorScheme.surface,
          borderRadius: BorderRadius.vertical(
            top: index == 0 ? outer : inner,
            bottom: index == tracks.length - 1 ? outer : inner,
          ),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            minTileHeight: 72,
            horizontalTitleGap: 12,
            leading: Cover(asset: t.artworkAsset, size: 52),
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
            enabled: play != null,
            onTap: play,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (current && widget.playing)
                  Icon(Icons.graphic_eq_rounded, size: 18, semanticLabel: s.playing),
                IconButton(
                  tooltip: t.liked ? s.removeFavorite : s.addFavorite,
                  isSelected: t.liked,
                  onPressed: widget.favorite(t),
                  selectedIcon: const Icon(Icons.favorite_rounded),
                  icon: const Icon(Icons.favorite_border_rounded),
                ),
              ],
            ),
          ),
        ),
      );
    }
  }

  Widget _pair(BuildContext context, Track first, Track? second) => Row(
    spacing: 12,
    children: [
      Expanded(child: _card(context, first)),
      Expanded(child: second == null ? const SizedBox.shrink() : _card(context, second)),
    ],
  );

  Widget _card(BuildContext context, Track track, {bool wide = false}) {
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final play = widget.play(track);
    final current = track.id == widget.current?.id;
    final s = Strings.of(context);
    return Semantics(
      button: true,
      enabled: play != null,
      selected: current,
      onTapHint: current && widget.playing ? s.pause : s.play,
      label: '${track.title}, ${track.artist}',
      onTap: play,
      excludeSemantics: true,
      child: AspectRatio(
        aspectRatio: (wide ? 2.15 : 1) / math.max(1.0, scale * .8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _Photo(track),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleLarge!.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium!.copyWith(color: Colors.white),
                    ),
                  ],
                ),
              ),
              if (current)
                Positioned(
                  right: 12,
                  top: 12,
                  child: CircleAvatar(
                    radius: 16,
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    child: Icon(
                      widget.playing ? Icons.graphic_eq_rounded : Icons.pause_rounded,
                      size: 18,
                    ),
                  ),
                ),
              if (play == null) const ColoredBox(color: Colors.black38),
              Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: play),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Photo extends StatelessWidget {
  const _Photo(this.track, {this.banner = false});
  final Track track;
  final bool banner;

  @override
  Widget build(BuildContext context) {
    final asset = track.artworkAsset;
    return LayoutBuilder(
      builder: (context, size) => Stack(
        fit: StackFit.expand,
        children: [
          if (asset != null)
            Image.asset(
              asset,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              cacheWidth: (size.maxWidth * MediaQuery.devicePixelRatioOf(context)).ceil(),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: banner
                    ? const [Colors.black54, Color(0x33000000), Colors.black87]
                    : const [Colors.transparent, Color(0x22000000), Colors.black87],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
