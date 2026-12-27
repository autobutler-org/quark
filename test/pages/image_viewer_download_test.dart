import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/test_images.dart';

/// #3728: Download in the photo viewer says it downloaded, as the PDF and
/// generic viewers do (#3160).
void main() {
  final bytes = testPng64;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSharedHttpClient();
    sharedHttpClientFactory = () =>
        MockClient((_) async => http.Response('{}', 200));
  });

  tearDown(() {
    saveViewedFile = FilesService.saveFile;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  testWidgets('Download reports the saved photo', (tester) async {
    final saves = <(String, String?, String?)>[];
    saveViewedFile = (path, {serial, fileName, strip}) async {
      saves.add((path, serial, fileName));
      return (savedAt: '/home/me/$fileName', locationKept: false);
    };
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          serial: 'USB1',
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();

    expect(saves, [('Trip/beach.jpg', 'USB1', 'beach.jpg')]);
    expect(find.text('Downloaded beach.jpg'), findsOneWidget);
  });
}
