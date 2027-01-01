import 'package:quark/services/chat_room_device.dart';

/// A browser has no phone to hold a room with.
ChatRoomDevice createPhoneRoomDevice(
  void Function(ChatRoomDeviceEvent event) onEvent,
) => const NoChatRoomDevice();
