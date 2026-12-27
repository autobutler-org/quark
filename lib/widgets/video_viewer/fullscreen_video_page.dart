import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/widgets/video_viewer/video_surface_with_controls.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart' show VideoPlaybackEdits;
import 'package:video_player/video_player.dart';

/// The video surface on a route of its own, landscape and immersive. A swipe
/// down leaves it for the page it was opened from (#5729).
class FullscreenVideoPage extends StatefulWidget {
  final VideoPlayerController controller;

  /// The video's subtitles, the same ones the inline player shows. Null
  /// shows none.
  final SubtitleController? subtitles;

  /// The video's chapters, the same ones the inline player marks. Null
  /// marks none.
  final VideoChaptersController? chapters;

  /// What plays after this episode. Null shows no up-next card.
  final UpNextController? upNext;

  /// Plays [upNext]'s episode now, from the card's Play now.
  final VoidCallback? onPlayNext;

  /// Playback edits applied over the video picture in full screen (#4210).
  final VideoPlaybackEdits edits;

  const FullscreenVideoPage({
    super.key,
    required this.controller,
    this.subtitles,
    this.chapters,
    this.upNext,
    this.onPlayNext,
    this.edits = VideoPlaybackEdits.none,
  });

  @override
  State<FullscreenVideoPage> createState() => _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends State<FullscreenVideoPage> {
  @override
  void initState() {
    super.initState();
    _enterFullscreenMode();
  }

  Future<void> _enterFullscreenMode() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _exitFullscreenMode() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    _exitFullscreenMode();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;

    return Scaffold(
      // The surface draws the black, which fades as a swipe down leaves.
      backgroundColor: Colors.transparent,
      body: VideoSurfaceWithControls(
        controller: widget.controller,
        isFullscreen: true,
        onToggleFullscreen: () => Navigator.of(context).pop(),
        onSwipeDown: () => Navigator.of(context).pop(),
        subtitles: widget.subtitles,
        chapters: widget.chapters,
        upNext: widget.upNext,
        onPlayNext: widget.onPlayNext,
        edits: widget.edits,
        topOverlay: Padding(
          padding: EdgeInsets.only(top: topInset + 8, left: 8),
          child: Align(
            alignment: Alignment.topLeft,
            child: IconButton(
              tooltip: 'Back',
              icon: const Icon(QuarkIcons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
        ),
      ),
    );
  }
}
