import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/chat_names_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The chat nickname routes (#5386) as the app calls them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  List<String> recorded() => [
    for (final request in requests)
      '${request.method} ${request.url.path} ${request.body}'.trim(),
  ];

  test('lists them', () async {
    answer(200, {
      'nicknames': [
        {'userId': 8, 'username': 'bob', 'nickname': 'Bobby'},
        {'userId': 9, 'username': 'cy'},
      ],
    });
    expect(await ChatNamesService.listNicknames(), [
      (userId: 8, username: 'bob', nickname: 'Bobby'),
    ]);
    expect(recorded(), ['GET $apiBasePath/chat/nicknames']);
  });

  test('a Quark without the route has no list, and no error', () async {
    answer(404, null);
    expect(await ChatNamesService.listNicknames(), isNull);
  });

  test('sets one and clears one', () async {
    answer(200, {'userId': 7, 'username': 'ada', 'nickname': 'Annie'});
    await ChatNamesService.setNickname('Annie');
    answer(204, null);
    await ChatNamesService.clearNickname(8);
    expect(recorded(), [
      'PUT $apiBasePath/chat/nickname {"nickname":"Annie"}',
      'DELETE $apiBasePath/chat/nicknames/8',
    ]);
  });

  test('a refusal says what to do, and never whose name it is', () async {
    Future<String> refusal(int status, String error) async {
      answer(status, {'error': error});
      try {
        await ChatNamesService.setNickname('Bobby');
      } catch (e) {
        return Errors.chatNickname(e, 'save the nickname');
      }
      return 'saved';
    }

    expect(await refusal(409, 'bob has it'), Errors.chatNicknameTaken);
    expect(
      await refusal(400, 'a nickname has 1 to 32 letters'),
      'A nickname has 1 to 32 letters.',
    );
  });

  test('sets a label in a channel and clears one', () async {
    answer(200, {'label': 'Cook'});
    await ChatNamesService.setLabel(3, 'Cook');
    answer(204, null);
    await ChatNamesService.clearLabel(3, 8);
    expect(recorded(), [
      'PUT $apiBasePath/chat/channels/3/label {"label":"Cook"}',
      'DELETE $apiBasePath/chat/channels/3/labels/8',
    ]);
  });
}
