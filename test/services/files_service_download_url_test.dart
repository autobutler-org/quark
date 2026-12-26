import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// #5277: the PDF engine fetches a download URL from a `blob:` worker, which
/// cannot resolve a relative one, so the URL is always a full address.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;
  final page = Uri.parse('http://127.0.0.1:8087/view/docs/report.pdf?a=b#top');

  setUpAll(() => mockSecureStorage(<String, String>{}));

  Future<void> useHost(String hostAddress) async {
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    await settings.addHost(HostEntry(name: 'Home', hostAddress: hostAddress));
  }

  test("the web build's host resolves against the page's origin", () async {
    await useHost('/');

    expect(
      FilesService.downloadUrl('docs/my report.pdf', serial: 'a1', page: page),
      Uri.parse(
        'http://127.0.0.1:8087$apiBasePath/files/download'
        '?filePath=docs%2Fmy+report.pdf&serial=a1',
      ),
    );
  });

  test('a host with its own address ignores the page', () async {
    await useHost('https://quark.local');

    expect(
      FilesService.downloadUrl('docs/report.pdf', page: page),
      Uri.parse(
        'https://quark.local$apiBasePath/files/download?filePath=docs%2Freport.pdf',
      ),
    );
  });
}
