import 'player_sheet.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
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
  final _progress = ValueNotifier<Position?>(null);
  late final StreamSubscription<PlaybackEvent> _subscription;
  bool _ready = false;
  Object? _start;
  int _startMaxConnections = 0;
  int _connections = 0;
  int _snapshots = 0;
  Player? _player;
  List<Track> _choices = const [];
  PlaybackProblem? _commandProblem;
  bool _favoriteFailed = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.events.listen(
      _receive,
      onError: (Object error) => setState(() {
        _commandProblem = PlaybackProblem.disconnected;
        _favoriteFailed = false;
      }),
    );
  }

  void _receive(PlaybackEvent event) {
    switch (event) {
      case Position():
        if (_player?.selected == true &&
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
            _commandProblem = null;
            _favoriteFailed = false;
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
          _progress.value = null;
        }
        setState(() {
          if (event.selected ||
              (event.problem != null && event.problem != _player?.problem) ||
              _player?.track?.id != event.track?.id) {
            _start = null;
          }
          _snapshots++;
          _player = event;
          _choices = event.choices ?? _choices;
          _commandProblem = null;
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

  static bool _seekable(Player player) => player.seekable ?? ((player.loadId ?? 0) > 0);

  Future<void> _send(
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
        player == null ||
        item == null ||
        player.track?.id != displayed.track?.id ||
        player.loadId != displayed.loadId ||
        player.selected != displayed.selected ||
        (displayed.selected && (!_ready || selectedId == null))) {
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
            !_seekable(displayed) ||
            !_seekable(player) ||
            positionMs == null ||
            positionMs < 0)) {
      return;
    }
    final connections = _connections;
    final snapshot = _snapshots;
    final start = action == PlaybackAction.start && !displayed.selected ? Object() : null;
    if (start != null) {
      if (_start != null) return;
      setState(() {
        _start = start;
        _startMaxConnections = _ready ? _connections : _connections + 1;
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
    setState(() {
      if (start != null) _start = null;
      _commandProblem = problem;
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
    final canCommand = player != null && (!selected || (_ready && track != null));
    final toggle = !canCommand
        ? null
        : selected
        ? () => _send(PlaybackAction.toggle, player)
        : (_start != null ? null : () => _send(PlaybackAction.start, player));
    final problem = _commandProblem ?? player?.problem;
    final message = switch (problem) {
      null => player != null && track == null ? strings.empty : null,
      PlaybackProblem.disconnected => strings.disconnected,
      PlaybackProblem.storage => _favoriteFailed ? strings.favoriteFailed : strings.storage,
      PlaybackProblem.offline => strings.offline,
      PlaybackProblem.unavailable => strings.unavailable,
      PlaybackProblem.failed => strings.failed,
    };
    return PlayerSheet(
      tracks: _choices.isNotEmpty ? _choices : [?track],
      current: selected ? track : null,
      playing: playing,
      message: message,
      play: (item) {
        if (player == null || toggle == null) return null;
        if (item.id == track?.id) return toggle;
        return () => _send(PlaybackAction.start, player, target: item);
      },
      favorite: (item) {
        if (!canCommand) return null;
        return () => _send(PlaybackAction.favorite, player, target: _choices.isEmpty ? null : item);
      },
      progress: _progress,
      onToggle: toggle,
      onLike: _ready ? () => _send(PlaybackAction.favorite, player!) : null,

      onSeek: canCommand && selected && _seekable(player)
          ? (ms) => _send(PlaybackAction.seek, player, positionMs: ms)
          : null,
    );
  }
}
