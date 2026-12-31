import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/chat_room_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The voice room routes' wire shapes (#5934, #5939).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useFakeQuark();

  final joinId = Uint8List.fromList(List.generate(16, (i) => i));

  test('fetchRooms lists who is in each room', () async {
    answer(200, {
      'rooms': [
        {
          'channelId': 7,
          'userIds': [2, 3],
        },
      ],
    });
    final rooms = await ChatRoomService.fetchRooms();
    expect(requests.single.url.path, '$apiBasePath/chat/rooms');
    expect(rooms!.single.channelId, 7);
    expect(rooms.single.userIds, [2, 3]);
  });

  test('fetchRooms is null only when the Quark says it has no voice '
      'rooms', () async {
    answer(200, {'available': false, 'rooms': <Object>[]});
    expect(await ChatRoomService.fetchRooms(), isNull);
    answer(200, {'available': true, 'rooms': <Object>[]});
    expect(await ChatRoomService.fetchRooms(), isEmpty);
  });

  test('join posts the joinId and announcement', () async {
    answer(200, {
      'room': {'channelId': 7, 'members': <Object>[]},
      'canTalk': false,
      'postMessage': false,
      'url': '/api/v1/chat/rooms/signal/',
      'token': 't',
    });
    final entry = await ChatRoomService.join(
      7,
      joinId: joinId,
      announcement: Uint8List.fromList([1, 2]),
      rejoin: true,
    );
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/chat/channels/7/room/join');
    expect(jsonDecode(requests.single.body), {
      'joinId': base64Encode(joinId),
      'announcement': 'AQI=',
      'rejoin': true,
    });
    expect(entry.canTalk, isFalse);
    expect(entry.token, 't');
  });

  test('leave names the stay', () async {
    answer(204);
    await ChatRoomService.leave(7, joinId);
    expect(requests.single.url.path, '$apiBasePath/chat/channels/7/room/leave');
    expect(jsonDecode(requests.single.body), {'joinId': base64Encode(joinId)});
  });

  test('remove names the account and its stay', () async {
    answer(204);
    await ChatRoomService.remove(7, userId: 3, joinId: joinId);
    expect(
      requests.single.url.path,
      '$apiBasePath/chat/channels/7/room/remove',
    );
    expect(jsonDecode(requests.single.body), {
      'userId': 3,
      'joinId': base64Encode(joinId),
    });
  });

  test('a rejoin after being taken out is told apart', () async {
    answer(409, {'error': 'someone took you out', 'reason': 'taken_out'});
    await expectLater(
      ChatRoomService.join(
        7,
        joinId: joinId,
        announcement: joinId,
        rejoin: true,
      ),
      throwsA(isA<ChatRoomTakenOut>()),
    );
  });

  test('a missing room keeps its status, and a refusal its words', () async {
    answer(404, {'error': 'channel not found'});
    await expectLater(
      ChatRoomService.fetchMembers(7),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
    );
    answer(409, {'error': 'this voice room is full'});
    await expectLater(
      ChatRoomService.join(
        7,
        joinId: joinId,
        announcement: joinId,
        rejoin: false,
      ),
      throwsA(isA<MessageException>()),
    );
  });
}
