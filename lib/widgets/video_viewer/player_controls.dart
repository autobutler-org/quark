import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/playback_time.dart';
import 'package:quark/widgets/video_viewer/picture_in_picture_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// The control strip overlaid on the video: progress (or the trim bar),
/// transport buttons, volume, speed, picture-in-picture where the platform has
/// it, and the fullscreen toggle.
///
/// Every icon button carries a tooltip, which is also the name a screen
/// reader announces. Play, pause and the ten-second skips include their key.
/// The seek bar is named "Playback position", and carries a tick at each of
/// [chapters]' starts.
class PlayerControls extends StatelessWidget {
  final VideoPlayerController controller;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onInteraction;
  final bool trimMode;
  final double trimStart;
  final double trimEnd;
  final ValueChanged<double>? onTrimStartChanged;
  final ValueChanged<double>? onTrimEndChanged;

  /// Opens the subtitle choices. Null leaves the subtitle button out, for a
  /// video with no file on the Quark to find subtitles beside.
  final VoidCallback? onSubtitles;

  /// Whether a subtitle track is on, which fills the subtitle button.
  final bool subtitlesOn;

  /// The video's chapters, marked on the seek bar.
  final List<ChapterItem> chapters;

  /// Opens the chapter list. Null leaves the chapters button out, for a
  /// video with none.
  final VoidCallback? onChapters;

  /// Shrinks the video into the small window. Null leaves the button out.
  final VoidCallback? onSmallWindow;

  const PlayerControls({
    super.key,
    required this.controller,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    required this.onInteraction,
    this.trimMode = false,
    this.trimStart = 0.0,
    this.trimEnd = 1.0,
    this.onTrimStartChanged,
    this.onTrimEndChanged,
    this.onSubtitles,
    this.subtitlesOn = false,
    this.chapters = const [],
    this.onChapters,
    this.onSmallWindow,
  });

  Future<void> _seekBy(Duration delta) async {
    final value = controller.value;
    final duration = value.duration;
    if (duration <= Duration.zero) {
      return;
    }

    final current = value.position;
    final target = current + delta;
    if (target < Duration.zero) {
      await controller.seekTo(Duration.zero);
      return;
    }
    if (target > duration) {
      await controller.seekTo(duration);
      return;
    }
    await controller.seekTo(target);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final duration = value.duration;
        final position = value.position;
        final isMuted = value.volume == 0;

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xB3000000)],
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (trimMode)
                TrimBar(
                  // Drawn over the video's dark scrim.
                  foreground: Colors.white,
                  start: trimStart,
                  end: trimEnd,
                  position: duration > Duration.zero
                      ? position.inMilliseconds / duration.inMilliseconds
                      : 0.0,
                  duration: controller.value.duration,
                  onStartChanged: (v) {
                    onTrimStartChanged?.call(v);
                    final ms = (v * controller.value.duration.inMilliseconds)
                        .round();
                    controller.seekTo(Duration(milliseconds: ms));
                  },
                  onEndChanged: (v) {
                    onTrimEndChanged?.call(v);
                    final ms = (v * controller.value.duration.inMilliseconds)
                        .round();
                    controller.seekTo(Duration(milliseconds: ms));
                  },
                )
              else
                // The scrubber's drag is a tap target. Merge this label onto it
                // (#3938).
                Stack(
                  children: [
                    MergeSemantics(
                      child: Semantics(
                        label: 'Playback position',
                        child: VideoProgressIndicator(
                          controller,
                          allowScrubbing: !trimMode,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          colors: VideoProgressColors(
                            playedColor: Theme.of(context).colorScheme.primary,
                            bufferedColor: Colors.white54,
                            backgroundColor: Colors.white24,
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: ChapterMarkers(
                        chapters: chapters,
                        duration: duration,
                      ),
                    ),
                  ],
                ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: value.isPlaying
                          ? 'Pause (Space)'
                          : 'Play (Space)',
                      onPressed: () {
                        onInteraction();
                        value.isPlaying
                            ? controller.pause()
                            : controller.play();
                      },
                      icon: Icon(
                        value.isPlaying
                            ? QuarkIcons.pause
                            : QuarkIcons.play_arrow,
                        color: Colors.white,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Back 10 seconds (←)',
                      onPressed: () {
                        onInteraction();
                        _seekBy(const Duration(seconds: -10));
                      },
                      icon: const Icon(
                        QuarkIcons.replay_10,
                        color: Colors.white,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Forward 10 seconds (→)',
                      onPressed: () {
                        onInteraction();
                        _seekBy(const Duration(seconds: 10));
                      },
                      icon: const Icon(
                        QuarkIcons.forward_10,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      '${formatPlaybackTime(position)} / ${formatPlaybackTime(duration)}',
                      style: const TextStyle(color: Colors.white),
                    ),
                    IconButton(
                      tooltip: isMuted ? 'Unmute' : 'Mute',
                      onPressed: () {
                        onInteraction();
                        controller.setVolume(isMuted ? 1 : 0);
                      },
                      icon: Icon(
                        isMuted ? QuarkIcons.volume_off : QuarkIcons.volume_up,
                        color: Colors.white,
                      ),
                    ),
                    QuarkPlaybackSpeedMenu(
                      speed: value.playbackSpeed,
                      onSelected: (speed) {
                        onInteraction();
                        controller.setPlaybackSpeed(speed);
                      },
                      textStyle: const TextStyle(color: Colors.white),
                    ),
                    if (onSubtitles case final onSubtitles?)
                      IconButton(
                        key: const ValueKey('video_subtitles_button'),
                        tooltip: 'Subtitles',
                        onPressed: () {
                          onInteraction();
                          onSubtitles();
                        },
                        icon: Icon(
                          subtitlesOn
                              ? QuarkIcons.subtitles
                              : QuarkIcons.subtitles_off,
                          color: Colors.white,
                        ),
                      ),
                    if (onChapters case final onChapters?)
                      IconButton(
                        key: const ValueKey('video_chapters_button'),
                        tooltip: 'Chapters',
                        onPressed: () {
                          onInteraction();
                          onChapters();
                        },
                        icon: const Icon(
                          QuarkIcons.format_list_numbered,
                          color: Colors.white,
                        ),
                      ),
                    if (onSmallWindow case final onSmallWindow?)
                      IconButton(
                        key: const ValueKey('video_small_window_button'),
                        tooltip: 'Small window',
                        onPressed: onSmallWindow,
                        icon: const Icon(
                          QuarkIcons.picture_in_picture,
                          color: Colors.white,
                        ),
                      ),
                    if (!trimMode)
                      PictureInPictureButton(
                        player: controller,
                        onInteraction: onInteraction,
                      ),
                    IconButton(
                      tooltip: isFullscreen
                          ? 'Exit full screen'
                          : 'Full screen',
                      onPressed: () {
                        onInteraction();
                        onToggleFullscreen();
                      },
                      icon: Icon(
                        isFullscreen
                            ? QuarkIcons.fullscreen_exit
                            : QuarkIcons.fullscreen,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
