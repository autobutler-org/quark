import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/widgets/chat/chat_room_avatar.dart';
import 'package:quark/widgets/chat/show_chat_cameras_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The cameras of [channelId]'s voice room above its messages, [child], while
/// this device is in that room (#5845).
///
/// It tells [rooms] while it shows them, so that the small window over the
/// other pages closes. [isCovered] says that another page lies over this one:
/// the pictures go then, since the Quark sends one for as long as it is built.
class ChatRoomPictures extends StatefulWidget {
  /// Shows the pictures of [channelId]'s room above [child].
  const ChatRoomPictures({
    required this.rooms,
    required this.channelId,
    required this.isCovered,
    required this.child,
    super.key,
  });

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// The channel that is open, or null for none.
  final int? channelId;

  /// Whether another page lies over the channel.
  final bool isCovered;

  /// The channel's messages.
  final Widget child;

  @override
  State<ChatRoomPictures> createState() => _ChatRoomPicturesState();
}

class _ChatRoomPicturesState extends State<ChatRoomPictures> {
  bool get _isShown =>
      !widget.isCovered &&
      widget.channelId != null &&
      widget.rooms.channelId == widget.channelId;

  @override
  void initState() {
    super.initState();
    widget.rooms.addListener(_tell);
    _tell();
  }

  @override
  void didUpdateWidget(ChatRoomPictures old) {
    super.didUpdateWidget(old);
    _tell();
  }

  @override
  void dispose() {
    final rooms = widget.rooms..removeListener(_tell);
    // The window it may open is built above this, so not during the frame.
    scheduleMicrotask(() => rooms.setShownInChannel(this, isShown: false));
    super.dispose();
  }

  void _tell() => scheduleMicrotask(() {
    if (mounted) widget.rooms.setShownInChannel(this, isShown: _isShown);
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.rooms,
    builder: (context, child) {
      final rooms = widget.rooms;
      return QuarkRoomPictures(
        pictures: _isShown ? rooms.pictures : const [],
        pictureBuilder: (_, id) =>
            rooms.pictureOf(int.parse(id)) ?? const SizedBox.expand(),
        avatarBuilder: (_, id, size) =>
            ChatRoomAvatar(rooms: rooms, userId: id, size: size),
        chooseCameraTooltip: rooms.canFlipCamera
            ? 'Switch camera'
            : 'Choose camera',
        onChooseCamera: rooms.cameras.length < 2
            ? null
            : () => unawaited(
                rooms.canFlipCamera
                    ? rooms.flipCamera()
                    : showChatCamerasSheet(context, rooms: rooms),
              ),
        child: child!,
      );
    },
    child: widget.child,
  );
}
