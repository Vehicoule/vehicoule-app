import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'artwork/artwork_scope.dart';
import 'blood/blood_audio_bridge.dart';
import 'blood/blood_host.dart';
import 'blood/continuation_preference.dart';
import 'blood/local_audio_import.dart';
import 'blood/local_folder_import.dart';
import 'artwork/artwork_store.dart';
import 'artwork/pigeon_artwork_source.dart';
import 'explore/host_catalog_gateway.dart';
import 'explore/pigeon_explore_gateway.dart';
import 'home/home_controller.dart';
import 'home/home_models.dart';
import 'home/pigeon_home_gateway.dart';
import 'music_library.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'player/pigeon_player_actions_gateway.dart';
import 'player/player_actions.dart';
import 'player/player_sheet.dart';
import 'plugins/plugins_controller.dart';
import 'search/pigeon_search_backend.dart';
import 'search/search_history.dart';
import 'search/search_models.dart';
import 'settings/settings_controller.dart';
import 'shell/expanded_shell.dart';
import 'strings.dart';
import 'theme.dart';

const _hostMode = String.fromEnvironment('VEHICOULE_HOST');
const _providerLiveMode = bool.fromEnvironment('VEHICOULE_PROVIDER_LIVE');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Google Sans Flex',
    ], await rootBundle.loadString('fonts/OFL.txt'));
  });
  final android = defaultTargetPlatform == .android;
  final macos = defaultTargetPlatform == .macOS;
  if (android) SystemChrome.setEnabledSystemUIMode(.edgeToEdge);

  final useBloodHost = (macos && _hostMode != 'pigeon') || (android && _hostMode == 'blood');
  if (useBloodHost) {
    runApp(
      BloodHostApp(
        openHostAsync: android
            ? () async {
                final supportDir = await BloodAudioBridge.resolveAndroidSupportDirectory();
                if (supportDir == null || supportDir.isEmpty) {
                  throw const BloodHostUnavailableException(
                    'Android application storage is unavailable.',
                  );
                }
                return BloodCoreHost.openNative(
                  supportDirectory: supportDir,
                  providerLiveMode: _providerLiveMode,
                  cleanApp: true,
                );
              }
            : null,
        openHost: android
            ? null
            : () => BloodCoreHost.openNative(providerLiveMode: _providerLiveMode, cleanApp: true),
      ),
    );
    return;
  }

  final api = PlaybackApi();
  AppSettings? initialSettings;
  if (android) {
    try {
      final result = await api.appSettings().timeout(const Duration(milliseconds: 250));
      if (result?.problem == null) initialSettings = result?.settings;
    } catch (_) {
      // Fall back to VehicouleApp's background load + retry path.
    }
  }
  runApp(
    VehicouleApp(
      initialSettings: initialSettings,
      settingsRead: android ? api.appSettings : null,
      settingsWrite: android ? api.updateAppSettings : null,
      pluginApi: android ? PluginApi() : null,
      artworkApi: android ? ArtworkApi() : null,
      searchApi: android ? SearchApi() : null,
      home: android
          ? PlaybackShell(
              events: playbackEvents(),
              send: api.send,
              sendQueue: api.sendQueue,
              readQueue: api.queueSnapshot,
              readLyrics: api.fetchLyrics,
              playbackApi: api,
              catalogApi: CatalogApi(),
            )
          : const Scaffold(body: Center(child: Text('Vehicoule'))),
    ),
  );
}

/// Stateful host wrapper managing [BloodCoreHost] startup, hydration, and clean
/// teardown around the full [VehicouleApp] + [PlaybackShell].
class BloodHostApp extends StatefulWidget {
  const BloodHostApp({
    super.key,
    this.host,
    this.openHost,
    this.openHostAsync,
    this.ownsHost = true,
  });

  final BloodCoreHost? host;
  final BloodCoreHost Function()? openHost;
  final Future<BloodCoreHost> Function()? openHostAsync;
  final bool ownsHost;

  @override
  State<BloodHostApp> createState() => _BloodHostAppState();
}

class _BloodHostAppState extends State<BloodHostApp> {
  BloodCoreHost? _host;
  PluginsController? _plugins;
  PlayerActionsController? _playerActions;
  AppSettings? _initialSettings;
  bool _ready = false;
  String? _startupError;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _boot(fromInit: true);
  }

  void _boot({bool fromInit = false}) {
    final attempt = ++_attempt;
    _ready = false;
    _startupError = null;

    final asyncOpener = widget.openHostAsync;
    if (widget.host == null && widget.openHost == null && asyncOpener != null) {
      if (!fromInit && mounted) setState(() {});
      unawaited(_openAndStartAsync(asyncOpener, attempt));
      return;
    }

    BloodCoreHost host;
    try {
      host = widget.host ?? (widget.openHost ?? BloodCoreHost.openNative)();
    } catch (error) {
      _startupError = '$error';
      if (!fromInit && mounted) setState(() {});
      return;
    }

    _host = host;
    _plugins = host.createPluginsController();
    _playerActions = host.createPlayerActionsController();
    if (!fromInit && mounted) setState(() {});
    unawaited(_startHost(host, attempt));
  }

  Future<void> _openAndStartAsync(Future<BloodCoreHost> Function() opener, int attempt) async {
    final BloodCoreHost host;
    try {
      host = await opener();
    } catch (error) {
      if (!mounted || attempt != _attempt) return;
      setState(() => _startupError = '$error');
      return;
    }
    if (!mounted || attempt != _attempt) {
      if (widget.ownsHost) unawaited(host.dispose());
      return;
    }
    _host = host;
    _plugins = host.createPluginsController();
    _playerActions = host.createPlayerActionsController();
    await _startHost(host, attempt);
  }

  Future<void> _startHost(BloodCoreHost host, int attempt) async {
    try {
      await host.start();
      AppSettings? settings;
      try {
        final res = await host.playbackApi.appSettings();
        if (res?.problem == null) settings = res?.settings;
      } catch (_) {
        // VehicouleApp's AppSettingsController handles fallback loading.
      }
      if (!mounted || attempt != _attempt) return;
      unawaited(_plugins?.load());
      setState(() {
        _initialSettings = settings;
        _ready = true;
      });
    } catch (error) {
      if (!mounted || attempt != _attempt) return;
      setState(() => _startupError = '$error');
    }
  }

  void _retry() {
    final previous = _host;
    _host = null;
    _plugins?.dispose();
    _plugins = null;
    _playerActions?.dispose();
    _playerActions = null;
    if (previous != null && widget.ownsHost && widget.host == null) {
      unawaited(previous.dispose());
    }
    _boot();
  }

  /// User-picked local audio import for the Blood host. The native picker
  /// stages one validated audio file; the host verifies and publishes it
  /// through OfflineStore under an opaque file ID, and the caller deletes the
  /// staging file once the import settles.
  Future<AudioImportResult> _pickBloodLocalAudio() async {
    final host = _host;
    final supportDirectory = host?.supportDirectory;
    if (host == null || supportDirectory == null || supportDirectory.isEmpty) {
      return AudioImportResult.failed;
    }
    PickedLocalAudio? picked;
    try {
      picked = await LocalAudioPicker(supportDirectory: supportDirectory).pick();
      if (picked == null) return AudioImportResult.cancelled;
      return await host.importLocalAudio(picked);
    } on PlatformException catch (error) {
      return error.code == 'invalid_audio'
          ? AudioImportResult.invalidAudio
          : AudioImportResult.failed;
    } catch (_) {
      return AudioImportResult.failed;
    } finally {
      final file = picked?.file;
      if (file != null) {
        try {
          await file.delete();
        } catch (_) {
          // Staging cleanup is best-effort; the verified copy is already
          // published or the import failed without publishing.
        }
      }
    }
  }

  /// Runs one host folder call and maps the outcome onto [FolderResult]. The
  /// host is read at call time so the scope callbacks stay valid across boot
  /// retries, and a null host fails closed. Host methods already map native
  /// failures onto [FolderResult]; the catches here keep any escaping
  /// [PlatformException] (`revoked` maps to [FolderResult.revoked]) or other
  /// error from reaching the UI as an unawaited exception.
  Future<FolderResult> _folderResultFrom(
    Future<FolderResult> Function(BloodCoreHost host) call,
  ) async {
    final host = _host;
    if (host == null) return FolderResult.failed;
    try {
      return await call(host);
    } on PlatformException catch (error) {
      return error.code == 'revoked' ? FolderResult.revoked : FolderResult.failed;
    } catch (_) {
      return FolderResult.failed;
    }
  }

  /// User-picked folder tracking for the Blood host: the native picker grants
  /// a folder and the host runs one fenced scan to its terminal state.
  Future<FolderResult> _pickBloodLocalFolder() =>
      _folderResultFrom((host) => host.pickAndScanFolder());

  /// Rescans one tracked folder through the Blood host.
  Future<FolderResult> _rescanBloodLocalFolder(String folderId) =>
      _folderResultFrom((host) => host.rescanFolder(folderId));

  /// Stops tracking one folder through the Blood host. Published copies,
  /// tracks, favorites and history are intentionally retained by the host.
  Future<FolderResult> _stopBloodLocalFolder(String folderId) =>
      _folderResultFrom((host) => host.stopFolder(folderId));

  @override
  void dispose() {
    _attempt++;
    _plugins?.dispose();
    _playerActions?.dispose();
    final host = _host;
    _host = null;
    if (host != null && widget.ownsHost) {
      unawaited(host.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = _startupError;
    if (error != null) {
      return VehicouleApp(
        home: _BloodHostUnavailableScreen(error: error, onRetry: _retry),
      );
    }

    final host = _host;
    if (!_ready || host == null) {
      return const VehicouleApp(
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    final api = host.playbackApi;
    return LocalAudioImportScope(
      pickAudio: _pickBloodLocalAudio,
      child: LocalFolderImportScope(
        pickFolder: _pickBloodLocalFolder,
        rescanFolder: _rescanBloodLocalFolder,
        stopFolder: _stopBloodLocalFolder,
        child: ContinuationPreferenceScope(
          preference: host.continuationPreference,
          child: VehicouleApp(
            initialSettings: _initialSettings,
            settingsRead: api.appSettings,
            settingsWrite: api.updateAppSettings,
            pluginsController: _plugins,
            artworkStore: host.artworkStore,
            searchBackend: host.searchBackend,
            searchHistory: host.searchHistory,
            home: PlaybackShell(
              events: host.events,
              send: api.send,
              sendQueue: api.sendQueue,
              readQueue: api.queueSnapshot,
              readLyrics: api.fetchLyrics,
              playbackApi: api,
              homeGateway: host.homeGateway,
              exploreGateway: host.exploreGateway,
              playerActionsController: _playerActions,
            ),
          ),
        ),
      ),
    );
  }
}

class VehicouleApp extends StatefulWidget {
  const VehicouleApp({
    super.key,
    required this.home,
    this.initialSettings,
    this.settingsController,
    this.settingsRead,
    this.settingsWrite,
    this.pluginsController,
    this.pluginApi,
    this.artworkStore,
    this.artworkApi,
    this.searchBackend,
    this.searchApi,
    this.searchHistory,
  });

  final Widget home;
  final AppSettings? initialSettings;
  final AppSettingsController? settingsController;
  final AppSettingsReader? settingsRead;
  final AppSettingsWriter? settingsWrite;
  final PluginsController? pluginsController;
  final PluginApi? pluginApi;
  final ArtworkStore? artworkStore;
  final ArtworkApi? artworkApi;
  final SearchBackend? searchBackend;
  final SearchApi? searchApi;
  final SearchHistoryStore? searchHistory;

  @override
  State<VehicouleApp> createState() => _VehicouleAppState();
}

class _VehicouleAppState extends State<VehicouleApp> {
  late AppSettingsController _settings;
  late bool _ownsController;
  PluginsController? _plugins;
  late bool _ownsPlugins;
  ArtworkStore? _artwork;
  late bool _ownsArtwork;
  SearchBackend? _search;

  void _initController() {
    _ownsController = widget.settingsController == null;
    _settings =
        widget.settingsController ??
        AppSettingsController(
          initial: widget.initialSettings,
          read: widget.settingsRead,
          write: widget.settingsWrite,
        );
    if (_ownsController && !_settings.hydrated) unawaited(_settings.load());
  }

  void _initPlugins() {
    if (widget.pluginsController != null) {
      _ownsPlugins = false;
      _plugins = widget.pluginsController;
    } else if (widget.pluginApi != null) {
      _ownsPlugins = true;
      _plugins = PluginsController.fromApi(widget.pluginApi!);
      unawaited(_plugins!.load());
    } else {
      _ownsPlugins = false;
      _plugins = null;
    }
  }

  void _initArtwork() {
    if (widget.artworkStore != null) {
      _ownsArtwork = false;
      _artwork = widget.artworkStore;
    } else if (widget.artworkApi != null) {
      _ownsArtwork = true;
      _artwork = ArtworkStore(PigeonArtworkSource(widget.artworkApi!));
    } else {
      _ownsArtwork = false;
      _artwork = null;
    }
  }

  void _initSearch() {
    if (widget.searchBackend != null) {
      _search = widget.searchBackend;
    } else if (widget.searchApi != null) {
      _search = PigeonSearchBackend(widget.searchApi!);
    } else {
      _search = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _initController();
    _initPlugins();
    _initArtwork();
    _initSearch();
  }

  @override
  void didUpdateWidget(VehicouleApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged = widget.settingsController != oldWidget.settingsController;
    final callbacksChanged =
        _ownsController &&
        (widget.settingsRead != oldWidget.settingsRead ||
            widget.settingsWrite != oldWidget.settingsWrite);
    if (controllerChanged || callbacksChanged) {
      if (_ownsController) _settings.dispose();
      _initController();
    }
    if (widget.pluginsController != oldWidget.pluginsController ||
        widget.pluginApi != oldWidget.pluginApi) {
      if (_ownsPlugins) _plugins?.dispose();
      _initPlugins();
    }
    if (widget.artworkStore != oldWidget.artworkStore ||
        widget.artworkApi != oldWidget.artworkApi) {
      if (_ownsArtwork) _artwork?.dispose();
      _initArtwork();
    }
    if (widget.searchBackend != oldWidget.searchBackend ||
        widget.searchApi != oldWidget.searchApi) {
      _initSearch();
    }
  }

  @override
  void dispose() {
    if (_ownsController) _settings.dispose();
    if (_ownsPlugins) _plugins?.dispose();
    if (_ownsArtwork) _artwork?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settings,
      child: AppSettingsScope(controller: _settings, child: widget.home),
      builder: (context, child) => MaterialApp(
        title: 'Vehicoule',
        debugShowCheckedModeBanner: false,
        theme: playerTheme(.light),
        darkTheme: playerTheme(.dark),
        themeMode: _settings.themeMode,
        locale: _settings.locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        home: child,
        // Mount plugin/artwork/search scopes above the root Navigator so
        // pushed routes and modal sheets can always resolve them.
        builder: (context, navigator) {
          var scoped = navigator!;
          if (_search != null) {
            scoped = SearchScope(backend: _search!, history: widget.searchHistory, child: scoped);
          }
          if (_artwork != null) {
            scoped = ArtworkScope(key: ValueKey(_artwork), store: _artwork!, child: scoped);
          }
          if (_plugins != null) {
            scoped = PluginsScope(controller: _plugins!, child: scoped);
          }
          return scoped;
        },
      ),
    );
  }
}

/// Localized startup failure screen shown when the Blood host cannot open.
class _BloodHostUnavailableScreen extends StatelessWidget {
  const _BloodHostUnavailableScreen({required this.error, required this.onRetry});

  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded, size: 48),
                const SizedBox(height: 16),
                Text(
                  s.bloodHostUnavailableTitle,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(error, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                Text(s.bloodHostUnavailableGuidance, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton(onPressed: onRetry, child: Text(s.bloodHostRetry)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PlaybackShell extends StatefulWidget {
  const PlaybackShell({
    super.key,
    required this.events,
    required this.send,
    this.sendQueue,
    this.readQueue,
    this.readLyrics,
    this.playbackApi,
    this.catalogApi,
    this.homeController,
    this.homeGateway,
    this.exploreGateway,
    this.playerActionsController,
  });

  final Stream<PlaybackEvent> events;
  final Future<PlaybackProblem?> Function(PlaybackCommand) send;
  final Future<PlaybackProblem?> Function(QueueCommand)? sendQueue;
  final Future<QueueSnapshot?> Function(int queueRevision, int libraryRevision)? readQueue;
  final Future<LyricsResult?> Function(String mediaId)? readLyrics;
  final PlaybackApi? playbackApi;
  final CatalogApi? catalogApi;
  final HomeController? homeController;
  final HomeCatalogGateway? homeGateway;
  final HostExploreGateway? exploreGateway;
  final PlayerActionsController? playerActionsController;

  @override
  State<PlaybackShell> createState() => _PlaybackShellState();
}

// A first selection may start Media3 while idle, but requires a live event stream.
enum _Link { idle, ready, lost }

class _PlaybackShellState extends State<PlaybackShell> {
  late PlaybackApi _api = widget.playbackApi ?? PlaybackApi();
  late MusicLibrary _library = MusicLibrary(_api);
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
  int? _libraryRevision;
  int? _queueRevision;
  QueueSnapshot? _queue;
  int _queueFetchSeq = 0;
  (int, int)? _queueInFlightRev;
  bool _queueStale = false;
  String? _lyricsTrackId;
  LyricsResult? _lyrics;
  bool _lyricsLoading = false;
  int _lyricsFetchSeq = 0;
  ({PlaybackAction? action, PlaybackProblem problem})? _failure;

  HomeCatalogGateway? _homeGateway;
  HomeController? _homeController;
  bool _ownsHomeController = false;
  HostExploreGateway? _exploreGateway;
  PlayerActionsController? _playerActions;
  bool _ownsPlayerActions = false;

  bool get _hasRealQueue => _queueRevision != null;

  bool _canCommand(Player player, {bool library = false}) {
    if (_link == .lost) return false;
    if (player.selected) return _link == .ready && player.track != null;
    return library || player.track != null || _choices.isNotEmpty;
  }

  String? _readLocaleTag() =>
      mounted ? Localizations.maybeLocaleOf(context)?.toLanguageTag() : null;

  String _formatCatalogProblem(HostCatalogProblem problem) {
    if (!mounted) return '';
    final s = Strings.of(context);
    return switch (problem) {
      HostCatalogProblem.offline => s.offline,
      HostCatalogProblem.disconnected => s.disconnected,
      HostCatalogProblem.unavailable => s.unavailable,
      HostCatalogProblem.timeout || HostCatalogProblem.failed => s.failed,
    };
  }

  void _initCatalog() {
    final api = widget.catalogApi;
    _homeGateway =
        widget.homeGateway ??
        (api != null
            ? PigeonHomeGateway(
                api,
                locale: _readLocaleTag,
                onPlayIngestedTrack: _playCatalogTrack,
                formatProblem: _formatCatalogProblem,
              )
            : null);
    if (widget.homeController != null) {
      _ownsHomeController = false;
      _homeController = widget.homeController;
    } else if (_homeGateway != null) {
      _ownsHomeController = true;
      _homeController = HomeController(gateway: _homeGateway!);
    } else {
      _ownsHomeController = false;
      _homeController = null;
    }
    _exploreGateway =
        widget.exploreGateway ??
        (api != null ? PigeonExploreGateway(api, locale: _readLocaleTag) : null);
    if (widget.playerActionsController != null) {
      _ownsPlayerActions = false;
      _playerActions = widget.playerActionsController;
    } else if (api != null) {
      _ownsPlayerActions = true;
      _playerActions = PlayerActionsController(
        gateway: PigeonPlayerActionsGateway(
          playbackApi: _api,
          catalogApi: api,
          libraryRevision: () => _libraryRevision,
          currentMediaId: () => _player?.track?.id,
        ),
      );
    } else {
      _ownsPlayerActions = false;
      _playerActions = null;
    }
  }

  void _disposeOwnedCatalog() {
    if (_ownsHomeController) _homeController?.dispose();
    if (_ownsPlayerActions) _playerActions?.dispose();
    _ownsHomeController = false;
    _ownsPlayerActions = false;
  }

  @override
  void initState() {
    super.initState();
    _initCatalog();
    _subscribe();
  }

  @override
  void didUpdateWidget(PlaybackShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final apiChanged = widget.playbackApi != oldWidget.playbackApi;
    if (apiChanged) {
      _api = widget.playbackApi ?? PlaybackApi();
      final oldLibrary = _library;
      _library = MusicLibrary(_api);
      if (_libraryRevision case final revision?
          when widget.events == oldWidget.events && _link != .lost) {
        _library.attach(revision);
      }
      scheduleMicrotask(oldLibrary.dispose);
    }
    if (apiChanged ||
        widget.catalogApi != oldWidget.catalogApi ||
        widget.homeController != oldWidget.homeController ||
        widget.homeGateway != oldWidget.homeGateway ||
        widget.exploreGateway != oldWidget.exploreGateway ||
        widget.playerActionsController != oldWidget.playerActionsController) {
      _disposeOwnedCatalog();
      _initCatalog();
    }
    if (widget.events == oldWidget.events) return;
    _subscription.cancel();
    _library.value = null;
    _session++;
    _inputEpoch++;
    _seekEpoch++;
    _link = .idle;
    _player = null;
    _choices = const [];
    _libraryRevision = null;
    _queueRevision = null;
    _queue = null;
    _queueFetchSeq++;
    _queueInFlightRev = null;
    _queueStale = false;
    _clearLyrics();
    _start = null;
    _failure = null;
    _progress.value = null;
    _subscribe();
  }

  void _clearLyrics() {
    _lyricsFetchSeq++;
    _lyricsTrackId = null;
    _lyrics = null;
    _lyricsLoading = false;
  }

  void _requestLyrics({bool force = false}) {
    final player = _player;
    final track = player?.track;
    if (player == null || !player.selected || track == null || _link == .lost) return;
    final mediaId = track.id;
    if (!force &&
        _lyricsTrackId == mediaId &&
        (_lyricsLoading ||
            (_lyrics != null &&
                _lyrics!.status != LyricsStatus.failed &&
                _lyrics!.status != LyricsStatus.offline &&
                _lyrics!.status != LyricsStatus.unavailable))) {
      return;
    }
    final seq = ++_lyricsFetchSeq;
    final session = _session;
    final reader = widget.readLyrics ?? _api.fetchLyrics;
    setState(() {
      _lyricsTrackId = mediaId;
      _lyricsLoading = true;
      _lyrics = null;
    });
    unawaited(_runLyricsFetch(seq, session, mediaId, reader));
  }

  Future<void> _runLyricsFetch(
    int seq,
    int session,
    String mediaId,
    Future<LyricsResult?> Function(String) reader,
  ) async {
    LyricsResult? result;
    var threw = false;
    try {
      result = await reader(mediaId);
    } on PlatformException {
      threw = true;
    } catch (_) {
      threw = true;
    }
    if (!mounted ||
        seq != _lyricsFetchSeq ||
        session != _session ||
        _link == .lost ||
        _player?.selected != true ||
        _player?.track?.id != mediaId) {
      return;
    }
    setState(() {
      _lyricsLoading = false;
      if (threw || result == null) {
        _lyrics = LyricsResult(status: LyricsStatus.failed);
      } else {
        _lyrics = result;
      }
    });
  }

  void _subscribe() {
    _subscription = widget.events.listen(
      _receive,
      onError: (Object _) => _setLink(.lost),
      onDone: () => _setLink(.lost),
    );
  }

  void _fetchQueue() {
    final qRev = _queueRevision;
    final lRev = _libraryRevision;
    if (qRev == null || lRev == null || _link == .lost) return;
    if (_queueInFlightRev == (qRev, lRev) && !_queueStale) return;
    _queueStale = false;
    _queueInFlightRev = (qRev, lRev);
    final seq = ++_queueFetchSeq;
    final reader = widget.readQueue ?? _api.queueSnapshot;
    unawaited(_runQueueFetch(seq, qRev, lRev, reader));
  }

  Future<void> _runQueueFetch(
    int seq,
    int qRev,
    int lRev,
    Future<QueueSnapshot?> Function(int, int) reader,
  ) async {
    QueueSnapshot? snap;
    var failed = false;
    try {
      snap = await reader(qRev, lRev);
    } on PlatformException {
      failed = true;
    } catch (_) {
      failed = true;
    }
    if (!mounted || seq != _queueFetchSeq || _link == .lost) return;
    _queueInFlightRev = null;
    if (failed || snap == null) {
      _queueStale = true;
      return;
    }
    if (snap.problem != null) {
      _queueStale = true;
      return;
    }
    if (_queueRevision != qRev || _libraryRevision != lRev) return;
    if (_queue == snap) return;
    setState(() => _queue = snap);
  }

  void _setLink(_Link next) {
    if (!mounted) return;
    if (next == .lost) {
      _library.value = null;
      _queue = null;
      _queueFetchSeq++;
      _queueInFlightRev = null;
      _queueStale = false;
      _clearLyrics();
    } else if (next == .idle) {
      _queueFetchSeq++;
      _queueInFlightRev = null;
      _queueStale = true;
      if (_lyricsLoading) _clearLyrics();
    }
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
        if (!ready) _library.value = null;
        _setLink(ready ? .ready : .idle);
      case QueueChanged(:final revision):
        if (_link == .lost) return;
        _snapshots++;
        final changed = _queueRevision == null || revision > _queueRevision!;
        if (changed) _queueRevision = revision;
        if (_player?.selected == true && (changed || _queue == null || _queueStale)) {
          _fetchQueue();
        }
      case HomeChanged(:final version):
        if (_link == .lost) return;
        final home = _homeController;
        if (home != null) unawaited(home.onHomeChanged(version));
      case Player():
        final prevLib = _libraryRevision;
        final prevQueueRev = _queueRevision;
        if (event.libraryRevision case final revision?) {
          if (_libraryRevision != revision || _library.value == null) {
            _library.attach(revision);
          }
          _libraryRevision = revision;
        } else if (event.choices != null) {
          _library.value = null;
          _libraryRevision = null;
        }
        if (prevLib != null && _libraryRevision != prevLib) {
          ArtworkScope.maybeOf(context)?.clear();
          final actions = _playerActions;
          if (actions != null) unawaited(actions.refreshDownload());
        }
        if (event.queueRevision case final qRev?
            when _queueRevision == null || qRev >= _queueRevision!) {
          _queueRevision = qRev;
        }
        final prev = _player;
        // Even a duplicate snapshot supersedes pending command replies.
        _snapshots++;
        final trackChanged = prev?.track?.id != event.track?.id;
        final selectionChanged =
            trackChanged || prev?.loadId != event.loadId || prev?.selected != event.selected;
        final shouldFetchQueue =
            event.selected &&
            _queueRevision != null &&
            _libraryRevision != null &&
            (_queue == null ||
                _queueStale ||
                _queueRevision != prevQueueRev ||
                _libraryRevision != prevLib ||
                selectionChanged);
        final clearQueue = !event.selected && _queue != null;
        if (clearQueue) {
          _queueFetchSeq++;
          _queueInFlightRev = null;
        }
        final clearLyrics = trackChanged || !event.selected;
        if (clearLyrics) _clearLyrics();
        if (shouldFetchQueue) _fetchQueue();
        if (!clearQueue && !clearLyrics && _failure == null && _start == null && prev == event) {
          return;
        }
        if (selectionChanged) _inputEpoch++;
        if (selectionChanged || prev?.seekable != event.seekable) _seekEpoch++;
        if (!event.selected || selectionChanged) _progress.value = null;
        setState(() {
          if (clearQueue) _queue = null;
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
    _disposeOwnedCatalog();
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
    required bool fromQueue,
    bool fromCatalog = false,
    PlaybackSeek? seek,
  }) {
    // Events can replace the selection before Flutter rebuilds the controls.
    final player = _player;
    if (!mounted ||
        session != _session ||
        player == null ||
        !_canCommand(player, library: library || fromCatalog)) {
      return false;
    }
    if (fromCatalog) {
      if (action != .start) return false;
    } else if (fromQueue) {
      if (action != .favorite || !displayed.selected) return false;
      if (_queue?.entries.any((e) => e.track.id == item.id) != true) return false;
    } else if (targeted && !library && !_choices.contains(item)) {
      return false;
    }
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

  Future<String?> _playCatalogTrack(Track track, {List<String>? queueContext}) async {
    final player = _player;
    if (!mounted || player == null || _link == .lost) {
      return mounted ? Strings.of(context).disconnected : null;
    }
    final isSameSelected = player.selected && player.track?.id == track.id;
    final ok = isSameSelected
        ? await _send(_session, .toggle, player)
        : await _send(
            _session,
            .start,
            player,
            target: track,
            fromCatalog: true,
            queueContext: queueContext,
          );
    if (ok || !mounted) return null;
    final strings = Strings.of(context);
    return switch (_failure?.problem) {
      PlaybackProblem.disconnected => strings.disconnected,
      PlaybackProblem.offline => strings.offline,
      PlaybackProblem.unavailable => strings.unavailable,
      PlaybackProblem.storage => strings.storage,
      PlaybackProblem.failed || null => strings.failed,
    };
  }

  Future<bool> _send(
    int session,
    PlaybackAction action,
    Player displayed, {
    Track? target,
    bool library = false,
    bool fromQueue = false,
    bool fromCatalog = false,
    List<String>? queueContext,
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
          fromQueue: fromQueue,
          fromCatalog: fromCatalog,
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
    List<String>? queueIds;
    if (action == .start) {
      queueIds = queueContext;
      if (queueIds == null &&
          !library &&
          !fromCatalog &&
          _hasRealQueue &&
          _choices.length > 1 &&
          _choices.length <= 500 &&
          _choices.any((t) => t.id == item.id)) {
        queueIds = [for (final t in _choices) t.id];
      }
    }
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
          fromQueue: fromQueue ? true : null,
          fromCatalog: fromCatalog ? true : null,
          queueIds: queueIds,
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

  Future<bool> _sendQueue(
    int session,
    QueueAction action,
    Player displayed, {
    int? queueVersion,
    int? entryId,
    int? toIndex,
  }) async {
    final player = _player;
    if (!mounted ||
        session != _session ||
        player == null ||
        !_canCommand(player) ||
        !displayed.selected ||
        player.track?.id != displayed.track?.id ||
        player.loadId != displayed.loadId ||
        player.selected != displayed.selected) {
      return false;
    }
    // Drop stale callbacks (e.g. an open row overflow menu after a background queue mutation)
    // locally without sending a doomed command or flashing an error banner.
    if (queueVersion != null && _queue?.version != queueVersion) return false;
    if (entryId != null && _queue?.entries.any((e) => e.entryId == entryId) != true) return false;
    final snapshot = _snapshots;
    final sender = widget.sendQueue ?? _api.sendQueue;
    PlaybackProblem? problem;
    try {
      problem = await sender(
        QueueCommand(
          action: action,
          selectedId: displayed.track?.id,
          loadId: displayed.loadId,
          queueVersion: queueVersion,
          entryId: entryId,
          toIndex: toIndex,
        ),
      );
    } on PlatformException {
      problem = .disconnected;
    } catch (_) {
      problem = .failed;
    }
    final fresh = snapshot == _snapshots && session == _session;
    if (problem == null) return mounted && session == _session;
    if (!mounted || !fresh) return false;
    setState(() => _failure = (action: null, problem: problem!));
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

    VoidCallback? bindQueue(QueueAction action, {int? queueVersion, int? entryId, int? toIndex}) {
      if (!canCommand || !selected || !_hasRealQueue) return null;
      return () {
        if (inputEpoch != _inputEpoch) return;
        _sendQueue(
          session,
          action,
          player,
          queueVersion: queueVersion,
          entryId: entryId,
          toIndex: toIndex,
        );
      };
    }

    final toggle = selected ? bind(.toggle) : (_start == null ? bind(.start) : null);
    final queue = _hasRealQueue ? _queue : null;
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
    final trackList = choices.isNotEmpty ? choices : [?track];
    final currentTrack = selected ? track : null;
    final playing = player?.playing == true;
    VoidCallback? playItem(Track item) =>
        toggle == null ? null : (item.id == track?.id ? toggle : bind(.start, target: item));
    VoidCallback? favoriteItem(Track item) =>
        bind(.favorite, target: choices.isEmpty ? null : item);
    final onLike = selected ? bind(.favorite) : null;
    final onSeek = canCommand && selected && player.seekable
        ? (PlaybackSeek seek) {
            if (seekEpoch == _seekEpoch) _send(session, .seek, player, seek: seek);
          }
        : null;
    final onNext = bindQueue(.next);
    final onPrevious = bindQueue(.previous);
    final jumpToEntry = queue == null
        ? null
        : (QueueEntry entry) =>
              bindQueue(.jumpToEntry, queueVersion: queue.version, entryId: entry.entryId);
    final activeLyrics = selected && _lyricsTrackId == track?.id ? _lyrics : null;
    final activeLyricsLoading = selected && _lyricsTrackId == track?.id && _lyricsLoading;
    final onRequestLyrics = selected && _link != .lost ? _requestLyrics : null;
    final onRetryLyrics = selected && _link != .lost ? () => _requestLyrics(force: true) : null;

    final isDesktop = switch (defaultTargetPlatform) {
      .macOS || .windows || .linux => true,
      _ => false,
    };
    Widget sheet = LayoutBuilder(
      builder: (context, bounds) {
        final useExpanded =
            bounds.maxHeight >= 480 &&
            (isDesktop
                ? bounds.maxWidth >= ExpandedShellBreakpoints.minWidth
                : bounds.maxWidth >= ExpandedShellBreakpoints.sidePaneWidth);
        if (useExpanded) {
          return ExpandedShell(
            tracks: trackList,
            current: currentTrack,
            playing: playing,
            play: playItem,
            favorite: favoriteItem,
            message: message,
            progress: _progress,
            onToggle: toggle,
            onLike: onLike,
            seekEpoch: seekEpoch,
            onSeek: onSeek,
            onNext: onNext,
            onPrevious: onPrevious,
            queue: queue,
            jumpToEntry: jumpToEntry,
            lyrics: activeLyrics,
            lyricsLoading: activeLyricsLoading,
            onRequestLyrics: onRequestLyrics,
            onRetryLyrics: onRetryLyrics,
            actionsController: _playerActions,
          );
        }
        return PlayerSheet(
          tracks: trackList,
          current: currentTrack,
          loadId: selected ? player?.loadId : null,
          inputEpoch: inputEpoch,
          playing: playing,
          message: message,
          play: playItem,
          favorite: favoriteItem,
          progress: _progress,
          onToggle: toggle,
          onLike: onLike,
          seekEpoch: seekEpoch,
          onSeek: onSeek,
          queue: queue,
          repeatMode: _hasRealQueue ? (player?.repeatMode ?? PlaybackRepeatMode.off) : null,
          shuffle: _hasRealQueue ? (player?.shuffle ?? false) : null,
          onNext: onNext,
          onPrevious: onPrevious,
          onToggleShuffle: bindQueue(.toggleShuffle),
          onCycleRepeat: bindQueue(.cycleRepeat),
          jumpToEntry: jumpToEntry,
          removeEntry: queue == null
              ? null
              : (entry) =>
                    bindQueue(.removeEntry, queueVersion: queue.version, entryId: entry.entryId),
          moveEntry: queue == null
              ? null
              : (entry, toIndex) => bindQueue(
                  .moveEntry,
                  queueVersion: queue.version,
                  entryId: entry.entryId,
                  toIndex: toIndex,
                ),
          onClearQueue: queue == null ? null : bindQueue(.clearQueue, queueVersion: queue.version),
          favoriteQueueEntry: queue == null || !canCommand || !selected
              ? null
              : (entry) => () {
                  if (inputEpoch != _inputEpoch) return;
                  _send(session, .favorite, player, target: entry.track, fromQueue: true);
                },
          lyrics: activeLyrics,
          lyricsLoading: activeLyricsLoading,
          onRequestLyrics: onRequestLyrics,
          onRetryLyrics: onRetryLyrics,
          actionsController: _playerActions,
        );
      },
    );
    if (_exploreGateway case final gateway?) {
      sheet = ExploreGatewayScope(gateway: gateway, child: sheet);
    }
    if (_homeGateway case final gateway?) {
      sheet = HomeGatewayScope(gateway: gateway, child: sheet);
    }
    if (_homeController case final controller?) {
      sheet = HomeScope(controller: controller, child: sheet);
    }
    Future<bool> command(
      MusicReader reader,
      PlaybackAction action,
      Track item, [
      List<String>? queueContext,
    ]) async {
      if (player == null ||
          inputEpoch != _inputEpoch ||
          !identical(reader, _library.value) ||
          _hasConflictingOrigins(item)) {
        return false;
      }
      if (action == .start && selected && item.id == track?.id && queueContext == null) {
        return _send(session, .toggle, player);
      }
      return _send(
        session,
        action,
        player,
        target: item,
        library: true,
        queueContext: queueContext,
      );
    }

    return MusicLibraryScope(
      notifier: _library,
      playCatalogTrack: _playCatalogTrack,
      command: (reader, action, item) => command(reader, action, item),
      commandWithContext: (reader, action, item, queueIds) =>
          command(reader, action, item, queueIds),
      child: sheet,
    );
  }
}
