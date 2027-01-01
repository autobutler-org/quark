import 'package:flutter/gestures.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photo_edit_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/widgets/image_viewer/metadata_drawer.dart';
import 'package:quark/widgets/image_viewer/metadata_sidebar.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #1709: the app bar carried a close button plus eight more icons, so on a
/// phone the close X sat on top of the prev chevron. Narrow layouts now fold
/// the secondary actions into the more menu, and since #4235 put favorite and
/// info in a row under a full-screen photo.
void main() {
  // 64x64 solid PNG — the viewer needs real bytes to decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  const phoneSize = Size(390, 844);
  const desktopSize = Size(1400, 900);

  useFakeQuark();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// Pumps the viewer on photo 1 of 3. `relPath` stays null so no metadata
  /// fetch is attempted.
  Future<void> pumpViewer(WidgetTester tester, Size size) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'first.jpg',
          initialIndex: 0,
          imageCount: 3,
          onLoadImage: (index) async => (bytes, 'photo$index.jpg', null, null),
        ),
      ),
    );
    await tester.pump();
  }

  // #4235: a phone shows the photo full screen, with its name in the bar and
  // its actions in a row under it.
  testWidgets('a phone bar keeps only close, the title and more', (
    tester,
  ) async {
    await pumpViewer(tester, phoneSize);

    expect(find.byIcon(QuarkIcons.close), findsOneWidget);
    expect(find.byIcon(QuarkIcons.more_vert), findsOneWidget);
    expect(find.text('first.jpg'), findsOneWidget);
    expect(find.text('1 of 3'), findsOneWidget);

    // A swipe turns the page, so the chevrons are gone.
    expect(find.byIcon(QuarkIcons.chevron_left), findsNothing);
    expect(find.byIcon(QuarkIcons.chevron_right), findsNothing);
    expect(find.byIcon(QuarkIcons.rotate_90_degrees_cw_outlined), findsNothing);
    expect(find.byIcon(QuarkIcons.keyboard_outlined), findsNothing);
    expect(find.byType(IconButton), findsNWidgets(2));

    // relPath is null, so the row under the photo offers Info alone.
    expect(find.byKey(const ValueKey('photo_viewer_action_info')), findsOne);
    expect(
      find.byKey(const ValueKey('photo_viewer_action_share')),
      findsNothing,
    );
  });

  testWidgets('the phone more menu carries rotate', (tester) async {
    await pumpViewer(tester, phoneSize);

    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();

    expect(find.text('Rotate 90° CW'), findsOneWidget);
    // Favorite lives in the row under the photo.
    expect(find.text('Favorite'), findsNothing);
    // relPath is null, so the server-side actions stay out.
    expect(find.text('Download'), findsNothing);
    expect(find.text('Delete photo'), findsNothing);
  });

  // #5836: a photo in a chat message has no path on the Quark to download.
  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('a chat photo saves from full screen at ${size.width}', (
      tester,
    ) async {
      final saved = <String>[];
      setViewport(tester, size);
      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            bytes: bytes,
            name: 'beach.jpg',
            onSaveToDevice: () => saved.add('device'),
            onSaveToFiles: () => saved.add('files'),
          ),
        ),
      );
      await tester.pump();

      for (final label in ['Save to device', 'Save to my files']) {
        if (size.width < 600) {
          expect(find.byTooltip(label), findsNothing);
          await tester.tap(find.byKey(const ValueKey('image_viewer_more')));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label));
        } else {
          await tester.tap(find.byTooltip(label));
        }
        await tester.pumpAndSettle();
      }

      expect(saved, ['device', 'files']);
      expect(tester.takeException(), isNull);
    });
  }

  group('at a narrow viewport (#4235)', () {
    const narrowViewport = Size(360, 640);

    testWidgets('the photo opens tall, with no sheet until Info', (
      tester,
    ) async {
      await pumpViewer(tester, narrowViewport);
      await tester.pumpAndSettle();

      // The space the photo is fitted into; the test image never decodes.
      expect(
        tester.getSize(find.byKey(const ValueKey('image_viewer_photo'))).height,
        greaterThan(280),
      );
      expect(find.byType(MetadataDrawer), findsNothing);
      expect(find.byType(DraggableScrollableSheet), findsNothing);

      await tester.tap(find.byKey(const ValueKey('photo_viewer_action_info')));
      await tester.pumpAndSettle();

      expect(find.byType(MetadataDrawer), findsOneWidget);
      // No metadata, so the sheet says what the viewer knows.
      expect(find.text('No metadata available'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MetadataDrawer),
          matching: find.text('first.jpg'),
        ),
        findsOneWidget,
      );

      // Info again, or a tap on the photo, closes it.
      await tester.tap(find.byKey(const ValueKey('photo_viewer_action_info')));
      await tester.pumpAndSettle();
      expect(find.byType(MetadataDrawer), findsNothing);
    });

    testWidgets('i toggles the sheet', (tester) async {
      await pumpViewer(tester, narrowViewport);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.pumpAndSettle();
      expect(find.byType(MetadataDrawer), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.pumpAndSettle();
      expect(find.byType(MetadataDrawer), findsNothing);
    });

    testWidgets('the sheet starts closed even when the sidebar was open', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'photo_viewer_sidebar_open': true,
      });
      await pumpViewer(tester, narrowViewport);
      await tester.pumpAndSettle();

      expect(find.byType(MetadataDrawer), findsNothing);
    });
  });

  testWidgets('a wide bar still shows every action inline', (tester) async {
    await pumpViewer(tester, desktopSize);

    expect(find.byIcon(QuarkIcons.close), findsOneWidget);
    expect(find.byIcon(QuarkIcons.chevron_left), findsOneWidget);
    expect(find.byIcon(QuarkIcons.chevron_right), findsOneWidget);
    expect(find.byIcon(QuarkIcons.star_border), findsOneWidget);
    expect(
      find.byIcon(QuarkIcons.rotate_90_degrees_cw_outlined),
      findsOneWidget,
    );
    expect(find.byIcon(QuarkIcons.info), findsOneWidget);
    expect(find.byIcon(QuarkIcons.keyboard_outlined), findsOneWidget);
    // No relPath, so no more menu on desktop.
    expect(find.byIcon(QuarkIcons.more_vert), findsNothing);
  });

  group('right-click on the photo (#2276)', () {
    List<String> entries(WidgetTester tester) => tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(PopupMenuItem<int>),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data!)
        .toList();

    testWidgets('opens the More options menu at the pointer', (tester) async {
      await pumpViewer(tester, phoneSize);
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      final fromButton = entries(tester);
      await tester.tapAt(const Offset(5, 400));
      await tester.pumpAndSettle();

      final photo = tester.getCenter(
        find.byKey(const ValueKey('image_viewer_photo')),
      );
      await tester.tapAt(photo, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      expect(entries(tester), fromButton);
      expect(fromButton, contains('Rotate 90° CW'));
      expect(
        tester.getTopLeft(find.byType(PopupMenuItem<int>).first).dy,
        closeTo(photo.dy, 40),
      );
    });

    testWidgets('opens nothing when the menu would be empty', (tester) async {
      // Wide, the bar shows favorite, rotate and info as buttons, and a
      // device photo has no server actions, so there is no menu.
      await pumpViewer(tester, desktopSize);

      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('image_viewer_photo'))),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();

      expect(find.byType(PopupMenuItem<int>), findsNothing);
      expect(find.byIcon(QuarkIcons.more_vert), findsNothing);
    });
  });

  group('folding and unfolding across 600pt (#6045)', () {
    const duoOuterPortrait = Size(466, 678);
    const duoInnerPortrait = Size(669, 951);
    const duoInnerLandscape = Size(951, 669);

    PhotoTagsController noTags() => PhotoTagsController(
      listTags: () async => const [],
      listTagsOnPhoto: (_) async => const [],
    );

    PhotoMetadata sampleMetadata() => PhotoMetadata(
      fileName: 'photo1.jpg',
      fileSize: 2048,
      mtime: DateTime(2026, 5, 10),
      width: 64,
      height: 64,
      albums: const [],
      caption: '',
      canEditCaption: true,
    );

    testWidgets(
      'preserves open info panel, caption draft, and current photo across 466x678, 669x951, and 951x669',
      (tester) async {
        setViewport(tester, duoOuterPortrait);
        await tester.pumpWidget(
          MaterialApp(
            home: ImageViewerPage(
              bytes: bytes,
              name: 'photo1.jpg',
              relPath: 'Trip/photo1.jpg',
              initialIndex: 1,
              imageCount: 3,
              photoTags: noTags(),
              getPhotoMetadata: (relPath, {serial}) async => sampleMetadata(),
              savePhotoCaption: (relPath, {serial, required caption}) async =>
                  caption,
              onLoadImage: (index) async =>
                  (bytes, 'photo$index.jpg', 'Trip/photo$index.jpg', null),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MetadataDrawer), findsNothing);
        expect(find.textContaining('2 of 3'), findsOneWidget);

        // Open photo info on the 466x678 outer screen and type a caption draft.
        await tester.tap(
          find.byKey(const ValueKey('photo_viewer_action_info')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataDrawer), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('photo_info_caption_field')),
          'Sunset over the bay',
        );
        await tester.pump();

        // Unfold to inner portrait (669 x 951): info stays open in sidebar.
        setViewport(tester, duoInnerPortrait);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataDrawer), findsNothing);
        expect(find.byType(MetadataSidebar), findsOneWidget);
        expect(find.byIcon(QuarkIcons.info), findsOneWidget);
        expect(find.text('2 / 3'), findsOneWidget);
        expect(find.text('Sunset over the bay'), findsOneWidget);

        // Rotate to inner landscape (951 x 669): info stays open in sidebar.
        setViewport(tester, duoInnerLandscape);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataSidebar), findsOneWidget);
        expect(find.byIcon(QuarkIcons.info), findsOneWidget);
        expect(find.text('2 / 3'), findsOneWidget);
        expect(find.text('Sunset over the bay'), findsOneWidget);

        // Fold back to outer portrait (466 x 678): info stays open in drawer.
        setViewport(tester, duoOuterPortrait);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataSidebar), findsNothing);
        expect(find.byType(MetadataDrawer), findsOneWidget);
        expect(find.textContaining('2 of 3'), findsOneWidget);
        expect(find.text('Sunset over the bay'), findsOneWidget);

        // Close info on outer screen, then unfold: info stays closed on inner.
        await tester.tap(
          find.byKey(const ValueKey('photo_viewer_action_info')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MetadataDrawer), findsNothing);

        setViewport(tester, duoInnerPortrait);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataSidebar), findsNothing);
        expect(find.byIcon(QuarkIcons.info_outline), findsOneWidget);
      },
    );

    testWidgets(
      'preserves open desktop info panel when folding from 669x951 to 466x678',
      (tester) async {
        setViewport(tester, duoInnerPortrait);
        await tester.pumpWidget(
          MaterialApp(
            home: ImageViewerPage(
              bytes: bytes,
              name: 'photo0.jpg',
              relPath: 'Trip/photo0.jpg',
              photoTags: noTags(),
              getPhotoMetadata: (relPath, {serial}) async => sampleMetadata(),
              savePhotoCaption: (relPath, {serial, required caption}) async =>
                  caption,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataSidebar), findsOneWidget);

        // Fold to outer portrait (466 x 678): open info carries over to drawer.
        setViewport(tester, duoOuterPortrait);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(MetadataDrawer), findsOneWidget);
        expect(
          find.byKey(const ValueKey('photo_viewer_action_info')),
          findsOneWidget,
        );
      },
    );
  });

  group('embedded split-view header (#6027)', () {
    PhotoTagsController noTags() => PhotoTagsController(
      listTags: () async => const [],
      listTagsOnPhoto: (_) async => const [],
    );

    PhotoMetadata sampleMetadata() => PhotoMetadata(
      fileName: 'beach.png',
      fileSize: 2048,
      mtime: DateTime(2026, 5, 10),
      width: 64,
      height: 64,
      albums: const [],
    );

    setUp(() {
      answerWith((request) {
        if (request.url.path == '$apiBasePath/photos/metadata') {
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
        }
        return http.Response.bytes(bytes, 200);
      });
    });

    testWidgets(
      'exposes Edit for editable Quark photos and opens PhotoEditPage',
      (tester) async {
        setViewport(tester, desktopSize);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EmbeddedFilePaneScope(
                isSidebarCollapsed: false,
                onToggleSidebar: () {},
                child: ImageViewerPage(
                  key: const ValueKey('quark_photo_and_video'),
                  bytes: bytes,
                  name: 'beach.png',
                  relPath: 'Trip/beach.png',
                  serial: 'USB1',
                  photoTags: noTags(),
                  getPhotoMetadata: (relPath, {serial}) async =>
                      sampleMetadata(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(EmbeddedFileViewerHeader), findsOneWidget);
        final editButton = find.byKey(const ValueKey('image_viewer_edit'));
        expect(editButton, findsOneWidget);

        await tester.tap(editButton);
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 300));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump();

        final editor = tester.widget<PhotoEditPage>(find.byType(PhotoEditPage));
        expect(editor.relPath, 'Trip/beach.png');
        expect(editor.serial, 'USB1');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('omits Edit for read-only non-Quark previews and video pages', (
      tester,
    ) async {
      setViewport(tester, desktopSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EmbeddedFilePaneScope(
              isSidebarCollapsed: false,
              onToggleSidebar: () {},
              child: ImageViewerPage(bytes: bytes, name: 'archive_entry.png'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EmbeddedFileViewerHeader), findsOneWidget);
      expect(find.byKey(const ValueKey('image_viewer_edit')), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EmbeddedFilePaneScope(
              isSidebarCollapsed: false,
              onToggleSidebar: () {},
              child: ImageViewerPage(
                key: const ValueKey('quark_photo_and_video'),
                bytes: bytes,
                name: 'beach.png',
                relPath: 'Trip/beach.png',
                imageCount: 2,
                photoTags: noTags(),
                getPhotoMetadata: (relPath, {serial}) async => sampleMetadata(),
                videoAt: (index) => index == 1
                    ? (
                        url: Uri.parse('http://localhost/clip.mp4'),
                        name: 'clip.mp4',
                      )
                    : null,
                onLoadImage: (index) async =>
                    (bytes, 'beach.png', 'Trip/beach.png', null),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('image_viewer_edit')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('image_viewer_next')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('image_viewer_edit')), findsNothing);
    });
  });
}
