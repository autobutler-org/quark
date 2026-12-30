import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/widgets/chat/chat_room_pictures.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_rooms.dart';

/// The cameras of a voice room above its channel's messages (#5845).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  late FakeChatRooms rooms;
  setUp(
    () => rooms = FakeChatRooms()
      ..phase = ChatRoomPhase.inside
      ..channelId = 7
      ..pictures = const [
        ChatRoomPictureItem(
          person: ChatRoomPersonItem(id: '1', name: 'Me'),
          isShowing: true,
          isOwn: true,
        ),
        ChatRoomPictureItem(
          person: ChatRoomPersonItem(id: '2', name: 'Ada'),
        ),
      ],
  );

  Future<void> pump(
    WidgetTester tester, {
    int channelId = 7,
    bool isCovered = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: ChatRoomPictures(
            rooms: rooms,
            channelId: channelId,
            isCovered: isCovered,
            child: const Text('messages'),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('shows only in the open channel, and says so', (tester) async {
    await pump(tester);
    expect(key('video_1'), findsOneWidget);
    expect(key('video_2'), findsOneWidget);
    expect(key('room_picture_avatar_2'), findsOneWidget);
    expect(find.text('messages'), findsOneWidget);
    expect(rooms.isShownInChannel, isTrue);

    await pump(tester, isCovered: true);
    expect(key('video_1'), findsNothing);
    expect(find.text('messages'), findsOneWidget);
    expect(rooms.isShownInChannel, isFalse);

    await pump(tester);
    expect(rooms.isShownInChannel, isTrue);
    await pump(tester, channelId: 8);
    expect(key('video_1'), findsNothing);
    expect(rooms.isShownInChannel, isFalse);

    await pump(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(rooms.isShownInChannel, isFalse);
  });

  testWidgets('a phone switches at once, a computer picks from a list', (
    tester,
  ) async {
    await pump(tester);
    expect(key('room_picture_camera'), findsNothing, reason: 'only one');

    rooms.change(
      () => rooms.cameras = const [ChatRoomCamera.front, ChatRoomCamera.back],
    );
    await tester.pump();
    await tester.tap(key('room_picture_camera'));
    expect(rooms.calls.last, 'flip');

    rooms.change(
      () => rooms
        ..cameras = const [
          ChatRoomCamera(id: 'usb', name: 'USB camera'),
          ChatRoomCamera(id: 'desk', name: 'Desk camera'),
        ]
        ..cameraId = 'usb',
    );
    await tester.pump();
    await tester.tap(key('room_picture_camera'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desk camera'));
    await tester.pumpAndSettle();
    expect(rooms.calls.last, 'camera desk');
    expect(find.text('Desk camera'), findsNothing);
  });
}
