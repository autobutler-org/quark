import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4193: an HDR photo carries an HDR badge. Where the screen shows HDR, the
/// viewer fetches the original that holds the gain map and draws it in HDR,
/// and the badge switches it to SDR and back. Elsewhere the badge only marks
/// the photo, and the photo shows as it always has.
void main() {
  // 64x64 solid PNG: the viewer needs real bytes to decode.
  final preview = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );
  final original = Uint8List.fromList(preview);

  useFakeQuark();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  void fakeQuark({required bool hdr}) => answerWith((request) {
    if (request.url.path == '/api/v0/photos/metadata') {
      return http.Response(
        jsonEncode({
          'fileName': 'sunset.jpg',
          'fileSize': original.length,
          'mtime': 1700000000,
          'width': 64,
          'height': 64,
          'albums': <Object>[],
          'hdr': ?(hdr ? true : null),
        }),
        200,
      );
    }
    return http.Response('{}', 200);
  });

  /// Opens the viewer on [name] showing its preview, and returns how many
  /// times it fetched the original.
  Future<List<String>> open(
    WidgetTester tester, {
    String name = 'sunset.jpg',
    required bool screenShowsHdr,
  }) async {
    final fetched = <String>[];
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: preview,
          name: name,
          relPath: 'Trip/$name',
          loadOriginal: (relPath, {serial}) async {
            fetched.add(relPath);
            return original;
          },
          screenShowsHdr: () => screenShowsHdr,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return fetched;
  }

  bool drawnInHdr(WidgetTester tester) =>
      tester.widget<CurrentPhoto>(find.byType(CurrentPhoto)).showHdr;

  testWidgets('on an HDR screen it shows the original in HDR and toggles', (
    tester,
  ) async {
    fakeQuark(hdr: true);
    final fetched = await open(tester, screenShowsHdr: true);

    expect(fetched, ['Trip/sunset.jpg']);
    expect(drawnInHdr(tester), isTrue);
    expect(tester.widget<HdrBadge>(find.byType(HdrBadge)).on, isTrue);

    await tester.tap(find.byKey(const ValueKey('hdr_badge')));
    await tester.pumpAndSettle();
    expect(drawnInHdr(tester), isFalse);
    expect(tester.widget<HdrBadge>(find.byType(HdrBadge)).on, isFalse);

    await tester.tap(find.byKey(const ValueKey('hdr_badge')));
    await tester.pumpAndSettle();
    expect(drawnInHdr(tester), isTrue);
    // The original was already on screen.
    expect(fetched, hasLength(1));
  });

  testWidgets('on an SDR screen it only marks the photo', (tester) async {
    fakeQuark(hdr: true);
    final fetched = await open(tester, screenShowsHdr: false);

    expect(find.byType(HdrBadge), findsOneWidget);
    expect(find.byKey(const ValueKey('hdr_badge')), findsNothing);
    expect(drawnInHdr(tester), isFalse);
    expect(fetched, isEmpty);
  });

  testWidgets('a HEIC, shown from its JPEG preview, is not drawn in HDR', (
    tester,
  ) async {
    fakeQuark(hdr: true);
    final fetched = await open(
      tester,
      name: 'IMG_1.HEIC',
      screenShowsHdr: true,
    );

    expect(find.byKey(const ValueKey('hdr_badge')), findsNothing);
    expect(drawnInHdr(tester), isFalse);
    expect(fetched, isEmpty);
  });

  testWidgets('a photo without a gain map has no badge', (tester) async {
    fakeQuark(hdr: false);
    final fetched = await open(tester, screenShowsHdr: true);

    expect(find.byType(HdrBadge), findsNothing);
    expect(drawnInHdr(tester), isFalse);
    expect(fetched, isEmpty);
  });
}
