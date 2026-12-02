import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// A Live Photo's motion, drawn over its still and faded in only while it
/// plays (#4158).
///
/// The caller gives it the still's own box, and the video covers that box
/// whatever its own size, so the picture does not jump when the motion
/// starts or ends. It takes no pointer events: the still underneath keeps
/// the zoom and double-tap.
///
/// It also answers the controller's arrival hint: played once the motion is
/// ready, or skipped under reduced motion.
class LiveMotionLayer extends StatefulWidget {
  /// The Live Photo whose motion this draws.
  final LivePhotoController controller;

  const LiveMotionLayer({super.key, required this.controller});

  @override
  State<LiveMotionLayer> createState() => _LiveMotionLayerState();
}

class _LiveMotionLayerState extends State<LiveMotionLayer> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_answerHint);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _answerHint();
  }

  @override
  void didUpdateWidget(LiveMotionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_answerHint);
    widget.controller.addListener(_answerHint);
    _answerHint();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_answerHint);
    super.dispose();
  }

  void _answerHint() {
    final controller = widget.controller;
    if (!mounted || !controller.hintPending) return;
    reduceMotionOf(context) ? controller.skipHint() : controller.playHint();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final player = widget.controller.player;
      if (player == null ||
          widget.controller.status != LiveMotionStatus.ready) {
        return const SizedBox.shrink();
      }
      return IgnorePointer(
        child: AnimatedOpacity(
          opacity: widget.controller.playing ? 1 : 0,
          duration: ImageViewerConfig.liveFadeDuration,
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(
              size: player.value.size,
              child: VideoPlayer(player),
            ),
          ),
        ),
      );
    },
  );
}
