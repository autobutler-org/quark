import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/chat/show_chat_room_people_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_rooms.dart';

/// Taking someone out of a voice room from the list of who is in it (#6011).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  Future<FakeChatRooms> open(
    WidgetTester tester, {
    required bool canRemove,
  }) async {
    final rooms = FakeChatRooms()
      ..inRoom[7] = const [
        ChatRoomPersonItem(id: '1', name: 'Me', isYou: true),
        ChatRoomPersonItem(id: '2', name: 'Ada'),
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showChatRoomPeopleSheet(
                context,
                rooms: rooms,
                channelId: 7,
                canRemove: canRemove,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return rooms;
  }

  testWidgets('asks once, then takes them out', (tester) async {
    final rooms = await open(tester, canRemove: true);
    expect(key('room_panel_remove_1'), findsNothing);

    await tester.tap(key('room_panel_remove_2'));
    await tester.pumpAndSettle();
    expect(find.text('Remove user 2 from voice?'), findsOneWidget);
    await tester.tap(key('remove_from_voice_cancel'));
    await tester.pumpAndSettle();
    expect(rooms.calls, isEmpty);

    await tester.tap(key('room_panel_remove_2'));
    await tester.pumpAndSettle();
    await tester.tap(key('remove_from_voice_confirm'));
    await tester.pumpAndSettle();
    expect(rooms.calls, ['remove 7 2']);
  });

  testWidgets('says when it failed', (tester) async {
    final rooms = await open(tester, canRemove: true);
    rooms.removeFails = Exception('no route');
    await tester.tap(key('room_panel_remove_2'));
    await tester.pumpAndSettle();
    await tester.tap(key('remove_from_voice_confirm'));
    await tester.pumpAndSettle();
    expect(find.textContaining('remove them from voice'), findsOneWidget);
  });

  testWidgets('someone who may only listen has no button', (tester) async {
    await open(tester, canRemove: false);
    expect(find.text('Ada'), findsOneWidget);
    expect(key('room_panel_remove_2'), findsNothing);
  });
}
