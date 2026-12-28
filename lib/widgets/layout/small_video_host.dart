import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// Floats the video in [video]'s small window over every page (#5840).
///
/// It sits above the router, in the app's builder and inside
/// `MusicPlayerBarHost`, whose bar takes its room from the area the window
/// moves in.
class SmallVideoHost extends StatelessWidget {
  /// Shows [child] with [video]'s window over it.
  const SmallVideoHost({required this.video, required this.child, super.key});

  /// The app's video.
  final VideoWindowController video;

  /// The app's pages.
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: video,
    builder: (context, _) {
      final session = video.windowed;
      // The same widgets whether or not the window shows, so the pages keep
      // their state as it comes and goes.
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (session != null)
            Positioned.fill(
              key: ObjectKey(session),
              // Above the router there is no overlay for the tooltips.
              child: Overlay.wrap(
                child: ValueListenableBuilder(
                  valueListenable: session.player,
                  builder: (context, value, picture) => QuarkFloatingWindow(
                    title: session.name,
                    isPlaying: value.isPlaying,
                    error: value.hasError ? Errors.unplayableMedia : null,
                    onPlayPause: video.togglePlay,
                    onExpand: () => session.expand?.call(),
                    onClose: () => unawaited(video.close(session)),
                    child: picture!,
                  ),
                  child: ColoredBox(
                    color: Colors.black,
                    child: Center(
                      child: VideoEditedFrame(
                        aspectRatio: session.player.value.aspectRatio,
                        edits: session.edits,
                        child: RepaintBoundary(
                          key: session.pictureKey,
                          child: VideoPlayer(session.player),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
