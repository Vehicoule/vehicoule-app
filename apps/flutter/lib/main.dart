import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'music_library.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'player/player_sheet.dart';
import 'strings.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Google Sans Flex',
    ], await rootBundle.loadString('fonts/OFL.txt'));
  });
  final android = defaultTargetPlatform == .android;
  if (android) SystemChrome.setEnabledSystemUIMode(.edgeToEdge);
  runApp(
    MaterialApp(
      title: 'Vehicoule',
      debugShowCheckedModeBanner: false,
      theme: playerTheme(.light),
      darkTheme: playerTheme(.dark),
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
  final _library = MusicLibrary(PlaybackApi());
  final _progress = ValueNotifier<Position?>(null);
  late StreamSubscription<PlaybackEvent> _subscription;
  _Link _link = .idle;
  int _session = 0;
  // Events may invalidate a gesture and restore the old values before one frame.
  int _inputEpoch = 0;
  int _seekEpoch = 0;
  int _snapshots = 0;
  ({Object token, bool awaitingConnection})? _start;
  Player? _player;
  List<Track> _choices = const [];
  ({PlaybackAction action, PlaybackProblem problem})? _failure;

  bool _canCommand(Player player, {bool library = false}) {
    if (_link == .lost) return false;
    if (player.selected) return _link == .ready && player.track != null;
    return library || player.track != null || _choices.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(PlaybackShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.events == oldWidget.events) return;
    _subscription.cancel();
    _library.value = null;
    _session++;
    _inputEpoch++;
    _seekEpoch++;
    _link = .idle;
    _player = null;
    _choices = const [];
    _start = null;
    _failure = null;
    _progress.value = null;
    _subscribe();
  }

  void _subscribe() {
    _subscription = widget.events.listen(
      _receive,
      onError: (Object _) => _setLink(.lost),
      onDone: () => _setLink(.lost),
    );
  }

  void _setLink(_Link next) {
    if (!mounted) return;
    if (next == .lost) _library.value = null;
    setState(() {
      if (next == .idle) {
        // A new activity starts disconnected, even if the old one never connected.
        _start = null;
      } else {
        _session++;
        _failure = null;
        // A preview start survives its own first connection, never a reconnect.
        final start = _start;
        _start = next == .ready && start != null && start.awaitingConnection
            ? (token: start.token, awaitingConnection: false)
            : null;
      }
      if (_link != next || next == .ready) {
        _inputEpoch++;
        _seekEpoch++;
      }
      _link = next;
    });
  }

  void _receive(PlaybackEvent event) {
    if (!mounted) return;
    switch (event) {
      case Position(:final loadId):
        if (_player case final p?
            when _link != .lost && p.selected && p.track != null && loadId == p.loadId) {
          // A suspended selection has no load ID, so a new duration changes
          // its identity. Normal position traffic must not cancel a drag.
          final previous = _progress.value;
          if (previous != null &&
              (loadId == null && previous.durationMs != event.durationMs ||
                  (previous.durationMs > 0) != (event.durationMs > 0))) {
            setState(() => _seekEpoch++);
          }
          _progress.value = event;
        }
      case Connection(:final ready):
        _setLink(ready ? .ready : .idle);
      case Player():
        if (event.libraryRevision case final revision?) {
          _library.attach(revision);
        } else if (event.choices != null) {
          _library.value = null;
        }
        final prev = _player;
        // Even a duplicate snapshot supersedes pending command replies.
        _snapshots++;
        if (_failure == null && _start == null && prev == event) return;
        final trackChanged = prev?.track?.id != event.track?.id;
        final selectionChanged =
            trackChanged || prev?.loadId != event.loadId || prev?.selected != event.selected;
        if (selectionChanged) _inputEpoch++;
        if (selectionChanged || prev?.seekable != event.seekable) _seekEpoch++;
        if (!event.selected || selectionChanged) _progress.value = null;
        setState(() {
          if (event.selected || trackChanged || event.problem != null) {
            _start = null;
          }
          _player = event;
          _choices = event.choices ?? _choices;
          _failure = null;
        });
    }
  }

  @override
  void dispose() {
    _subscription.cancel();
    _library.dispose();
    _progress.dispose();
    super.dispose();
  }

  bool _hasConflictingOrigins(Track item) {
    final origins =
        (item.listening != null ? 1 : 0) +
        (item.parentId != null ? 1 : 0) +
        (item.playlistId != null ? 1 : 0) +
        (item.localOrigin != null ? 1 : 0) +
        (item.downloadId != null ? 1 : 0);
    return origins > 1;
  }

  bool _allows(
    int session,
    PlaybackAction action,
    Player displayed,
    Track item, {
    required bool targeted,
    required bool library,
    PlaybackSeek? seek,
  }) {
    // Events can replace the selection before Flutter rebuilds the controls.
    final player = _player;
    if (!mounted ||
        session != _session ||
        player == null ||
        !_canCommand(player, library: library)) {
      return false;
    }
    if (targeted && !library && !_choices.contains(item)) return false;
    if (library && _hasConflictingOrigins(item)) return false;
    if (player.track?.id != displayed.track?.id ||
        player.loadId != displayed.loadId ||
        player.selected != displayed.selected) {
      return false;
    }

    return switch (action) {
      .start => displayed.selected || _start == null,
      .toggle => player.playing == displayed.playing,
      .favorite => item.id != player.track?.id || item.liked == player.track?.liked,
      .seek =>
        displayed.selected &&
            displayed.seekable &&
            player.seekable &&
            seek != null &&
            seek.positionMs >= 0,
    };
  }

  Future<bool> _send(
    int session,
    PlaybackAction action,
    Player displayed, {
    Track? target,
    bool library = false,
    PlaybackSeek? seek,
  }) async {
    final item = target ?? displayed.track;
    if (item == null ||
        !_allows(
          session,
          action,
          displayed,
          item,
          targeted: target != null,
          library: library,
          seek: seek,
        )) {
      return false;
    }
    final previewStart = action == .start && !displayed.selected;
    final snapshot = _snapshots;
    seek?.admit();
    if (seek != null && !seek.admitted) return false;
    final token = previewStart ? Object() : null;
    if (token != null) setState(() => _start = (token: token, awaitingConnection: _link == .idle));
    PlaybackProblem? problem;
    try {
      problem = await widget.send(
        PlaybackCommand(
          action: action,
          mediaId: item.id,
          selectedId: displayed.selected ? displayed.track?.id : null,
          loadId: displayed.loadId,
          playing: displayed.playing,
          liked: item.liked,
          positionMs: seek?.positionMs,
          fromLikedTracks:
              library &&
                  item.listening == null &&
                  item.parentId == null &&
                  item.playlistId == null &&
                  item.localOrigin == null &&
                  item.downloadId == null
              ? true
              : null,
          fromListening:
              library &&
                  item.listening != null &&
                  item.parentId == null &&
                  item.playlistId == null &&
                  item.localOrigin == null &&
                  item.downloadId == null
              ? true
              : null,
          parentId: library ? item.parentId : null,
          playlistId: library ? item.playlistId : null,
          localOrigin: library ? item.localOrigin : null,
          downloadId: library ? item.downloadId : null,
        ),
      );
    } on PlatformException {
      problem = .disconnected;
    } catch (_) {
      // A codec or transport failure must release the same admission as a host error.
      problem = .failed;
    }
    // A reply acknowledges admission. Only a snapshot changes transport.
    final fresh = token != null
        ? _start?.token == token
        : snapshot == _snapshots && session == _session;
    if (problem == null) return mounted && session == _session;
    if (!mounted) return false;
    if (seek != null && !seek.reject()) return false;
    if (!fresh) return false;
    final failure = (action: action, problem: problem);
    setState(() {
      if (token != null) _start = null;
      _failure = failure;
    });
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final player = _player;
    final track = player?.track;
    final choices = _choices;
    final selected = player?.selected == true;
    final session = _session;
    final inputEpoch = _inputEpoch;
    final seekEpoch = _seekEpoch;
    final canCommand = player != null && _canCommand(player);
    VoidCallback? bind(PlaybackAction action, {Track? target}) {
      if (!canCommand) return null;
      return () {
        if (inputEpoch != _inputEpoch) return;
        // A relative target can change before rebuild, including by wrapping.
        // Reordering unrelated slots must not discard the user's press.
        if (target != null && !identical(choices, _choices)) {
          bool moved(Track item) =>
              choices.indexWhere((t) => t.id == item.id) !=
              _choices.indexWhere((t) => t.id == item.id);
          if (choices.length != _choices.length || moved(target) || track != null && moved(track)) {
            return;
          }
        }
        _send(session, action, player, target: target);
      };
    }

    final toggle = selected ? bind(.toggle) : (_start == null ? bind(.start) : null);
    final message = switch (_link == .lost
        ? PlaybackProblem.disconnected
        : _failure?.problem ?? player?.problem) {
      null => player != null && track == null ? strings.empty : null,
      .disconnected => strings.disconnected,
      .storage => _failure?.action == .favorite ? strings.favoriteFailed : strings.storage,
      .offline => strings.offline,
      .unavailable => strings.unavailable,
      .failed => strings.failed,
    };
    return MusicLibraryScope(
      notifier: _library,
      command: (reader, action, item) async {
        if (player == null ||
            inputEpoch != _inputEpoch ||
            !identical(reader, _library.value) ||
            _hasConflictingOrigins(item)) {
          return false;
        }
        if (action == .start && selected && item.id == track?.id) {
          return _send(session, .toggle, player);
        }
        return _send(session, action, player, target: item, library: true);
      },
      child: PlayerSheet(
        tracks: choices.isNotEmpty ? choices : [?track],
        current: selected ? track : null,
        loadId: selected ? player?.loadId : null,
        inputEpoch: inputEpoch,
        playing: player?.playing == true,
        message: message,
        play: (item) =>
            toggle == null ? null : (item.id == track?.id ? toggle : bind(.start, target: item)),
        favorite: (item) => bind(.favorite, target: choices.isEmpty ? null : item),
        progress: _progress,
        onToggle: toggle,
        onLike: selected ? bind(.favorite) : null,
        seekEpoch: seekEpoch,
        onSeek: canCommand && selected && player.seekable
            ? (seek) {
                if (seekEpoch == _seekEpoch) _send(session, .seek, player, seek: seek);
              }
            : null,
      ),
    );
  }
}
