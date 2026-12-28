import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/video_viewer/video_surface_with_controls.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show VideoCropAspect, VideoCropRect, VideoPlaybackEdits;
import 'package:video_player/video_player.dart';

/// The video surface as it appears inside the page, with rounded corners.
class InlineVideoPlayer extends StatelessWidget {
  final VideoPlayerController controller;
  final VoidCallback onToggleFullscreen;

  /// Passed to [VideoSurfaceWithControls.frameKey] for Save frame.
  final GlobalKey? frameKey;
  final bool trimMode;
  final double trimStart;
  final double trimEnd;
  final ValueChanged<double>? onTrimStartChanged;
  final ValueChanged<double>? onTrimEndChanged;

  /// Passed to [VideoSurfaceWithControls.subtitles].
  final SubtitleController? subtitles;

  /// Passed to [VideoSurfaceWithControls.chapters].
  final VideoChaptersController? chapters;

  /// Passed to [VideoSurfaceWithControls.upNext].
  final UpNextController? upNext;

  /// Passed to [VideoSurfaceWithControls.onPlayNext].
  final VoidCallback? onPlayNext;

  /// Passed to [VideoSurfaceWithControls.edits].
  final VideoPlaybackEdits edits;

  /// Passed to [VideoSurfaceWithControls.showOriginal].
  final bool showOriginal;

  /// Passed to [VideoSurfaceWithControls.cropMode].
  final bool cropMode;

  /// Passed to [VideoSurfaceWithControls.cropAspect].
  final VideoCropAspect cropAspect;

  /// Passed to [VideoSurfaceWithControls.onCropChanged].
  final ValueChanged<VideoCropRect>? onCropChanged;

  /// Passed to [VideoSurfaceWithControls.onSwipeDown].
  final VoidCallback? onSwipeDown;

  /// Passed to [VideoSurfaceWithControls.pull].
  final ValueNotifier<PhotoPull>? pull;

  /// Passed to [VideoSurfaceWithControls.onSmallWindow].
  final VoidCallback? onSmallWindow;

  const InlineVideoPlayer({
    super.key,
    required this.controller,
    required this.onToggleFullscreen,
    this.frameKey,
    this.trimMode = false,
    this.trimStart = 0.0,
    this.trimEnd = 1.0,
    this.onTrimStartChanged,
    this.onTrimEndChanged,
    this.subtitles,
    this.chapters,
    this.upNext,
    this.onPlayNext,
    this.edits = VideoPlaybackEdits.none,
    this.showOriginal = false,
    this.cropMode = false,
    this.cropAspect = VideoCropAspect.free,
    this.onCropChanged,
    this.onSwipeDown,
    this.pull,
    this.onSmallWindow,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: VideoSurfaceWithControls(
        controller: controller,
        isFullscreen: false,
        onToggleFullscreen: onToggleFullscreen,
        frameKey: frameKey,
        trimMode: trimMode,
        trimStart: trimStart,
        trimEnd: trimEnd,
        onTrimStartChanged: onTrimStartChanged,
        onTrimEndChanged: onTrimEndChanged,
        subtitles: subtitles,
        chapters: chapters,
        upNext: upNext,
        onPlayNext: onPlayNext,
        edits: edits,
        showOriginal: showOriginal,
        cropMode: cropMode,
        cropAspect: cropAspect,
        onCropChanged: onCropChanged,
        onSwipeDown: onSwipeDown,
        pull: pull,
        onSmallWindow: onSmallWindow,
      ),
    );
  }
}
