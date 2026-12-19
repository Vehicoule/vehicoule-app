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

    value = read;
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
