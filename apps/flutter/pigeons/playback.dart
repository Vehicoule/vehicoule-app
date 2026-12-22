import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/playback.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/org/vehicoule/flutter/Playback.g.kt',
    kotlinOptions: KotlinOptions(package: 'org.vehicoule.flutter'),
  ),
)
enum PlaybackAction { start, toggle, favorite, seek }

enum PlaybackProblem { disconnected, storage, offline, unavailable, failed }

enum PlaybackRepeatMode { off, all, one }

enum QueueAction {
  next,
  previous,
  toggleShuffle,
  cycleRepeat,
  jumpToEntry,
  removeEntry,
  moveEntry,
  clearQueue,
}

sealed class PlaybackEvent {}

class Connection extends PlaybackEvent {
  Connection(this.ready);
  bool ready;
}

class QueueChanged extends PlaybackEvent {
  QueueChanged(this.revision);
  int revision;
}

class HomeChanged extends PlaybackEvent {
  HomeChanged(this.version);
  int version;
}

enum ListeningView { history, days30, months6, year, shuffleHistory }

class ListeningInfo {
  ListeningInfo(this.occurrence, this.startedAtMs, this.plays, this.delta);
  int? occurrence;
  int? startedAtMs;
  int plays;
  int? delta;
}

class Track {
  Track(
    this.id,
    this.title,
    this.artist,
    this.liked,
    this.artworkAsset,
    this.imported,
    this.listening,
    this.discNumber,
    this.trackNumber,
    this.parentId,
    this.playlistId,
    this.localOrigin,
    this.downloadId,
  );
  String id;
  String title;
  String artist;
  bool liked;
  String? artworkAsset;
  bool? imported;
  ListeningInfo? listening;
  int? discNumber;
  int? trackNumber;
  String? parentId;
  String? playlistId;
  String? localOrigin;
  String? downloadId;
}

class QueueEntry {
  QueueEntry(this.entryId, this.track);
  int entryId;
  Track track;
}

class QueueSnapshot {
  QueueSnapshot(this.entries, this.currentIndex, this.currentEntryId, this.version, this.problem);
  List<QueueEntry> entries;
  int? currentIndex;
  int? currentEntryId;
  int version;
  PlaybackProblem? problem;
}

class Player extends PlaybackEvent {
  Player(
    this.track,
    this.loadId,
    this.playing,
    this.problem,
    this.selected,
    this.choices,
    this.seekable,
    this.libraryRevision,
    this.repeatMode,
    this.shuffle,
    this.queueRevision,
  );
  List<Track>? choices;
  Track? track;
  int? loadId;
  bool playing;
  bool selected;
  PlaybackProblem? problem;
  bool seekable;
  int? libraryRevision;
  PlaybackRepeatMode? repeatMode;
  bool? shuffle;
  int? queueRevision;
}

class Position extends PlaybackEvent {
  Position(this.loadId, this.positionMs, this.durationMs, this.advancing);
  int? loadId;
  int positionMs;
  int durationMs;
  bool advancing;
}

class PlaybackCommand {
  PlaybackCommand(
    this.action,
    this.mediaId,
    this.selectedId,
    this.loadId,
    this.playing,
    this.liked,
    this.positionMs,
    this.fromLikedTracks,
    this.fromListening,
    this.parentId,
    this.playlistId,
    this.localOrigin,
    this.downloadId,
    this.fromQueue,
    this.fromCatalog,
    this.queueIds,
  );
  PlaybackAction action;
  String mediaId;
  String? selectedId;
  int? loadId;
  bool playing;
  bool liked;
  int? positionMs;
  bool? fromLikedTracks;
  bool? fromListening;
  String? parentId;
  String? playlistId;
  String? localOrigin;
  String? downloadId;
  bool? fromQueue;
  bool? fromCatalog;
  List<String>? queueIds;
}

class QueueCommand {
  QueueCommand(
    this.action,
    this.selectedId,
    this.loadId,
    this.queueVersion,
    this.entryId,
    this.toIndex,
  );
  QueueAction action;
  String? selectedId;
  int? loadId;
  int? queueVersion;
  int? entryId;
  int? toIndex;
}

class MusicOverview {
  MusicOverview(
    this.savedTracks,
    this.likedTracks,
    this.hasHistory,
    this.hasAlbums,
    this.hasArtists,
  );
  int savedTracks;
  int likedTracks;
  bool? hasHistory;
  bool? hasAlbums;
  bool? hasArtists;
}

class MusicPage {
  MusicPage(this.tracks, this.overview, this.problem, this.discs);
  List<Track> tracks;
  MusicOverview? overview;
  PlaybackProblem? problem;
  List<int>? discs;
}

class MusicDestination {
  MusicDestination(this.id, this.title, this.artist, this.liked, this.subtitle, this.artworkAsset);
  String id;
  String title;
  bool artist;
  bool liked;
  String? subtitle;
  String? artworkAsset;
}

class DirectoryPage {
  DirectoryPage(this.items, this.problem, this.artistIndex);
  List<MusicDestination> items;
  PlaybackProblem? problem;
  List<String>? artistIndex;
}

class MusicPlaylist {
  MusicPlaylist(this.id, this.title, this.version, this.count, this.artworkAsset);
  String id;
  String title;
  String version;
  int count;
  String? artworkAsset;
}

class PlaylistDirectory {
  PlaylistDirectory(this.items, this.problem);
  List<MusicPlaylist> items;
  PlaybackProblem? problem;
}

class PlaylistPage {
  PlaylistPage(this.playlist, this.tracks, this.problem);
  MusicPlaylist? playlist;
  List<Track> tracks;
  PlaybackProblem? problem;
}

enum PlaylistAction { create, rename, append, remove, move, delete }

class PlaylistEdit {
  PlaylistEdit(
    this.action,
    this.id,
    this.version,
    this.title,
    this.trackId,
    this.position,
    this.target,
  );
  PlaylistAction action;
  String? id;
  String? version;
  String? title;
  String? trackId;
  int? position;
  int? target;
}

class PlaylistResult {
  PlaylistResult(this.stale, this.id, this.problem);
  bool stale;
  String? id;
  PlaybackProblem? problem;
}

class LocalFolder {
  LocalFolder(this.id, this.title, this.count, this.revoked, this.failed);
  String id;
  String title;
  int count;
  bool revoked;
  bool failed;
}

class FolderPage {
  FolderPage(this.items, this.problem);
  List<LocalFolder> items;
  PlaybackProblem? problem;
}

enum OfflineUniverse { music, video, books }

enum OfflineStatus { queued, downloading, completed, failed, cancelled }

enum OfflineAction { cancel, retry, remove }

class OfflineEntry {
  OfflineEntry(
    this.id,
    this.version,
    this.item,
    this.universe,
    this.status,
    this.downloadedBytes,
    this.totalBytes,
    this.reclaimableBytes,
    this.playable,
    this.canCancel,
    this.canRetry,
    this.canRemove,
  );
  String id;
  String version;
  Track item;
  OfflineUniverse universe;
  OfflineStatus status;
  int downloadedBytes;
  int? totalBytes;
  int reclaimableBytes;
  bool playable;
  bool canCancel;
  bool canRetry;
  bool canRemove;
}

class OfflinePage {
  OfflinePage(this.items, this.problem);
  List<OfflineEntry> items;
  PlaybackProblem? problem;
}

enum LyricsStatus { text, instrumental, unavailable, offline, failed }

class LyricsResult {
  LyricsResult(this.status, this.plain, this.synced);
  LyricsStatus status;
  String? plain;
  String? synced;
}

enum AppThemeMode { system, zinc, graphite }

enum AppLanguageMode { system, en, fr }

class AppSettings {
  AppSettings(this.theme, this.language);
  AppThemeMode theme;
  AppLanguageMode language;
}

class AppSettingsResult {
  AppSettingsResult(this.settings, this.problem);
  AppSettings? settings;
  PlaybackProblem? problem;
}

@HostApi()
abstract class PlaybackApi {
  @async
  PlaybackProblem? send(PlaybackCommand command);

  @async
  MusicPage? musicPage(int revision, int offset, int limit);

  @async
  MusicPage? listeningPage(
    int revision,
    int offset,
    int limit,
    ListeningView view,
    String? excluded,
  );

  @async
  DirectoryPage? directoryPage(
    int revision,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  );

  @async
  DirectoryPage? artistPage(int revision, String bucket, bool favoritesOnly, int offset, int limit);

  @async
  MusicPage? detailPage(int revision, String parentId, int offset, int limit);

  @async
  MusicPage? discPage(int revision, String parentId, int disc, int offset, int limit);

  @async
  MusicPage? shuffleDetail(int revision, String parentId, String? excluded);

  @async
  MusicPage? shuffleDisc(int revision, String parentId, int disc, String? excluded);

  @async
  PlaybackProblem? favoriteDestination(int revision, String id, bool liked);

  @async
  PlaylistDirectory? playlists(int revision, int offset, int limit);

  @async
  PlaylistPage? playlistPage(int revision, String id, int offset, int limit);

  @async
  MusicPage? playlistCandidates(int revision, int offset, int limit);

  @async
  MusicPage? shufflePlaylist(int revision, String id, String? excluded);

  @async
  PlaylistResult? editPlaylist(int revision, PlaylistEdit edit);

  @async
  FolderPage? localFolders(int revision, int offset, int limit);

  @async
  MusicPage? localTracks(int revision, String? folderId, int offset, int limit);

  @async
  OfflinePage? offlinePage(int revision, bool transfers, int offset, int limit);

  @async
  PlaybackProblem? manageDownload(int revision, String id, String version, OfflineAction action);

  @async
  QueueSnapshot? queueSnapshot(int queueRevision, int libraryRevision);

  @async
  PlaybackProblem? sendQueue(QueueCommand command);

  @async
  LyricsResult? fetchLyrics(String mediaId);

  @async
  AppSettingsResult? appSettings();

  @async
  AppSettingsResult? updateAppSettings(AppSettings settings);
}

@EventChannelApi()
abstract class PlaybackEvents {
  PlaybackEvent playbackEvents();
}

enum AudioImportResult { imported, cancelled, invalidAudio, failed }

enum FolderResult { completed, cancelled, revoked, failed }

@HostApi()
abstract class AudioImportApi {
  @async
  AudioImportResult pickAudio();

  @async
  FolderResult pickFolder();

  @async
  FolderResult rescanFolder(String id);

  @async
  FolderResult stopFolder(String id);
}

enum PluginProblem {
  disconnected,
  offline,
  timeout,
  invalidSource,
  verificationFailed,
  notFound,
  storage,
  failed,
}

class PluginInfo {
  PluginInfo(
    this.id,
    this.name,
    this.version,
    this.contractVersion,
    this.universes,
    this.capabilities,
    this.enabled,
    this.active,
    this.updateAvailableVersion,
  );
  String id;
  String name;
  String version;
  String contractVersion;
  List<String> universes;
  List<String> capabilities;
  bool enabled;
  bool active;
  String? updateAvailableVersion;
}

class CatalogEntry {
  CatalogEntry(
    this.id,
    this.name,
    this.version,
    this.contractVersion,
    this.universes,
    this.capabilities,
    this.installedVersion,
    this.updateAvailable,
  );
  String id;
  String name;
  String version;
  String contractVersion;
  List<String> universes;
  List<String> capabilities;
  String? installedVersion;
  bool updateAvailable;
}

class PluginCatalogState {
  PluginCatalogState(
    this.firstRunComplete,
    this.catalogUrl,
    this.defaultCatalogUrl,
    this.plugins,
    this.pendingUpdateCount,
  );
  bool firstRunComplete;
  String? catalogUrl;
  String defaultCatalogUrl;
  List<PluginInfo> plugins;
  int pendingUpdateCount;
}

class PluginStateResult {
  PluginStateResult(this.state, this.problem);
  PluginCatalogState? state;
  PluginProblem? problem;
}

class CatalogCheckResult {
  CatalogCheckResult(this.entries, this.state, this.problem);
  List<CatalogEntry>? entries;
  PluginCatalogState? state;
  PluginProblem? problem;
}

class PluginActionResult {
  PluginActionResult(this.plugin, this.state, this.problem);
  PluginInfo? plugin;
  PluginCatalogState? state;
  PluginProblem? problem;
}

@HostApi()
abstract class PluginApi {
  @async
  PluginStateResult pluginState();

  @async
  PluginStateResult completeFirstRun(bool installAll);

  @async
  PluginStateResult setCatalogSource(String? url);

  @async
  CatalogCheckResult checkCatalogUpdates();

  @async
  PluginActionResult installPlugin(String pluginId);

  @async
  PluginActionResult updatePlugin(String pluginId);

  @async
  PluginStateResult dismissPluginUpdate(String pluginId);

  @async
  PluginActionResult setPluginEnabled(String pluginId, bool enabled);

  @async
  PluginStateResult uninstallPlugin(String pluginId);
}

class ArtworkBytes {
  ArtworkBytes(this.bytes, this.accentR, this.accentG, this.accentB, this.accentIsFallback);
  Uint8List bytes;
  int accentR;
  int accentG;
  int accentB;
  bool accentIsFallback;
}

@HostApi()
abstract class ArtworkApi {
  @async
  ArtworkBytes? artworkBytes(String mediaId);
}

enum HostSearchProblem { disconnected, offline, timeout, revoked, noProvider, storage, failed }

enum HostSearchKind { all, tracks, albums, artists, playlists, lyrics }

enum HostSearchUniverse { music, video, books }

class HostSearchHit {
  HostSearchHit(
    this.id,
    this.providerId,
    this.pluginId,
    this.providerName,
    this.kind,
    this.title,
    this.subtitle,
    this.artists,
    this.album,
    this.durationMs,
    this.artworkAsset,
    this.explicit,
    this.isLocal,
  );
  String id;
  String providerId;
  String pluginId;
  String providerName;
  HostSearchKind kind;
  String title;
  String? subtitle;
  String artists;
  String? album;
  int? durationMs;
  String? artworkAsset;
  bool explicit;
  bool isLocal;
}

class HostLyricMatch {
  HostLyricMatch(
    this.pluginId,
    this.providerName,
    this.providerId,
    this.title,
    this.artists,
    this.album,
    this.durationMs,
  );
  String pluginId;
  String providerName;
  String providerId;
  String title;
  String artists;
  String? album;
  int? durationMs;
}

class HostSearchResults {
  HostSearchResults(
    this.query,
    this.localHits,
    this.remoteHits,
    this.lyricMatches,
    this.failedProviders,
    this.problem,
  );
  String query;
  List<HostSearchHit> localHits;
  List<HostSearchHit> remoteHits;
  List<HostLyricMatch> lyricMatches;
  List<String> failedProviders;
  HostSearchProblem? problem;
}

class HostSaveHitResult {
  HostSaveHitResult(this.savedId, this.problem);
  String? savedId;
  HostSearchProblem? problem;
}

@HostApi()
abstract class SearchApi {
  @async
  HostSearchResults searchUnified(
    String query,
    HostSearchUniverse universe,
    HostSearchKind kind,
    bool includeLyrics,
  );

  @async
  HostSearchResults searchLocal(String query, HostSearchUniverse universe, HostSearchKind kind);

  @async
  HostSearchProblem? cancelSearch();

  @async
  HostSaveHitResult saveSearchHit(String pluginId, String providerId);
}

enum HostCatalogProblem { disconnected, offline, timeout, unavailable, failed }

enum HostCatalogKind { track, album, artist, playlist }

class HostHomeShelfItem {
  HostHomeShelfItem(
    this.pluginId,
    this.providerId,
    this.kind,
    this.title,
    this.subtitle,
    this.artworkAsset,
    this.explicit,
  );
  String pluginId;
  String providerId;
  HostCatalogKind kind;
  String title;
  String? subtitle;
  String? artworkAsset;
  bool explicit;
}

class HostHomeShelf {
  HostHomeShelf(this.id, this.pluginId, this.providerName, this.title, this.subtitle, this.items);
  String id;
  String pluginId;
  String providerName;
  String title;
  String? subtitle;
  List<HostHomeShelfItem> items;
}

class HostHomeSnapshot {
  HostHomeSnapshot(this.version, this.resumeItems, this.randomPick, this.shelves, this.problem);
  int version;
  List<Track> resumeItems;
  Track? randomPick;
  List<HostHomeShelf> shelves;
  HostCatalogProblem? problem;
}

class HostCatalogDetailResult {
  HostCatalogDetailResult(
    this.pluginId,
    this.providerId,
    this.providerName,
    this.kind,
    this.title,
    this.subtitle,
    this.artworkAsset,
    this.tracks,
    this.problem,
  );
  String? pluginId;
  String? providerId;
  String? providerName;
  HostCatalogKind? kind;
  String? title;
  String? subtitle;
  String? artworkAsset;
  List<HostHomeShelfItem> tracks;
  HostCatalogProblem? problem;
}

class HostExploreHomeResult {
  HostExploreHomeResult(this.shelves, this.problem);
  List<HostHomeShelf> shelves;
  HostCatalogProblem? problem;
}

class HostIngestTrackResult {
  HostIngestTrackResult(this.track, this.problem);
  Track? track;
  HostCatalogProblem? problem;
}

enum HostDownloadPhase { none, queued, downloading, completed, failed }

class HostDownloadState {
  HostDownloadState(
    this.phase,
    this.downloadId,
    this.version,
    this.bytesDownloaded,
    this.totalBytes,
    this.reclaimableBytes,
    this.problem,
  );
  HostDownloadPhase phase;
  String? downloadId;
  String? version;
  int bytesDownloaded;
  int? totalBytes;
  int reclaimableBytes;
  HostCatalogProblem? problem;
}

@HostApi()
abstract class CatalogApi {
  @async
  HostHomeSnapshot homeSnapshot();

  @async
  HostHomeSnapshot refreshHome(String? locale);

  @async
  HostExploreHomeResult catalogHome(String? locale);

  @async
  HostCatalogDetailResult catalogDetail(
    String pluginId,
    String providerId,
    HostCatalogKind kind,
    String? locale,
  );

  @async
  HostIngestTrackResult ingestCatalogTrack(String pluginId, String providerId);

  @async
  HostDownloadState trackDownloadState(String mediaId);

  @async
  HostDownloadState startTrackDownload(String mediaId);

  @async
  HostDownloadState cancelTrackDownload(String mediaId, String downloadId, String version);

  @async
  HostDownloadState removeTrackOfflineCopy(String mediaId, String downloadId, String version);
}
