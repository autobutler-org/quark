import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_emoji_service.dart';
import 'package:quark/utils/error_text.dart';

/// The household emoji routes (#5366) as the app calls them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final requests = <http.Request>[];

  void answer(int status, String body) {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request);
      return http.Response(body, status);
    });
  }

  setUp(requests.clear);
  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> add({int size = 3}) => ChatEmojiService.add(
    'our-dog',
    bytes: Uint8List(size),
    filename: 'dog.jpg',
  );

  test('lists every emoji with its version', () async {
    answer(
      200,
      jsonEncode({
        'emoji': [
          {'name': 'our-dog', 'updatedAt': 12},
          // Never a name the app could not ask for by its URL.
          {'name': '../users', 'updatedAt': 13},
        ],
      }),
    );

    final emoji = await ChatEmojiService.list();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/chat/emoji');
    expect(emoji, {'our-dog': 12});
  });

  test('a Quark without the routes has no list, and no error', () async {
    answer(404, '404 page not found');

    expect(await ChatEmojiService.list(), isNull);
  });

  test('a list that fails throws its status', () async {
    answer(500, jsonEncode({'error': 'disk trouble'}));

    await expectLater(
      ChatEmojiService.list(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 500)),
    );
  });

  test('reads a picture at its version', () async {
    answer(200, 'png');

    final bytes = await ChatEmojiService.read('our-dog', 12);

    expect(requests.single.url.path, '$apiBasePath/chat/emoji/our-dog');
    expect(requests.single.url.queryParameters, {'v': '12'});
    expect(utf8.decode(bytes), 'png');
  });

  test('adds a picture as the multipart field "file"', () async {
    answer(200, jsonEncode({'name': 'our-dog', 'updatedAt': 12}));

    await add();

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/chat/emoji/our-dog');
    expect(
      requests.single.headers['content-type'],
      startsWith('multipart/form-data'),
    );
    expect(
      latin1.decode(requests.single.bodyBytes),
      allOf(contains('name="file"'), contains('filename="dog.jpg"')),
    );
  });

  test('a picture over the limit is never sent', () async {
    answer(200, '{}');

    await expectLater(
      add(size: ChatEmojiService.maxBytes + 1),
      throwsA(
        isA<MessageException>().having(
          (e) => Errors.message(e, 'add the emoji'),
          'message',
          Errors.pictureTooLarge,
        ),
      ),
    );
    expect(requests, isEmpty);
  });

  test('a refusal shows the reason the Quark gave', () async {
    answer(
      409,
      jsonEncode({'error': 'an emoji with that name already exists'}),
    );

    await expectLater(
      add(),
      throwsA(
        predicate(
          (e) => Errors.message(
            e,
            'add the emoji',
          ).contains('emoji with that name already exists'),
        ),
      ),
    );
  });

  test('removes an emoji, and one already gone is no failure', () async {
    answer(204, '');
    await ChatEmojiService.remove('our-dog');
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/chat/emoji/our-dog');

    answer(404, jsonEncode({'error': 'no emoji has that name'}));
    await ChatEmojiService.remove('our-dog');

    answer(403, jsonEncode({'error': 'only an admin can remove an emoji'}));
    await expectLater(
      ChatEmojiService.remove('our-dog'),
      throwsA(isA<MessageException>()),
    );
  });
}
