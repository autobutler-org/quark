import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/image_viewer/metadata_content.dart';

import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;
import '../../support/fake_map_tiles.dart';

/// #3364: the info panel showed a photo's location as "48.85660, 2.35220",
/// text that went nowhere when tapped.
void main() {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final launched = <String>[];

  setUp(() {
    useFakeMapTiles();
    launched.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'launch') {
            launched.add((call.arguments as Map)['url'] as String);
          }
          return true;
        });
  });
  tearDown(() {
    AppSettings.instance.clearApps();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpContent(
    WidgetTester tester,
    PhotoExif? exif, {
    int? fileSize,
    Size size = wideViewport,
    bool locationOverridden = false,
    List<AlbumRef> albums = const [],
    VoidCallback? onEditLocation,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(
              children: MetadataContent.sections(
                context: context,
                name: 'a.jpg',
                fileSize: fileSize,
                // A null exif stands for a photo with no metadata at all.
                metadata: exif == null
                    ? null
                    : PhotoMetadata(
                        fileName: 'a.jpg',
                        fileSize: 1024,
                        mtime: DateTime(2022, 9, 22),
                        width: 10,
                        height: 10,
                        exif: exif,
                        albums: albums,
                        locationOverridden: locationOverridden,
                      ),
                loading: false,
                onAlbumTap: (_) {},
                onEditLocation: onEditLocation,
              ),
            ),
          ),
        ),
      ),
    );
  }

  final openInMaps = find.byKey(const ValueKey('photo_info_open_in_maps'));

  testWidgets('a GPS position opens in maps', (tester) async {
    await pumpContent(
      tester,
      const PhotoExif(latitude: 48.8566, longitude: 2.3522),
    );
    expect(find.text('48.85660, 2.35220'), findsOneWidget);
    expect(find.text('Open in Maps'), findsOneWidget);

    await tester.tap(openInMaps);
    await tester.pumpAndSettle();

    final uri = Uri.parse(launched.single);
    expect(uri.host, 'www.google.com');
    expect(uri.queryParameters['query'], '48.8566,2.3522');
  });

  // #4334: the Location row named no place, only coordinates.
  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';

    testWidgets('a named place replaces the coordinates ($label)', (
      tester,
    ) async {
      await pumpContent(
        tester,
        const PhotoExif(
          latitude: 48.8566,
          longitude: 2.3522,
          place: 'Paris, France',
        ),
        size: size,
      );
      expect(find.text('Paris, France'), findsOneWidget);
      expect(find.text('48.85660, 2.35220'), findsNothing);
      expect(openInMaps, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a place with its state shows whole ($label)', (tester) async {
      const place = 'Portland, Oregon, United States of America';
      await pumpContent(
        tester,
        const PhotoExif(latitude: 45.5152, longitude: -122.6784, place: place),
        size: size,
      );
      expect(find.text(place), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no place falls back to coordinates and maps ($label)', (
      tester,
    ) async {
      await pumpContent(
        tester,
        const PhotoExif(latitude: 0.5, longitude: -140),
        size: size,
      );
      expect(find.text('0.50000, -140.00000'), findsOneWidget);
      expect(openInMaps, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a photo without a position has no maps link', (tester) async {
    await pumpContent(tester, const PhotoExif(make: 'Google'));
    expect(find.text('LOCATION'), findsNothing);
    expect(openInMaps, findsNothing);
  });

  // #4235: a photo without metadata opened Info on "No metadata available".
  testWidgets('a photo without metadata still shows its file', (tester) async {
    await pumpContent(tester, null, fileSize: 2048);
    expect(find.text('No metadata available'), findsNothing);
    expect(find.text('a.jpg'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
  });

  testWidgets('leaves out a size nobody knows', (tester) async {
    await pumpContent(tester, null);
    expect(find.text('a.jpg'), findsOneWidget);
    expect(find.textContaining('KB'), findsNothing);
  });

  // #3557: a small map of the position sits above it while the photo map is
  // on, and is gone, with no tile fetched, while it is off.
  testWidgets('the photo map preview follows the setting', (tester) async {
    final settings = AppSettings.instance;
    final was = settings.photoMapEnabled.value;
    addTearDown(() => settings.photoMapEnabled.value = was);
    final preview = find.byKey(const ValueKey('photo_map_preview'));

    settings.photoMapEnabled.value = true;
    await pumpContent(
      tester,
      const PhotoExif(latitude: 48.8566, longitude: 2.3522),
    );
    expect(preview, findsOneWidget);
    expect(openInMaps, findsOneWidget);

    settings.photoMapEnabled.value = false;
    await pumpContent(
      tester,
      const PhotoExif(latitude: 48.8566, longitude: 2.3522),
    );
    expect(preview, findsNothing);
    expect(openInMaps, findsOneWidget);
  });

  group('a location changed on the Quark (#4175)', () {
    final editLocation = find.byKey(const ValueKey('photo_info_edit_location'));

    testWidgets('one set by hand says so and can be edited', (tester) async {
      var edits = 0;
      await pumpContent(
        tester,
        const PhotoExif(latitude: 48.8566, longitude: 2.3522),
        locationOverridden: true,
        onEditLocation: () => edits++,
      );
      expect(find.text('Set by hand'), findsOneWidget);
      expect(find.text('Edit location'), findsOneWidget);

      await tester.tap(editLocation);
      expect(edits, 1);
    });

    testWidgets('a removed one reads as removed, with no maps link', (
      tester,
    ) async {
      await pumpContent(tester, const PhotoExif(), locationOverridden: true);
      expect(find.text('Location removed'), findsOneWidget);
      expect(openInMaps, findsNothing);
      expect(editLocation, findsNothing, reason: 'a reader cannot edit');
    });

    for (final (label, size) in [
      ('narrow', narrowViewport),
      ('wide', wideViewport),
    ]) {
      testWidgets('a photo with none can have one added ($label)', (
        tester,
      ) async {
        await pumpContent(
          tester,
          const PhotoExif(),
          size: size,
          onEditLocation: () {},
        );
        expect(find.text('No location'), findsOneWidget);
        expect(find.text('Add location'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a reader sees no section for a photo with none', (
      tester,
    ) async {
      await pumpContent(tester, const PhotoExif());
      expect(find.text('Location'), findsNothing);
    });
  });

  testWidgets(
    'map preview and Albums section follow photos grant live (#4119)',
    (tester) async {
      final settings = AppSettings.instance;
      final was = settings.photoMapEnabled.value;
      addTearDown(() => settings.photoMapEnabled.value = was);
      settings.photoMapEnabled.value = true;
      settings.setApps([AppId.files]);

      await pumpContent(
        tester,
        const PhotoExif(latitude: 48.8566, longitude: 2.3522),
        albums: const [AlbumRef(id: 1, name: 'Trips')],
      );

      final preview = find.byKey(const ValueKey('photo_map_preview'));
      expect(preview, findsNothing);
      expect(find.text('ALBUMS'), findsNothing);
      expect(find.text('Trips'), findsNothing);
      expect(openInMaps, findsOneWidget);

      settings.setApps([AppId.files, AppId.photos]);
      await tester.pump();
      expect(preview, findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Trips'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('ALBUMS'), findsOneWidget);
      expect(find.text('Trips'), findsOneWidget);
    },
  );
}
