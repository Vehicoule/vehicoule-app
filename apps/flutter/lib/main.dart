import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'mini_player.dart';
import 'playback.g.dart';
import 'shell.dart';
import 'strings.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Google Sans Flex',
    ], await rootBundle.loadString('fonts/OFL.txt'));
  });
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
  final Future<PlaybackProblem?> Function(PlaybackCommand) send;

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
  List<Track> _choices = const [];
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
          _choices = event.choices ?? _choices;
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

  Future<void> _send(PlaybackAction action, Player displayed, [Track? target]) async {
    // Events can replace the selection before Flutter rebuilds the controls.
    final player = _player;
    if (!mounted ||
        player == null ||
        player.track?.id != displayed.track?.id ||
        player.loadId != displayed.loadId ||
        player.selected != displayed.selected ||
        (displayed.selected && !_ready)) {
      return;
    }
    final item = target ?? displayed.track!;
    if (target != null && !_choices.contains(target)) return;
    if (action == PlaybackAction.toggle && player.playing != displayed.playing) return;
    if (action == PlaybackAction.favorite &&
        item.id == player.track?.id &&
        item.liked != player.track?.liked) {
      return;
    }
    final connections = _connections;
    final start = action == PlaybackAction.start && !displayed.selected ? Object() : null;
    if (start != null) {
      if (_start != null) return;
      setState(() => _start = start);
    }
    PlaybackProblem? problem;
    try {
      problem = await widget.send(
        PlaybackCommand(
          action: action,
          mediaId: item.id,
          selectedId: displayed.selected ? displayed.track!.id : null,
          loadId: displayed.loadId,
          playing: displayed.playing,
          liked: item.liked,
        ),
      );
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
    final player = _player;
    final track = player?.track;
    final playing = player?.playing == true;
    final selected = player?.selected == true;
    final toggle = selected
        ? (_ready ? () => _send(PlaybackAction.toggle, player!) : null)
        : (_start != null ? null : () => _send(PlaybackAction.start, player!));
    final message = switch (_problem) {
      null => player != null && track == null ? strings.empty : null,
      PlaybackProblem.disconnected => strings.disconnected,
      PlaybackProblem.storage => _favoriteFailed ? strings.favoriteFailed : strings.storage,
      PlaybackProblem.offline => strings.offline,
      PlaybackProblem.unavailable => strings.unavailable,
      PlaybackProblem.failed => strings.failed,
    };
    return CompactShell(
      tracks: _choices.isNotEmpty ? _choices : [?track],
      current: selected ? track : null,
      playing: playing,
      message: message,
      play: (item) {
        if (player == null || toggle == null) return null;
        if (item.id == track?.id) return toggle;
        return () => _send(PlaybackAction.start, player, item);
      },
      favorite: (item) {
        if (player == null || (selected && !_ready)) return null;
        return () => _send(PlaybackAction.favorite, player, _choices.isEmpty ? null : item);
      },
      miniPlayer: !selected || track == null
          ? null
          : MiniPlayer(
              title: track.title,
              artist: track.artist,
              artwork: track.artworkAsset,
              playing: playing,
              liked: track.liked,
              progress: _progress,
              onToggle: toggle,
              onLike: _ready ? () => _send(PlaybackAction.favorite, player!) : null,
            ),
    );
  }
}
