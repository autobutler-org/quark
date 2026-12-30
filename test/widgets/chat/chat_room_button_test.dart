import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/widgets/chat/chat_room_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_rooms.dart';

/// What the voice room button offers (#5939), and where there is one at all.
void main() {
  ChatRoomButtonState state(FakeChatRooms rooms, {bool waiting = false}) =>
      ChatRoomButton.stateOf(rooms, 7, isWaitingForKey: waiting);

  test('the button follows the room', () {
    final rooms = FakeChatRooms();
    expect(state(rooms), ChatRoomButtonState.join);
    expect(state(rooms, waiting: true), ChatRoomButtonState.waitingForKey);

    rooms.full.add(7);
    expect(state(rooms), ChatRoomButtonState.full);

    rooms
      ..channelId = 7
      ..phase = ChatRoomPhase.joining;
    expect(state(rooms), ChatRoomButtonState.joining);
    rooms.phase = ChatRoomPhase.inside;
    expect(state(rooms), ChatRoomButtonState.leave);
    rooms.phase = ChatRoomPhase.reconnecting;
    expect(state(rooms, waiting: true), ChatRoomButtonState.leave);

    // Being in another room doesn't stop you from moving to this one.
    rooms
      ..full.clear()
      ..channelId = 8;
    expect(state(rooms), ChatRoomButtonState.join);
  });

  test('there is none when off, by alias, or where you may not read', () {
    ChatChannel channel({bool anonymous = false, bool canRead = true}) =>
        ChatChannel(
          id: 7,
          name: 'kitchen',
          anonymous: anonymous,
          permissions: {if (canRead) ChatPermission.readMessages},
        );
    final rooms = FakeChatRooms();
    expect(ChatRoomButton.isFor(rooms, channel()), isTrue);
    expect(ChatRoomButton.isFor(rooms, channel(anonymous: true)), isFalse);
    expect(ChatRoomButton.isFor(rooms, channel(canRead: false)), isFalse);
    expect(
      ChatRoomButton.isFor(FakeChatRooms(enabled: false), channel()),
      isFalse,
    );
  });
}
