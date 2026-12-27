// cspell:words MVIMG
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photo_adjust_page.dart';
import 'package:quark/pages/photo_geometry_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/gyroscope_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark/widgets/image_viewer/key_photo_layer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

class _FakeGyroscope implements GyroscopeSource {
  _FakeGyroscope({required this.available});

  final bool available;
  final StreamController<Offset> controller =
      StreamController<Offset>.broadcast();
  int listenCalls = 0;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Stream<Offset> lookDeltas() {
    listenCalls++;
    return controller.stream;
  }

  void dispose() => controller.close();
}

void main() {
  final bytes = testPng64;

  useFakeQuark();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // #4520: More options offers Export clip… exactly when the Quark can export
  // one: a clip beside the photo, or a video embedded in it that is still in
  // the file.
  group('export clip', () {
    Future<void> openMenu(
      WidgetTester tester,
      Map<String, Object> moving,
    ) async {
      answerWith((request) {
        if (request.url.path == '$apiBasePath/photos/metadata') {
          return http.Response(
            jsonEncode({
              'fileName': 'MVIMG_1.png',
              'fileSize': bytes.length,
              'mtime': 1700000000,
              'width': 64,
              'height': 64,
              'albums': <Object>[],
              ...moving,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'MVIMG_1.png',
          relPath: 'Trip/MVIMG_1.png',
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        settle: true,
      );
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
    }

    final cases = <String, (Map<String, Object>, bool)>{
      'a plain photo': (const {}, false),
      'a clip beside the photo': (
        const {'livePhotoVideoPath': 'Trip/MVIMG_1.mov'},
        true,
      ),
      'a motion photo': (
        const {
          'motionVideo': {
            'size': 900,
            'durationMs': 1500,
            'videoCodec': 'h264',
          },
        },
        true,
      ),
      'a motion photo the Quark cannot play': (
        const {
          'motionVideo': {'size': 900, 'reason': 'unsupported_format'},
        },
        true,
      ),
      'a motion photo whose video was stripped': (
        const {
          'motionVideo': {'size': 0, 'reason': 'missing'},
        },
        false,
      ),
    };
    for (final MapEntry(key: name, value: (moving, offered)) in cases.entries) {
      testWidgets(
        '$name ${offered ? 'offers' : 'does not offer'} Export clip',
        (tester) async {
          await openMenu(tester, moving);

          expect(find.text('Download'), findsOneWidget);
          expect(
            find.text('Export clip…'),
            offered ? findsOneWidget : findsNothing,
          );
        },
      );
    }
  });

  // #4206: the viewer's Edit opens the perspective and lens editor as a tab, and
  // a save over the photo shows the edited photo in its place.
  group('geometry', () {
    setUp(() {
      ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
      answerWith((request) {
        switch (request.url.path) {
          case '$apiBasePath/photos/metadata':
            return http.Response(
              jsonEncode({
                'fileName': 'beach.png',
                'fileSize': bytes.length,
                'mtime': 1700000000,
                'width': 64,
                'height': 64,
                'albums': <Object>[],
              }),
              200,
            );
          case '$apiBasePath/photos/edit/geometry':
            return http.Response(
              jsonEncode({'relPath': 'Trip/beach.png'}),
              200,
            );
        }
        return http.Response.bytes(bytes, 200);
      });
    });

    testWidgets('the Straighten tab edits and saves over the photo', (
      tester,
    ) async {
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.png',
          relPath: 'Trip/beach.png',
          serial: 'USB1',
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        settle: true,
      );
      await tester.tap(find.byKey(const ValueKey('photo_viewer_action_edit')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(PhotoAdjustPage), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('photo_edit_tab_straighten')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(PhotoGeometryPage), findsOneWidget);

      await tester.drag(
        find.byKey(const ValueKey('photo_geometry_vertical')),
        const Offset(60, 0),
      );
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final previews = requests.where(
          (r) => r.url.path == '$apiBasePath/photos/edit/geometry/preview',
        );
        if (previews.length >= 2 &&
            find
                .byKey(const ValueKey('photo_geometry_canvas_updating'))
                .evaluate()
                .isEmpty) {
          break;
        }
      }
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }

      final save = requests.singleWhere(
        (r) => r.url.path == '$apiBasePath/photos/edit/geometry',
      );
      final body = jsonDecode(save.body) as Map<String, dynamic>;
      expect(body['relPath'], 'Trip/beach.png');
      expect(body['serial'], 'USB1');
      expect(body['mode'], 'replace');
      expect((body['geometry'] as Map)['vertical'], greaterThan(0));
      expect(find.byType(PhotoGeometryPage), findsNothing);
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets(
      'the Straighten tab applies matched lensProfile automatically',
      (tester) async {
        final profileJson = <String, Object?>{
          'name': 'Canon EF 16-35mm f/2.8L USM',
          'distortion': {
            'model': 'ptlens',
            'a': 0.016,
            'b': -0.032,
            'c': -0.028,
            'scale': 1.8027756377319946,
          },
        };
        answerWith((request) {
          switch (request.url.path) {
            case '$apiBasePath/photos/metadata':
              return http.Response(
                jsonEncode({
                  'fileName': 'beach.png',
                  'fileSize': bytes.length,
                  'mtime': 1700000000,
                  'width': 64,
                  'height': 64,
                  'albums': <Object>[],
                  'lensProfile': profileJson,
                }),
                200,
              );
            case '$apiBasePath/photos/edit/geometry':
              return http.Response(
                jsonEncode({'relPath': 'Trip/beach.png'}),
                200,
              );
          }
          return http.Response.bytes(bytes, 200);
        });

        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'beach.png',
            relPath: 'Trip/beach.png',
            serial: 'USB1',
          ),
          size: const Size(390, 844),
          brightness: Brightness.light,
          settle: true,
        );
        await tester.tap(
          find.byKey(const ValueKey('photo_viewer_action_edit')),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(
          find.byKey(const ValueKey('photo_edit_tab_straighten')),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 200));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          final previews = requests.where(
            (r) => r.url.path == '$apiBasePath/photos/edit/geometry/preview',
          );
          if (previews.isNotEmpty &&
              find
                  .byKey(const ValueKey('photo_geometry_canvas_updating'))
                  .evaluate()
                  .isEmpty) {
            break;
          }
        }
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('photo_geometry_tool_lens')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('photo_geometry_auto_lens')),
          findsOneWidget,
        );
        expect(find.text('Canon EF 16-35mm f/2.8L USM'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }

        final save = requests.singleWhere(
          (r) => r.url.path == '$apiBasePath/photos/edit/geometry',
        );
        final body = jsonDecode(save.body) as Map<String, dynamic>;
        expect((body['geometry'] as Map)['lensProfile'], profileJson);
      },
    );
  });

  // #4193: an HDR photo carries an HDR badge. Where the screen shows HDR, the
  // viewer fetches the original that holds the gain map and draws it in HDR,
  // and the badge switches it to SDR and back.
  group('hdr', () {
    final preview = Uint8List.fromList(testPng64);
    final original = Uint8List.fromList(preview);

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

    Future<List<String>> open(
      WidgetTester tester, {
      String name = 'sunset.jpg',
      required bool screenShowsHdr,
    }) async {
      final fetched = <String>[];
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: preview,
          name: name,
          relPath: 'Trip/$name',
          loadOriginal: (relPath, {serial}) async {
            fetched.add(relPath);
            return original;
          },
          screenShowsHdr: () => screenShowsHdr,
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        settle: true,
      );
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

        await pumpApp(
          tester,
          ImageViewerPage(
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
          size: const Size(390, 844),
          brightness: Brightness.light,
          settle: true,
        );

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

        await pumpApp(
          tester,
          ImageViewerPage(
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
          size: const Size(1280, 800),
          brightness: Brightness.light,
          settle: true,
        );

        expect(fetchedHdrOriginal, ['Trip/IMG_1.HEIC']);
        expect(
          tester.widget<CurrentPhoto>(find.byType(CurrentPhoto)).hdrBytes,
          same(heic1),
        );

        await tester.tap(find.byTooltip('Next (→)'));
        await tester.pumpAndSettle();

        expect(fetchedHdrOriginal, ['Trip/IMG_1.HEIC', 'Trip/IMG_2.HEIC']);
        final nextPhoto = tester.widget<CurrentPhoto>(
          find.byType(CurrentPhoto),
        );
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

        await pumpApp(
          tester,
          ImageViewerPage(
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
          size: const Size(390, 844),
          brightness: Brightness.light,
          settle: true,
        );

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
  });

  // #4159: a Live Photo's key photo shows over its still, and More options
  // offers Choose key photo for a Live Photo and nothing else.
  group('key photo', () {
    Future<void> open(WidgetTester tester, Map<String, Object> extra) async {
      answerWith((request) {
        if (request.url.path == '$apiBasePath/photos/metadata') {
          return http.Response(
            jsonEncode({
              'fileName': 'MVIMG_1.png',
              'fileSize': bytes.length,
              'mtime': 1700000000,
              'width': 64,
              'height': 64,
              'albums': <Object>[],
              ...extra,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'MVIMG_1.png',
          relPath: 'Trip/MVIMG_1.png',
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        settle: true,
      );
    }

    const live = {'livePhotoVideoPath': 'Trip/MVIMG_1.mov'};

    testWidgets('a chosen key photo is drawn from the preview it names', (
      tester,
    ) async {
      await open(tester, {
        ...live,
        'keyFrame': {
          'offsetMs': 1200,
          'shared': true,
          'mine': false,
          'version': 'ab12',
          'needsImage': false,
        },
      });

      final layer = tester.widget<KeyPhotoLayer>(find.byType(KeyPhotoLayer));
      expect(layer.image, isNotNull);
      expect(layer.image.toString(), contains('v=1700000000.0.kab12'));
      expect(layer.image.toString(), contains('size=preview'));
    });

    testWidgets('a Live Photo with no key photo shows its still', (
      tester,
    ) async {
      await open(tester, live);

      final layer = tester.widget<KeyPhotoLayer>(find.byType(KeyPhotoLayer));
      expect(layer.image, isNull);
    });

    testWidgets('only a Live Photo offers Choose key photo', (tester) async {
      await open(tester, live);
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Choose key photo'), findsOneWidget);
    });

    testWidgets('a plain photo does not offer Choose key photo', (
      tester,
    ) async {
      await open(tester, const {});
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Choose key photo'), findsNothing);
    });
  });

  // #4192: a panorama opens to pan along, a 360 photo opens as a sphere to look
  // around in, View flat shows either as its plain image, and an ordinary
  // photo opens as it always has.
  group('panorama', () {
    setUp(() {
      ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
    });

    void fakeQuark(Map<String, Object>? projection) {
      answerWith((request) {
        if (request.url.path == '$apiBasePath/photos/metadata') {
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

    Future<void> open(
      WidgetTester tester, {
      GyroscopeSource? gyroscope,
      bool reduceMotion = false,
      Uint8List? photoBytes,
      int imageCount = 1,
      Future<(Uint8List?, String, String?, String?)> Function(int)? onLoadImage,
    }) async {
      await pumpApp(
        tester,
        MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            disableAnimations: reduceMotion,
          ),
          child: ImageViewerPage(
            bytes: photoBytes ?? bytes,
            name: 'view.png',
            relPath: 'Trip/view.png',
            imageCount: imageCount,
            onLoadImage: onLoadImage,
            gyroscope: gyroscope,
          ),
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
      );
      // Not pumpAndSettle: a sphere spins its loader until the photo decodes,
      // which a fake-async test never lets it do.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapToggle(WidgetTester tester) =>
        tapKey(tester, 'panorama_badge_view_flat');

    Future<void> tapMotion(WidgetTester tester) =>
        tapKey(tester, 'panorama_badge_motion_look');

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

    testWidgets('hides motion look control when gyroscope is unavailable', (
      tester,
    ) async {
      final gyro = _FakeGyroscope(available: false);
      addTearDown(gyro.dispose);
      fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
      await open(tester, gyroscope: gyro);

      expect(find.byType(SphereView), findsOneWidget);
      expect(
        find.byKey(const ValueKey('panorama_badge_motion_look')),
        findsNothing,
      );
      expect(gyro.listenCalls, 0);
    });

    testWidgets(
      '360 photo motion look is off by default, drives view when enabled, adds with drag, and resets on View flat',
      (tester) async {
        final gyro = _FakeGyroscope(available: true);
        addTearDown(gyro.dispose);
        fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
        await open(tester, gyroscope: gyro);

        final motionToggle = find.byKey(
          const ValueKey('panorama_badge_motion_look'),
        );
        expect(motionToggle, findsOneWidget);
        expect(gyro.controller.hasListener, isFalse);

        // Emitting while off does not move the camera.
        gyro.controller.add(const Offset(0.5, 0.2));
        await tester.pump();
        final camera = tester.state<SphereViewState>(find.byType(SphereView));
        expect(camera.yaw, 0);

        // Toggling on subscribes and drives the sphere.
        await tapMotion(tester);
        expect(gyro.controller.hasListener, isTrue);
        gyro.controller.add(const Offset(0.4, 0.2));
        await tester.pump();
        expect(camera.yaw, closeTo(0.4, 1e-6));
        expect(camera.pitch, closeTo(0.2, 1e-6));

        // Dragging adds on top of phone motion.
        await tester.drag(find.byType(SphereView), const Offset(-100, 0));
        await tester.pump(const Duration(milliseconds: 100));
        final afterDrag = camera.yaw;
        expect(afterDrag, greaterThan(0.4));

        gyro.controller.add(const Offset(0.15, 0));
        await tester.pump();
        expect(camera.yaw, closeTo(afterDrag + 0.15, 0.05));

        // View flat hides the control and stops listening.
        await tapToggle(tester);
        expect(motionToggle, findsNothing);
        expect(gyro.controller.hasListener, isFalse);

        // Returning to Look around keeps motion look off until re-enabled.
        await tapToggle(tester);
        expect(motionToggle, findsOneWidget);
        expect(gyro.controller.hasListener, isFalse);
      },
    );

    testWidgets(
      'under reduced motion, motion look stays off by default but can be turned on',
      (tester) async {
        final gyro = _FakeGyroscope(available: true);
        addTearDown(gyro.dispose);
        fakeQuark({'kind': 'sphere', 'coverTop': 0, 'coverBottom': 1});
        await open(tester, gyroscope: gyro, reduceMotion: true);

        expect(
          find.byKey(const ValueKey('panorama_badge_motion_look')),
          findsOneWidget,
        );
        expect(gyro.controller.hasListener, isFalse);

        await tapMotion(tester);
        expect(gyro.controller.hasListener, isTrue);
        gyro.controller.add(const Offset(0.3, 0));
        await tester.pump();
        expect(
          tester.state<SphereViewState>(find.byType(SphereView)).yaw,
          closeTo(0.3, 1e-6),
        );
      },
    );

    testWidgets(
      'panorama motion look pans the strip and resets on navigation',
      (tester) async {
        final wideBytes = await tester.runAsync(() async {
          final image = await createTestImage(width: 600, height: 100);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          return data!.buffer.asUint8List();
        });
        final gyro = _FakeGyroscope(available: true);
        addTearDown(gyro.dispose);
        fakeQuark({'kind': 'panorama', 'coverTop': 0, 'coverBottom': 1});

        await open(
          tester,
          gyroscope: gyro,
          photoBytes: wideBytes,
          imageCount: 2,
          onLoadImage: (index) async =>
              (wideBytes, 'view_$index.png', 'Trip/view_$index.png', null),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        await tester.pump();

        expect(find.byType(PanoramaView), findsOneWidget);
        expect(gyro.controller.hasListener, isFalse);

        await tapMotion(tester);
        expect(gyro.controller.hasListener, isTrue);

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('panorama_view')),
            matching: find.byType(Scrollable),
          ),
        );
        final before = scrollable.position.pixels;
        gyro.controller.add(const Offset(0.4, 0));
        await tester.pump();
        expect(scrollable.position.pixels, greaterThan(before));

        // Navigating to another photo turns motion look off and unsubscribes.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(gyro.controller.hasListener, isFalse);
      },
    );
  });
}
