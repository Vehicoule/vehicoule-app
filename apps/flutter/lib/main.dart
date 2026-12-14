import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'mini_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (defaultTargetPlatform == TargetPlatform.android) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  runApp(const Vehicoule());
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final ink = dark ? const Color(0xfff4f6f9) : const Color(0xff111215);
  final canvas = dark ? const Color(0xff0b0c0e) : const Color(0xffe9ecf1);
  return ThemeData(
    scaffoldBackgroundColor: canvas,
    colorScheme: ColorScheme.fromSeed(seedColor: ink, brightness: brightness)
        .copyWith(
          primary: ink,
          onPrimary: dark ? canvas : Colors.white,
          surface: dark ? const Color(0xff27292f) : Colors.white,
          onSurface: ink,
          onSurfaceVariant: dark
              ? const Color(0xffccd1dc)
              : const Color(0xff454a54),
          outline: dark ? const Color(0xff5d6270) : const Color(0xffb8bfc9),
          outlineVariant: dark
              ? const Color(0xff5d6270)
              : const Color(0xffd3d8e2),
        ),
  );
}

class Vehicoule extends StatelessWidget {
  const Vehicoule({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Vehicoule',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('fr')],
    home: defaultTargetPlatform == TargetPlatform.android
        ? const PlaybackShell()
        : const Scaffold(body: Center(child: Text('Vehicoule'))),
  );
}

class PlaybackShell extends StatefulWidget {
  const PlaybackShell({super.key});

  @override
  State<PlaybackShell> createState() => _PlaybackShellState();
}

class _PlaybackShellState extends State<PlaybackShell> {
  static const _events = EventChannel('org.vehicoule/player');
  static const _commands = MethodChannel('org.vehicoule/commands');
  final _progress = ValueNotifier(0.0);
  late final StreamSubscription<dynamic> _subscription;
  bool _ready = false;
  bool _starting = false;
  Map<Object?, Object?>? _player;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _subscription = _events.receiveBroadcastStream().listen((event) {
      switch (event) {
        case double progress:
          _progress.value = progress.clamp(0, 1);
        case bool ready:
          setState(() {
            _ready = ready;
            if (ready && _problem == 'Disconnected') _problem = null;
            if (!ready) _starting = false;
          });
        case Map<Object?, Object?> player:
          setState(() {
            _player = player;
            _starting = false;
            _problem = player['problem'] as String?;
          });
      }
    }, onError: (Object error) => setState(() => _problem = 'Storage'));
  }

  @override
  void dispose() {
    _subscription.cancel();
    _progress.dispose();
    super.dispose();
  }

  Future<void> _send(String command) async {
    if (command == 'start') {
      if (_starting) return;
      setState(() => _starting = true);
    }
    try {
      await _commands.invokeMethod<void>(command);
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        if (command == 'start') _starting = false;
        _problem = switch (error.code) {
          'disconnected' => 'Disconnected',
          'offline' => 'Offline',
          'unavailable' => 'Unavailable',
          _ when command == 'like' => 'Favorite',
          'storage' => 'Storage',
          _ => 'Failed',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final fr = french(context);
    final colors = Theme.of(context).colorScheme;
    final player = _player;
    final playing = player?['playing'] == true;
    final toggle = _ready && !_starting
        ? () => _send(player?['selected'] == true ? 'toggle' : 'start')
        : null;
    final message = switch (_problem) {
      null => null,
      'Disconnected' => fr ? 'Lecteur déconnecté' : 'Player disconnected',
      'Storage' => fr ? 'Bibliothèque inaccessible' : 'Cannot access library',
      'Favorite' =>
        fr
            ? 'Impossible de modifier les favoris'
            : 'Could not update favorites',
      'Offline' => fr ? 'Hors connexion' : 'Offline',
      'Unavailable' => fr ? 'Piste indisponible' : 'Track unavailable',
      _ => fr ? 'Échec de la lecture' : 'Playback failed',
    };
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          ),
      child: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 32, 16, 0),
            children: [
              Text(
                fr ? 'Musique locale' : 'Local music',
                style: Theme.of(context).textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 20),
              if (player != null)
                Material(
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    enabled: toggle != null,
                    onTap: toggle,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    leading: const DaybreakCover(),
                    title: Text(player['title'] as String),
                    subtitle: Text(player['artist'] as String),
                    trailing: Icon(
                      playing
                          ? Icons.graphic_eq_rounded
                          : Icons.play_arrow_rounded,
                      semanticLabel: playing ? 'Pause' : (fr ? 'Lire' : 'Play'),
                    ),
                  ),
                ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(message, style: TextStyle(color: colors.error)),
                ),
            ],
          ),
        ),
        bottomNavigationBar: player == null || player['selected'] != true
            ? null
            : SafeArea(
                child: MiniPlayer(
                  title: player['title'] as String,
                  artist: player['artist'] as String,
                  playing: playing,
                  liked: player['liked'] as bool,
                  progress: _progress,
                  onToggle: toggle,
                  onLike: _ready ? () => _send('like') : null,
                ),
              ),
      ),
    );
  }
}
