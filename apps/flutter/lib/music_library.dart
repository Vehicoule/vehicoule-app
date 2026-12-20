import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'playback.g.dart';

/// Each reader belongs to one attachment and ordering. Start a new reader at offset zero.
/// A null reply means the read expired, never that the collection is empty.
typedef MusicReader = Future<MusicPage?> Function(
  int offset,
  int limit, [
  ListeningView? view,
  String? excluded,
]);

class MusicLibrary extends ValueNotifier<MusicReader?> {
  MusicLibrary(this._api) : super(null);

  final PlaybackApi _api;
  int? _revision;
  int _epoch = 0;

  @override
  set value(MusicReader? next) {
    _revision = null;
    _epoch++;
    super.value = next;
  }

  int? _revisionFor(MusicReader reader) => identical(value, reader) ? _revision : null;

  void attach(int revision) {
    Future<MusicPage?> read(int offset, int limit, [ListeningView? view, String? excluded]) async {
      if (!identical(value, read)) return null;
      MusicPage? page;
      try {
        page = view == null
            ? await _api.musicPage(revision, offset, limit)
            : await _api.listeningPage(revision, offset, limit, view, excluded);
      } on PlatformException catch (error) {
        page = MusicPage(
          tracks: [],
          problem: error.code == 'channel-error' ? .disconnected : .failed,
        );
      }
      return identical(value, read) ? page : null;
    }

    _revision = revision;
    super.value = read;
  }

  Future<DirectoryPage?> directoryPage(
    MusicReader reader,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    DirectoryPage? page;
    try {
      page = await _api.directoryPage(revision, artists, favoritesOnly, offset, limit);
    } on PlatformException catch (error) {
      page = DirectoryPage(
        items: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return identical(value, reader) ? page : null;
  }

  Future<MusicPage?> detailPage(MusicReader reader, String parentId, int offset, int limit) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    MusicPage? page;
    try {
      page = await _api.detailPage(revision, parentId, offset, limit);
    } on PlatformException catch (error) {
      page = MusicPage(
        tracks: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return identical(value, reader) ? page : null;
  }

  Future<MusicPage?> shuffleDetail(MusicReader reader, String parentId, [String? excluded]) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    MusicPage? page;
    try {
      page = await _api.shuffleDetail(revision, parentId, excluded);
    } on PlatformException catch (error) {
      page = MusicPage(
        tracks: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return identical(value, reader) ? page : null;
  }

  Future<bool> favoriteDestination(MusicReader reader, String id, bool liked) async {
    final revision = _revisionFor(reader);
    if (revision == null) return false;
    final epoch = _epoch;
    try {
      return await _api.favoriteDestination(revision, id, liked) == null &&
          value != null &&
          epoch == _epoch;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    value = null;
    super.dispose();
  }
}

class MusicLibraryScope extends InheritedNotifier<MusicLibrary> {
  const MusicLibraryScope({
    super.key,
    required this.command,
    required super.notifier,
    required super.child,
  });

  final Future<bool> Function(MusicReader, PlaybackAction, Track) command;

  static MusicLibraryScope? scopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MusicLibraryScope>();

  static MusicReader? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MusicLibraryScope>()?.notifier?.value;
}
