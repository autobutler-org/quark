import 'package:flutter/widgets.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark_widgets/quark_widgets.dart' show VideoPlaybackEdits;
import 'package:video_player/video_player.dart';

/// One open video, with everything that has to outlive its page for it to play
/// on in the small window (#5840): the player, what saves the viewer's place,
/// and what the player reads from.
///
/// Whichever of the page and `VideoWindowController` has it disposes it.
class VideoSession {
  /// A session for the video [id], called [name], on [player].
  VideoSession({
    required this.id,
    required this.name,
    required this.player,
    this.playback,
    this.release,
    this.isChat = false,
  });

  /// Tells this video from every other, for a page opened on it again.
  final Object id;

  /// The file name.
  final String name;

  /// The player.
  final VideoPlayerController player;

  /// Saves the viewer's place; null for a video that keeps none.
  final VideoPlaybackController? playback;

  /// Frees what [player] reads from, once it is disposed: a local proxy, or a
  /// chat video's decrypted copy.
  final Future<void> Function()? release;

  /// Whether this is a decrypted chat video, which goes when chat locks.
  final bool isChat;

  /// Around the picture, wherever it shows. One key moves the same picture
  /// between the page and the window, since a browser stops a video that
  /// leaves the document.
  final GlobalKey pictureKey = GlobalKey();

  /// How the picture is cropped, turned and colored, wherever it shows.
  VideoPlaybackEdits edits = VideoPlaybackEdits.none;

  /// Opens the full page again.
  VoidCallback? expand;

  bool _saving = false;

  /// Keeps the viewer's place from here on, once the player is at the place
  /// it was left at.
  void startSavingPlace() {
    if (playback == null || _saving) return;
    _saving = true;
    player.addListener(_report);
  }

  void _report() {
    final value = player.value;
    playback!.report(
      value.position,
      value.duration,
      isPlaying: value.isPlaying,
    );
  }

  /// Saves that the viewer is at [position] now.
  Future<void> savePlace(Duration position) async {
    final playback = this.playback;
    if (playback == null || !_saving) return;
    final value = player.value;
    await playback.report(position, value.duration, isPlaying: value.isPlaying);
    await playback.flush();
  }

  /// Stops the video and frees everything it used. The place is saved first,
  /// unless [savePlace] is false.
  Future<void> dispose({bool savePlace = true}) {
    if (savePlace) playback?.flush();
    playback?.dispose();
    return disposePlayer();
  }

  /// Frees the player and what it reads from, for a page that goes on with
  /// [playback].
  Future<void> disposePlayer() async {
    player.removeListener(_report);
    await player.dispose();
    await release?.call();
  }
}
