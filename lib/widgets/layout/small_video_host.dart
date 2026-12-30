import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/room_picture_window.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// Floats the video in [video]'s small window over every page (#5840), or the
/// camera of whoever is talking in the voice room this device is in (#5845).
///
/// There is one window. The room has it unless a video plays in it: joining a
/// room pauses the video, so it gives the window up then, and has it back once
/// it is played again, or no camera is left to show.
///
/// It sits above the router, in the app's builder and inside
/// `MusicPlayerBarHost`, whose bar takes its room from the area the window
/// moves in.
class SmallVideoHost extends StatelessWidget {
  /// Shows [child] with the window of [video] or [rooms] over it.
  const SmallVideoHost({
    required this.video,
    required this.rooms,
    required this.onOpenRoom,
    required this.child,
    super.key,
  });

  /// The app's video.
  final VideoWindowController video;

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// Goes to the channel with this id.
  final ValueChanged<int> onOpenRoom;

  /// The app's pages.
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([video, rooms]),
    builder: (context, _) {
      final session = video.windowed;
      final room = switch (rooms.windowPicture) {
        null => null,
        final item => RoomPictureWindow(
          rooms: rooms,
          item: item,
          onOpen: onOpenRoom,
        ),
      };
      // The same widgets whether or not the window shows, so the pages keep
      // their state as it comes and goes.
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (session != null || room != null)
            Positioned.fill(
              key: session == null
                  ? const ValueKey('room_picture_window')
                  : ObjectKey(session),
              // Above the router there is no overlay for the tooltips.
              child: Overlay.wrap(
                child: session == null
                    ? room!
                    : ValueListenableBuilder(
                        valueListenable: session.player,
                        builder: (context, value, picture) =>
                            room != null && !value.isPlaying
                            ? room
                            : QuarkFloatingWindow(
                                title: session.name,
                                isPlaying: value.isPlaying,
                                error: value.hasError
                                    ? Errors.unplayableMedia
                                    : null,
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
