import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
import 'player_sheet.dart';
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

// A first selection may start Media3 while idle, but requires a live event stream.
enum _Link { idle, ready, lost }

class _PlaybackShellState extends State<PlaybackShell> {
  final _progress = ValueNotifier<Position?>(null);
  late final StreamSubscription<PlaybackEvent> _subscription;
  _Link _link = _Link.idle;
  Object? _start;
  int _startMaxConnections = 0;
  int _connections = 0;
  int _snapshots = 0;
  Player? _player;
  List<Track> _choices = const [];
  ({PlaybackAction action, PlaybackProblem problem})? _failure;

  @override
  void initState() {
    super.initState();
    _subscription = widget.events.listen(
      _receive,
      onError: (Object _) => _loseStream(),
      onDone: _loseStream,
    );
  }

  void _loseStream() {
    setState(() {
      _link = _Link.lost;
      _connections++;
      _start = null;
      _failure = null;
    });
  }

  void _receive(PlaybackEvent event) {
    switch (event) {
      case Position():
        if (_link != _Link.lost &&
            _player?.selected == true &&
            _player?.track != null &&
            event.loadId == _player?.loadId) {
          _progress.value = event;
        }
      case Connection():
        setState(() {
          if (event.ready) {
            _connections++;
            if (_start != null && _connections > _startMaxConnections) {
              _start = null;
            }
            _failure = null;
          } else if (_link != _Link.ready) {
            // A new activity starts disconnected, even if the old one never connected.
            _start = null;
          }
          _link = event.ready ? _Link.ready : _Link.idle;
        });
      case Player():
        final previous = _player;
        final trackChanged = previous?.track?.id != event.track?.id;
        if (!event.selected || previous?.loadId != event.loadId || trackChanged) {
          _progress.value = null;
        }
        setState(() {
          if (event.selected ||
              trackChanged ||
              (event.problem != null && event.problem != previous?.problem)) {
            _start = null;
          }
          _snapshots++;
          _player = event;
          _choices = event.choices ?? _choices;
          _failure = null;
        });
    }
  }

  @override
  void dispose() {
    _subscription.cancel();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _send(
    int connections,
    PlaybackAction action,
    Player displayed, {
    Track? target,
    int? positionMs,
  }) async {
    // Events can replace the selection before Flutter rebuilds the controls.
    final player = _player;
    final selectedId = displayed.selected ? displayed.track?.id : null;
    final item = target ?? displayed.track;
    if (!mounted ||
        connections != _connections ||
        _link == _Link.lost ||
        player == null ||
        item == null ||
        player.track?.id != displayed.track?.id ||
        player.loadId != displayed.loadId ||
        player.selected != displayed.selected ||
        (displayed.selected && (_link != _Link.ready || selectedId == null))) {
      return;
    }
    if (target != null && !_choices.contains(target)) return;
    if (action == PlaybackAction.toggle && player.playing != displayed.playing) {
      return;
    }
    if (action == PlaybackAction.favorite &&
        item.id == player.track?.id &&
        item.liked != player.track?.liked) {
      return;
    }
    if (action == PlaybackAction.seek &&
        (!displayed.selected ||
            !displayed.seekable ||
            !player.seekable ||
            positionMs == null ||
            positionMs < 0)) {
      return;
    }
    final snapshot = _snapshots;
    final start = action == PlaybackAction.start && !displayed.selected ? Object() : null;
    if (start != null) {
      if (_start != null) return;
      setState(() {
        _start = start;
        _startMaxConnections = _link == _Link.ready ? connections : connections + 1;
      });
    }
    PlaybackProblem? problem;
    try {
      problem = await widget.send(
        PlaybackCommand(
          action: action,
          mediaId: item.id,
          selectedId: selectedId,
          loadId: displayed.loadId,
          playing: displayed.playing,
          liked: item.liked,
          positionMs: positionMs,
        ),
      );
    } on PlatformException {
      problem = PlaybackProblem.disconnected;
    }
    // A reply acknowledges admission. Only a snapshot changes transport.
    if (!mounted || problem == null) return;
    if (start != null) {
      if (_start != start) return;
    } else if (snapshot != _snapshots || connections != _connections) {
      return;
    }
    final failure = (action: action, problem: problem);
    setState(() {
      if (start != null) _start = null;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final player = _player;
    final track = player?.track;
    final choices = _choices;
    final playing = player?.playing == true;
    final selected = player?.selected == true;
    final connections = _connections;
    final ready = _link == _Link.ready;
    final canCommand =
        player != null && _link != _Link.lost && (!selected || (ready && track != null));
    final toggle = !canCommand
        ? null
        : selected
        ? () => _send(connections, PlaybackAction.toggle, player)
        : (_start != null ? null : () => _send(connections, PlaybackAction.start, player));
    final problem = _link == _Link.lost
        ? PlaybackProblem.disconnected
        : _failure?.problem ?? player?.problem;
    final message = switch (problem) {
      null => player != null && track == null ? strings.empty : null,
      PlaybackProblem.disconnected => strings.disconnected,
      PlaybackProblem.storage =>
        _failure?.action == PlaybackAction.favorite ? strings.favoriteFailed : strings.storage,
      PlaybackProblem.offline => strings.offline,
      PlaybackProblem.unavailable => strings.unavailable,
      PlaybackProblem.failed => strings.failed,
    };
    return PlayerSheet(
      tracks: choices.isNotEmpty ? choices : [?track],
      current: selected ? track : null,
      playing: playing,
      message: message,
      play: (item) {
        if (player == null || toggle == null) return null;
        if (item.id == track?.id) return toggle;
        return () => _send(connections, PlaybackAction.start, player, target: item);
      },
      favorite: (item) {
        if (!canCommand) return null;
        return () => _send(
          connections,
          PlaybackAction.favorite,
          player,
          target: choices.isEmpty ? null : item,
        );
      },
      progress: _progress,
      onToggle: toggle,
      onLike: canCommand && selected
          ? () => _send(connections, PlaybackAction.favorite, player)
          : null,
      onSeek: canCommand && selected && player.seekable
          ? (ms) => _send(connections, PlaybackAction.seek, player, positionMs: ms)
          : null,
    );
  }
}
