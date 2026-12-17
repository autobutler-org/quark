import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/image_viewer/hdr_photo_layer_io.dart';

/// #4502 / #4503: on iOS 17+ and Android 14+, `HdrPhotoLayer` queries native
/// display capability over `org.autobutler.quark/hdr_photo` and embeds a
/// non-interactive native image view (`UiKitView` on iOS, hybrid-composition
/// `AndroidViewSurface` plus HDR window mode on Android).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    resetHdrCapabilityCache();
    messenger.setMockMethodCallHandler(hdrPhotoChannel, null);
  });

  test(
    'refreshScreenShowsHdr queries iOS channel and caches the answer',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final calls = <String>[];
      var response = true;
      messenger.setMockMethodCallHandler(hdrPhotoChannel, (call) async {
        calls.add(call.method);
        return response;
      });

      expect(screenShowsHdr(), isFalse);
      expect(await refreshScreenShowsHdr(), isTrue);
      expect(screenShowsHdr(), isTrue);
      expect(calls, ['screenShowsHdr']);

      response = false;
      expect(await refreshScreenShowsHdr(), isFalse);
      expect(screenShowsHdr(), isFalse);
      expect(calls, ['screenShowsHdr', 'screenShowsHdr']);
    },
  );

  test(
    'refreshScreenShowsHdr falls back to false when plugin is missing or throws',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      // No mock handler registered -> MissingPluginException.
      expect(await refreshScreenShowsHdr(), isFalse);
      expect(screenShowsHdr(), isFalse);

      messenger.setMockMethodCallHandler(hdrPhotoChannel, (call) async {
        throw PlatformException(code: 'unavailable');
      });
      expect(await refreshScreenShowsHdr(), isFalse);
      expect(screenShowsHdr(), isFalse);
    },
  );

  test(
    'desktop platforms skip channel and report no HEIC HDR support',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      var called = false;
      messenger.setMockMethodCallHandler(hdrPhotoChannel, (call) async {
        called = true;
        return true;
      });

      expect(await refreshScreenShowsHdr(), isFalse);
      expect(screenShowsHdr(), isFalse);
      expect(supportsHdrHeic(), isFalse);
      expect(called, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(supportsHdrHeic(), isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(supportsHdrHeic(), isFalse);
    },
  );

  test(
    'refreshScreenShowsHdr queries Android channel and caches the answer',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <String>[];
      var response = true;
      messenger.setMockMethodCallHandler(hdrPhotoChannel, (call) async {
        calls.add(call.method);
        return response;
      });

      expect(screenShowsHdr(), isFalse);
      expect(await refreshScreenShowsHdr(), isTrue);
      expect(screenShowsHdr(), isTrue);
      expect(calls, ['screenShowsHdr']);

      response = false;
      expect(await refreshScreenShowsHdr(), isFalse);
      expect(screenShowsHdr(), isFalse);
      expect(calls, ['screenShowsHdr', 'screenShowsHdr']);
    },
  );

  testWidgets(
    'builds a transparent UiKitView with photo bytes on iOS',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 200,
            height: 200,
            child: HdrPhotoLayer(bytes: bytes),
          ),
        ),
      );

      final view = tester.widget<UiKitView>(find.byType(UiKitView));
      expect(view.key, ObjectKey(bytes));
      expect(view.viewType, hdrPhotoViewType);
      expect(view.hitTestBehavior, PlatformViewHitTestBehavior.transparent);
      expect(view.creationParams, {'bytes': bytes});
      expect(view.creationParamsCodec, isA<StandardMessageCodec>());
      expect(view.gestureRecognizers, isEmpty);
    },
  );

  testWidgets(
    'uses hybrid composition and toggles window HDR mode on Android',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final hdrModeCalls = <bool>[];
      final platformViewCreates = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(hdrPhotoChannel, (call) async {
        if (call.method == 'setHdrMode') {
          final args = call.arguments as Map<Object?, Object?>;
          hdrModeCalls.add(args['enabled'] as bool);
        }
        return null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          platformViewCreates.add(
            Map<Object?, Object?>.from(call.arguments as Map<Object?, Object?>),
          );
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );

      final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1]);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 200,
            height: 200,
            child: HdrPhotoLayer(bytes: bytes),
          ),
        ),
      );
      await tester.pump();

      final link = tester.widget<PlatformViewLink>(
        find.byType(PlatformViewLink),
      );
      expect(link.key, ObjectKey(bytes));
      expect(link.viewType, hdrPhotoViewType);

      final surface = tester.widget<AndroidViewSurface>(
        find.byType(AndroidViewSurface),
      );
      expect(surface.hitTestBehavior, PlatformViewHitTestBehavior.transparent);
      expect(surface.gestureRecognizers, isEmpty);
      expect(hdrModeCalls, [true]);
      expect(platformViewCreates, hasLength(1));
      expect(platformViewCreates.single['viewType'], hdrPhotoViewType);
      expect(platformViewCreates.single['hybrid'], isTrue);

      // Toggling HDR off unmounts the layer and restores window color mode.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );
      await tester.pump();
      expect(hdrModeCalls, [true, false]);

      // Toggling HDR back on re-enables window HDR mode.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 200,
            height: 200,
            child: HdrPhotoLayer(bytes: bytes),
          ),
        ),
      );
      await tester.pump();
      expect(hdrModeCalls, [true, false, true]);
    },
  );

  testWidgets(
    'renders empty on non-mobile IO platforms',
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    (tester) async {
      final bytes = Uint8List.fromList([1, 2, 3]);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: HdrPhotoLayer(bytes: bytes),
        ),
      );

      expect(find.byType(UiKitView), findsNothing);
      expect(find.byType(PlatformViewLink), findsNothing);
      expect(find.byType(SizedBox), findsOneWidget);
    },
  );
}
