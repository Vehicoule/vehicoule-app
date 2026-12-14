import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'mini_player.dart';
import 'playback.g.dart';
import 'strings.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final android = defaultTargetPlatform == TargetPlatform.android;
  if (android) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(
    MaterialApp(
      title: 'Vehicoule',
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      darkTheme: playerTheme(Brightness.dark),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      home: android
          ? PlaybackShell(events: playbackEvents(), send: PlaybackApi().send)
          : const Scaffold(body: Center(child: Text('Vehicoule'))),
    ),
  );
}

class PlaybackShell extends StatefulWidget {
  const PlaybackShell({super.key, required this.events, required this.send});

  final Stream<PlaybackEvent> events;
  final Future<PlaybackProblem?> Function(PlaybackAction, String) send;

  @override
  State<PlaybackShell> createState() => _PlaybackShellState();
}

class _PlaybackShellState extends State<PlaybackShell> {
  final _progress = ValueNotifier(0.0);
  late final StreamSubscription<PlaybackEvent> _subscription;
  bool _ready = false;
  Object? _start;
  int _connections = 0;
  Player? _player;
  PlaybackProblem? _problem;
  bool _favoriteFailed = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.events.listen(
      _receive,
      onError: (Object error) => setState(() => _problem = PlaybackProblem.disconnected),
    );
  }

  void _receive(PlaybackEvent event) {
    switch (event) {
      case Position():
        if (_player?.selected == true && event.loadId == _player?.loadId) {
          _progress.value = event.fraction.clamp(0, 1);
        }
      case Connection():
        setState(() {
          if (event.ready) {
            _connections++;
            if (_problem == PlaybackProblem.disconnected) _problem = null;
          } else if (!_ready) {
            // A new activity starts disconnected, even if the old one never connected.
            _start = null;
          }
          _ready = event.ready;
        });
      case Player():
        if (!event.selected ||
            _player?.loadId != event.loadId ||
            _player?.track?.id != event.track?.id) {
          _progress.value = 0;
        }
        setState(() {
          if (event.selected || event.problem != null || _player?.track?.id != event.track?.id) {
            _start = null;
          }
          _player = event;
          _problem = event.problem;
          _favoriteFailed = false;
        });
    }
  }

  @override
  void dispose() {
    _subscription.cancel();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _send(PlaybackAction action) async {
    final player = _player!;
    final connections = _connections;
    final start = action == PlaybackAction.start ? Object() : null;
    if (start != null) {
      if (_start != null) return;
      setState(() => _start = start);
    }
    PlaybackProblem? problem;
    try {
      problem = await widget.send(action, player.track!.id);
    } on PlatformException {
      problem = PlaybackProblem.disconnected;
    }
    // A reply acknowledges admission. Only a snapshot changes transport.
    if (!mounted || problem == null) return;
    if (start != null) {
      if (_start != start) return;
    } else if (_player != player || (_ready && connections != _connections)) {
      return;
    }
    setState(() {
      if (start != null) _start = null;
      _problem = problem;
      _favoriteFailed = action == PlaybackAction.favorite && problem == PlaybackProblem.storage;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final player = _player;
    final track = player?.track;
    final playing = player?.playing == true;
    final selected = player?.selected == true;
    final toggle = selected
        ? (_ready ? () => _send(PlaybackAction.toggle) : null)
        : (_start != null ? null : () => _send(PlaybackAction.start));
    final message = switch (_problem) {
      null => player != null && track == null ? strings.empty : null,
      PlaybackProblem.disconnected => strings.disconnected,
      PlaybackProblem.storage => _favoriteFailed ? strings.favoriteFailed : strings.storage,
      PlaybackProblem.offline => strings.offline,
      PlaybackProblem.unavailable => strings.unavailable,
      PlaybackProblem.failed => strings.failed,
    };
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          (theme.brightness == Brightness.dark
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark)
              .copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: Colors.transparent,
              ),
      child: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 20),
                child: Row(
                  spacing: 10,
                  children: [
                    const Icon(Icons.music_note_rounded),
                    Flexible(child: Text(strings.localMusic, style: theme.textTheme.titleLarge)),
                  ],
                ),
              ),
              if (track != null)
                Material(
                  color: selected ? colors.surfaceContainerHigh : colors.surface,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    enabled: toggle != null,
                    onTap: toggle,
                    minTileHeight: 76,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    horizontalTitleGap: 12,
                    leading: Cover(asset: track.artworkAsset, size: 54),
                    title: Text(track.title, style: theme.textTheme.titleMedium),
                    subtitle: Text(track.artist, style: theme.textTheme.bodyMedium),
                    trailing: Icon(
                      playing ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                      semanticLabel: playing ? strings.pause : strings.play,
                    ),
                  ),
                ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    message,
                    style: TextStyle(
                      color: _problem == null ? colors.onSurfaceVariant : colors.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        bottomNavigationBar: !selected || track == null
            ? null
            : SafeArea(
                child: MiniPlayer(
                  title: track.title,
                  artist: track.artist,
                  artwork: track.artworkAsset,
                  playing: playing,
                  liked: track.liked,
                  progress: _progress,
                  onToggle: toggle,
                  onLike: _ready ? () => _send(PlaybackAction.favorite) : null,
                ),
              ),
      ),
    );
  }
}
