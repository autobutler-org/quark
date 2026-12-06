import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4192: a panorama opens to pan along, a 360 photo opens as a sphere to look
/// around in, View flat shows either as its plain image, and an ordinary
/// photo opens as it always has.
void main() {
  // 64x64 solid PNG: the viewer needs real bytes to decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  useFakeQuark();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
  });

  /// A Quark describing the photo with [projection], or as flat without one.
  void fakeQuark(Map<String, Object>? projection) {
    answerWith((request) {
      if (request.url.path == '/api/v0/photos/metadata') {
        return http.Response(
          jsonEncode({
            'fileName': 'view.png',
            'fileSize': bytes.length,
            'mtime': 1700000000,
            'width': 64,
            'height': 64,
            'albums': <Object>[],
            'projection': ?projection,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });
  }

  Future<void> open(WidgetTester tester) async {
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'view.png',
          relPath: 'Trip/view.png',
        ),
      ),
    );
    // Not pumpAndSettle: a sphere spins its loader until the photo decodes,
    // which a fake-async test never lets it do.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tapToggle(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('panorama_badge_view_flat')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a 360 photo opens as a sphere, and View flat shows it plain', (
    tester,
  ) async {
    fakeQuark({'kind': 'sphere', 'coverTop': 0.1, 'coverBottom': 0.9});
    await open(tester);

    final sphere = tester.widget<SphereView>(find.byType(SphereView));
    expect(sphere.coverTop, 0.1);
    expect(sphere.coverBottom, 0.9);
    expect(find.byType(CurrentPhoto), findsNothing);
    expect(find.text('360°'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(SphereView), findsNothing);
    expect(find.byType(CurrentPhoto), findsOneWidget);
    expect(find.text('Look around'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(SphereView), findsOneWidget);
    expect(find.text('View flat'), findsOneWidget);
  });

  testWidgets('a panorama opens to pan along, and View flat shows it plain', (
    tester,
  ) async {
    fakeQuark({'kind': 'panorama', 'coverTop': 0, 'coverBottom': 1});
    await open(tester);

    expect(find.byType(PanoramaView), findsOneWidget);
    expect(find.text('PANO'), findsOneWidget);

    await tapToggle(tester);
    expect(find.byType(PanoramaView), findsNothing);
    expect(find.byType(CurrentPhoto), findsOneWidget);
  });

  testWidgets('an ordinary photo opens as before, with no badge', (
    tester,
  ) async {
    fakeQuark(null);
    await open(tester);

    expect(find.byType(CurrentPhoto), findsOneWidget);
    expect(find.byType(PanoramaBadge), findsNothing);
    expect(find.byType(PanoramaView), findsNothing);
    expect(find.byType(SphereView), findsNothing);
  });
}
