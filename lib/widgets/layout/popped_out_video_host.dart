import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark_widgets/quark_widgets.dart' show VideoEditedFrame;
import 'package:video_player/video_player.dart';

/// Draws nothing but [video]'s picture while the whole app is in the system's
/// small window, as Android's picture-in-picture shows it (#5841).
///
/// It goes around everything else the app draws. The pages stay as they are
/// underneath, laid out for the full screen, so they are the same when the app
/// is back.
class PoppedOutVideoHost extends StatefulWidget {
  /// Shows [child], or [video]'s picture alone.
  const PoppedOutVideoHost({
    required this.video,
    required this.child,
    super.key,
  });

  /// The app's video.
  final VideoWindowController video;

  /// The rest of the app.
  final Widget child;

  @override
  State<PoppedOutVideoHost> createState() => _PoppedOutVideoHostState();
}

class _PoppedOutVideoHostState extends State<PoppedOutVideoHost> {
  // The screen as it was before the app shrank.
  late MediaQueryData _screen;

  @override
  Widget build(BuildContext context) {
    final now = MediaQuery.of(context);
    return ListenableBuilder(
      listenable: widget.video,
      builder: (context, _) {
        final session = widget.video.fillsApp ? widget.video.poppedOut : null;
        if (session == null) _screen = now;
        final size = session == null ? null : _screen.size;
        return Stack(
          fit: StackFit.expand,
          children: [
            // The same widgets either way, so the pages keep their state.
            Offstage(
              offstage: session != null,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: size?.width,
                maxWidth: size?.width,
                minHeight: size?.height,
                maxHeight: size?.height,
                child: MediaQuery(data: _screen, child: widget.child),
              ),
            ),
            if (session != null)
              ColoredBox(
                key: const ValueKey('popped_out_video'),
                color: Colors.black,
                child: Center(
                  child: VideoEditedFrame(
                    aspectRatio: session.player.value.aspectRatio,
                    edits: session.edits,
                    child: VideoPlayer(session.player),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
