import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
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

  void fakeQuark({required bool hdr, Map<String, bool>? hdrByPath}) =>
      answerWith((request) {
        if (request.url.path == '$apiBasePath/photos/metadata') {
          final relPath = request.url.queryParameters['relPath'] ?? '';
          final isHdr = hdrByPath != null ? (hdrByPath[relPath] ?? hdr) : hdr;
          final fileName = relPath.isEmpty
              ? 'sunset.jpg'
              : relPath.split('/').last;
          return http.Response(
            jsonEncode({
              'fileName': fileName,
              'fileSize': original.length,
              'mtime': 1700000000,
              'width': 64,
              'height': 64,
              'albums': <Object>[],
              'hdr': ?(isHdr ? true : null),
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

  testWidgets(
    'a HEIC on iOS fetches the original HEIC without replacing preview bytes',
    (tester) async {
      fakeQuark(hdr: true);
      final heicOriginal = Uint8List.fromList([
        0,
        0,
        0,
        24,
        102,
        116,
        121,
        112,
      ]);
      final fetchedOriginal = <String>[];
      final fetchedHdrOriginal = <String>[];

      setViewport(tester, const Size(390, 844));
      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            bytes: preview,
            name: 'IMG_1.HEIC',
            relPath: 'Trip/IMG_1.HEIC',
            loadOriginal: (relPath, {serial}) async {
              fetchedOriginal.add(relPath);
              return original;
            },
            loadHdrOriginal: (relPath, {serial}) async {
              fetchedHdrOriginal.add(relPath);
              return heicOriginal;
            },
            screenShowsHdr: () => true,
            refreshScreenShowsHdr: () async => true,
            supportsHdrHeic: () => true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final photo = tester.widget<CurrentPhoto>(find.byType(CurrentPhoto));
      expect(fetchedOriginal, isEmpty);
      expect(fetchedHdrOriginal, ['Trip/IMG_1.HEIC']);
      expect(photo.bytes, same(preview));
      expect(photo.hdrBytes, same(heicOriginal));
      expect(photo.showHdr, isTrue);
      expect(tester.widget<HdrBadge>(find.byType(HdrBadge)).on, isTrue);

      await tester.tap(find.byKey(const ValueKey('hdr_badge')));
      await tester.pumpAndSettle();
      expect(drawnInHdr(tester), isFalse);
      expect(tester.widget<HdrBadge>(find.byType(HdrBadge)).on, isFalse);

      await tester.tap(find.byKey(const ValueKey('hdr_badge')));
      await tester.pumpAndSettle();
      expect(drawnInHdr(tester), isTrue);
      expect(fetchedHdrOriginal, hasLength(1));
    },
  );

  testWidgets(
    'paging clears HEIC HDR original bytes and fetches the next one',
    (tester) async {
      fakeQuark(
        hdr: true,
        hdrByPath: {'Trip/IMG_1.HEIC': true, 'Trip/IMG_2.HEIC': true},
      );
      final heic1 = Uint8List.fromList([1, 2, 3, 4]);
      final heic2 = Uint8List.fromList([5, 6, 7, 8]);
      final fetchedHdrOriginal = <String>[];

      setViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            bytes: preview,
            name: 'IMG_1.HEIC',
            relPath: 'Trip/IMG_1.HEIC',
            imageCount: 2,
            onLoadImage: (index) async => (
              preview,
              index == 0 ? 'IMG_1.HEIC' : 'IMG_2.HEIC',
              index == 0 ? 'Trip/IMG_1.HEIC' : 'Trip/IMG_2.HEIC',
              null,
            ),
            loadHdrOriginal: (relPath, {serial}) async {
              fetchedHdrOriginal.add(relPath);
              return relPath == 'Trip/IMG_1.HEIC' ? heic1 : heic2;
            },
            screenShowsHdr: () => true,
            refreshScreenShowsHdr: () async => true,
            supportsHdrHeic: () => true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(fetchedHdrOriginal, ['Trip/IMG_1.HEIC']);
      expect(
        tester.widget<CurrentPhoto>(find.byType(CurrentPhoto)).hdrBytes,
        same(heic1),
      );

      await tester.tap(find.byTooltip('Next (→)'));
      await tester.pumpAndSettle();

      expect(fetchedHdrOriginal, ['Trip/IMG_1.HEIC', 'Trip/IMG_2.HEIC']);
      final nextPhoto = tester.widget<CurrentPhoto>(find.byType(CurrentPhoto));
      expect(nextPhoto.bytes, same(preview));
      expect(nextPhoto.hdrBytes, same(heic2));
      expect(nextPhoto.showHdr, isTrue);
    },
  );

  testWidgets(
    'async refreshScreenShowsHdr enables HDR and loads the original after open',
    (tester) async {
      fakeQuark(hdr: true);
      var hdrCapable = false;
      final capability = Completer<bool>();
      final fetched = <String>[];

      setViewport(tester, const Size(390, 844));
      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            bytes: preview,
            name: 'sunset.jpg',
            relPath: 'Trip/sunset.jpg',
            loadOriginal: (relPath, {serial}) async {
              fetched.add(relPath);
              return original;
            },
            screenShowsHdr: () => hdrCapable,
            refreshScreenShowsHdr: () async {
              final result = await capability.future;
              hdrCapable = result;
              return result;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hdr_badge')), findsNothing);
      expect(drawnInHdr(tester), isFalse);
      expect(fetched, isEmpty);

      capability.complete(true);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('hdr_badge')), findsOneWidget);
      expect(fetched, ['Trip/sunset.jpg']);
      expect(drawnInHdr(tester), isTrue);
    },
  );
}
