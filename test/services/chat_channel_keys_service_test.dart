import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/chat_channel_keys_service.dart';

import '../support/fake_quark_http.dart';

/// The channel key wire shapes (#5244).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('rejectGrant says it read the X-Wing grant format', () async {
    answer(200, {'version': 3});

    await ChatChannelKeysService.rejectGrant(4, 3);

    expect(requests.single.method, 'DELETE');
    expect(
      requests.single.url.path,
      '$apiBasePath/chat/channels/4/keys/grants/3',
    );
    // The Quark refuses a reject without it, so an app from before #5244
    // can't delete grants its account's updated devices can open.
    expect(requests.single.url.queryParameters, {'format': '2'});
  });
}
