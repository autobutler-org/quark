import 'package:quark/services/chat_room_media.dart';

/// Voice rooms have no engine in a browser until #5940. `voiceRoomsEnabled` is
/// false there, so nothing calls this.
ChatRoomMedia createChatRoomMedia(
  void Function(ChatRoomMediaEvent event) onEvent,
) => throw UnsupportedError('voice rooms need an app (#5940)');
