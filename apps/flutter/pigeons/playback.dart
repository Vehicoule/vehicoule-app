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

sealed class PlaybackEvent {}

class Connection extends PlaybackEvent {
  Connection(this.ready);
  bool ready;
}

class Track {
  Track(this.id, this.title, this.artist, this.liked, this.artworkAsset);
  String id;
  String title;
  String artist;
  bool liked;
  String? artworkAsset;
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
  );
  List<Track>? choices;
  Track? track;
  int? loadId;
  bool playing;
  bool selected;
  PlaybackProblem? problem;
  bool? seekable;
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
  );
  PlaybackAction action;
  String mediaId;
  String? selectedId;
  int? loadId;
  bool playing;
  bool liked;
  int? positionMs;
}

@HostApi()
abstract class PlaybackApi {
  @async
  PlaybackProblem? send(PlaybackCommand command);
}

@EventChannelApi()
abstract class PlaybackEvents {
  PlaybackEvent playbackEvents();
}
