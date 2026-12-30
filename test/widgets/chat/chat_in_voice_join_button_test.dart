import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/widgets/chat/chat_in_voice_join_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_rooms.dart';

/// The Join button on "Ada is in voice" (#5944), in and out of the room.
void main() {
  ChatChannel channel({bool isDirect = true}) => ChatChannel(
    id: 7,
    name: 'ada',
    kind: isDirect ? ChatChannel.directKind : 'channel',
    permissions: const {ChatPermission.readMessages},
  );

  testWidgets('joins, then says you are there', (tester) async {
    final rooms = FakeChatRooms();
    var joins = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatInVoiceJoinButton(
            rooms: rooms,
            channel: channel(),
            isWaitingForKey: false,
            messageId: '5',
            onJoin: () => joins++,
          ),
        ),
      ),
    );
    final button = find.byKey(const ValueKey('message_join_room_5'));

    await tester.tap(find.text('Join'));
    expect(joins, 1);

    rooms.change(
      () => rooms
        ..channelId = 7
        ..phase = ChatRoomPhase.inside,
    );
    await tester.pump();
    expect(find.text("You're in voice"), findsOneWidget);
    expect(tester.widget<TextButton>(button).onPressed, isNull);

    // Another room is no reason not to join this one.
    rooms.change(() => rooms.channelId = 8);
    await tester.pump();
    expect(find.text('Join'), findsOneWidget);
  });

  test('is only in direct messages, in a build with voice rooms', () {
    final rooms = FakeChatRooms();
    expect(ChatInVoiceJoinButton.isFor(rooms, channel()), isTrue);
    expect(
      ChatInVoiceJoinButton.isFor(rooms, channel(isDirect: false)),
      isFalse,
    );
    expect(
      ChatInVoiceJoinButton.isFor(FakeChatRooms(enabled: false), channel()),
      isFalse,
    );
  });
}
