import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/image_viewer/metadata_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

const _kFrame = Duration(milliseconds: 16);

void main() {
  final bytes = testPng64;

  useFakeQuark();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // #4176 in the photo viewer: the info panel's Caption section is a field
  // for an account that may change the photo, saved on blur or Enter and
  // never per keystroke, and the caption alone for one that may not.
  group('caption', () {
    Finder key(String value) => find.byKey(ValueKey(value));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(_kFrame);
      }
    }

    PhotoMetadata metadata({
      String caption = '',
      String embeddedCaption = '',
      bool canEdit = true,
    }) => PhotoMetadata(
      fileName: 'beach.jpg',
      fileSize: 1024,
      mtime: DateTime(2026, 1, 2),
      width: 64,
      height: 64,
      albums: const [],
      caption: caption,
      embeddedCaption: embeddedCaption,
      canEditCaption: canEdit,
    );

    PhotoTagsController noTags() => PhotoTagsController(
      listTags: () async => const [],
      listTagsOnPhoto: (_) async => const [],
    );

    Future<void> open(
      WidgetTester tester,
      Size size,
      PhotoMetadata meta, {
      List<String>? saved,
    }) async {
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          serial: 'USB1',
          photoTags: noTags(),
          getPhotoMetadata: (relPath, {serial}) async => meta,
          savePhotoCaption: (relPath, {serial, required caption}) async {
            saved?.add('$serial|$relPath|$caption');
            return caption;
          },
        ),
        size: size,
        brightness: Brightness.light,
      );
      await settle(tester);
      // A phone opens on the photo alone; Info shows the panel (#4235).
      if (key('photo_viewer_action_info').evaluate().isNotEmpty) {
        await tester.tap(key('photo_viewer_action_info'));
        await settle(tester);
      }
    }

    for (final (name, size) in [
      ('phone', narrowViewport),
      ('desktop', wideViewport),
    ]) {
      testWidgets('a $name saves a typed caption on Enter, once', (
        tester,
      ) async {
        final saved = <String>[];
        await open(
          tester,
          size,
          metadata(embeddedCaption: 'Fjord at sunset'),
          saved: saved,
        );

        expect(tester.takeException(), isNull);
        expect(key('photo_info_caption_field'), findsOneWidget);
        expect(find.text('Fjord at sunset'), findsOneWidget);
        expect(key('photo_info_caption_from_file'), findsOneWidget);

        await tester.tap(key('photo_info_caption_field'));
        await settle(tester);
        await tester.enterText(
          key('photo_info_caption_field'),
          "  Grandma's 90th  ",
        );
        await settle(tester);
        expect(saved, isEmpty, reason: 'typing alone saves nothing');

        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);

        expect(saved, ["USB1|Trip/beach.jpg|Grandma's 90th"]);
        expect(key('photo_info_caption_from_file'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('an unchanged caption is not saved again on blur', (
      tester,
    ) async {
      final saved = <String>[];
      await open(
        tester,
        wideViewport,
        metadata(caption: 'Beach day'),
        saved: saved,
      );
      await tester.tap(key('photo_info_caption_field'));
      await settle(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(saved, isEmpty);
    });

    testWidgets('clearing the caption saves it blank', (tester) async {
      final saved = <String>[];
      await open(
        tester,
        wideViewport,
        metadata(caption: 'Beach day', embeddedCaption: 'From the camera'),
        saved: saved,
      );
      await tester.tap(key('photo_info_caption_field'));
      await settle(tester);
      await tester.enterText(key('photo_info_caption_field'), '');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(saved, ['USB1|Trip/beach.jpg|']);
      expect(key('photo_info_caption_from_file'), findsOneWidget);
    });

    testWidgets('read access shows the caption and no field', (tester) async {
      await open(
        tester,
        wideViewport,
        metadata(caption: 'Harbour at dawn', canEdit: false),
      );
      expect(key('photo_info_caption_field'), findsNothing);
      expect(key('photo_info_caption_text'), findsOneWidget);
      expect(find.text('Harbour at dawn'), findsOneWidget);
    });

    testWidgets('read access with no caption leaves the section out', (
      tester,
    ) async {
      await open(tester, wideViewport, metadata(canEdit: false));
      expect(find.text('CAPTION'), findsNothing);
      expect(key('photo_info_caption_text'), findsNothing);
    });

    testWidgets('keys typed into the caption are not viewer shortcuts', (
      tester,
    ) async {
      await open(tester, wideViewport, metadata());
      await tester.tap(key('photo_info_caption_field'));
      await settle(tester);
      // I toggles the info panel when it is a shortcut.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await settle(tester);
      expect(key('photo_info_caption_field'), findsOneWidget);
    });

    testWidgets('a failed save says so', (tester) async {
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          photoTags: noTags(),
          getPhotoMetadata: (relPath, {serial}) async => metadata(),
          savePhotoCaption: (relPath, {serial, required caption}) async =>
              throw Exception('boom'),
        ),
        size: wideViewport,
        brightness: Brightness.light,
      );
      await settle(tester);
      await tester.enterText(key('photo_info_caption_field'), 'Beach');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(key('photo_info_caption_error'), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
    });
  });

  // #4656: a photo an adjust save went over offers Copy edits in the viewer,
  // from the adjustments the Quark kept beside it, so they survive a reload.
  group('copy edits', () {
    const saved = <String, dynamic>{
      'shadows': 0.25,
      'tint': -0.1,
      'levels': {
        'red': {'black': 0.02, 'white': 0.97, 'gamma': 1.1},
      },
      'curves': {
        'rgb': [
          {'x': 0, 'y': 0.05},
          {'x': 1, 'y': 1},
        ],
      },
      'hsl': {
        'orange': {'hue': 0, 'saturation': 0.3, 'luminance': 0},
      },
    };
    setUp(() {
      ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
      PhotoEditClipboard.instance.value = null;
    });

    tearDown(() {
      PhotoEditClipboard.instance.value = null;
    });

    void fakeQuark({Map<String, dynamic>? adjustments}) {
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
              'originalPath': 'Trip/.quark-originals/beach.png',
              'editAdjustments': ?adjustments,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });
    }

    Future<void> openMenu(WidgetTester tester) async {
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.png',
          relPath: 'Trip/beach.png',
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        settle: true,
      );
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
    }

    testWidgets('Copy edits copies the adjustments the Quark kept', (
      tester,
    ) async {
      fakeQuark(adjustments: saved);
      await openMenu(tester);

      await tester.tap(
        find.byKey(const ValueKey('image_viewer_more_copy_edits')),
      );
      await tester.pumpAndSettle();

      expect(
        PhotoEditClipboard.instance.value,
        PhotoAdjustments.fromJson(saved),
      );
      expect(PhotoEditClipboard.instance.value!.toJson()['shadows'], 0.25);
      expect(find.text(PhotoEditClipboard.copiedMessage), findsOneWidget);
    });

    testWidgets('a photo edited some other way offers no Copy edits', (
      tester,
    ) async {
      fakeQuark();
      await openMenu(tester);

      expect(find.text('Revert to original'), findsOneWidget);
      expect(find.text('Copy edits'), findsNothing);
    });
  });

  // #3728: Download in the photo viewer says it downloaded, as the PDF and
  // generic viewers do (#3160).
  group('download', () {
    setUp(() => answer(200, const <String, Object>{}));
    tearDown(() => saveViewedFile = FilesService.saveFile);

    testWidgets('Download reports the saved photo', (tester) async {
      final saves = <(String, String?, String?)>[];
      saveViewedFile = (path, {serial, fileName, strip}) async {
        saves.add((path, serial, fileName));
        return (savedAt: '/home/me/$fileName', locationKept: false);
      };
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          serial: 'USB1',
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
      );

      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      expect(saves, [('Trip/beach.jpg', 'USB1', 'beach.jpg')]);
      expect(find.text('Downloaded beach.jpg'), findsOneWidget);
    });
  });

  // #3364: a RenderFlex overflow showed up in the console on a phone, from a
  // layout squeezed during a transition.
  group('metadata overflow', () {
    Future<void> pumpFrames(WidgetTester tester, Duration duration) async {
      for (var t = Duration.zero; t < duration; t += _kFrame) {
        await tester.pump(_kFrame);
      }
    }

    for (final size in const [Size(412, 915), Size(360, 640)]) {
      testWidgets(
        'no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          setViewport(tester, size);

          final overflows = <String>[];
          final previous = FlutterError.onError;
          FlutterError.onError = (details) {
            final text = details.exceptionAsString();
            if (text.contains('overflowed')) {
              overflows.add(text);
            } else {
              previous?.call(details);
            }
          };
          addTearDown(() => FlutterError.onError = previous);

          final navigatorKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navigatorKey,
              home: const Scaffold(body: Text('host')),
            ),
          );
          navigatorKey.currentState!.push(
            MaterialPageRoute<bool>(
              builder: (_) => ImageViewerPage(
                bytes: bytes,
                name: 'first.jpg',
                initialIndex: 1,
                imageCount: 3,
                onLoadImage: (index) async => (bytes, 'next.jpg', null, null),
              ),
            ),
          );
          await tester.runAsync(() async {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 200));
            await tester.pump();
          });
          await pumpFrames(tester, const Duration(milliseconds: 600));
          await tester.pumpAndSettle();
          // A phone opens on the photo alone (#4235).
          expect(find.byType(MetadataDrawer), findsNothing);

          for (var i = 0; i < 3; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
            await pumpFrames(tester, const Duration(milliseconds: 400));
          }
          expect(find.byType(MetadataDrawer), findsOneWidget);

          final handle = find.byKey(const ValueKey('photo_info_handle'));
          // Up first: let go at the bottom, the sheet closes (#5723).
          for (final dy in [-size.height, size.height]) {
            final gesture = await tester.startGesture(tester.getCenter(handle));
            for (var i = 0; i < 20; i++) {
              await gesture.moveBy(Offset(0, dy / 20));
              await tester.pump(_kFrame);
            }
            await gesture.up();
            await pumpFrames(tester, const Duration(milliseconds: 400));
          }

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await pumpFrames(tester, const Duration(milliseconds: 600));
          await tester.pumpAndSettle();
          expect(find.text('host'), findsOneWidget);

          expect(overflows, isEmpty);
        },
      );
    }
  });

  // #4163: a photo an edit was saved over offers Revert to original and
  // Download original; one never edited offers neither.
  group('revert', () {
    const originalPath = 'Trip/.quark-originals/beach.png';
    setUp(() {
      ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
    });

    tearDown(() {
      saveViewedFile = FilesService.saveFile;
    });

    void fakeQuark({required bool edited}) {
      var isEdited = edited;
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
                'originalPath': ?(isEdited ? originalPath : null),
              }),
              200,
            );
          case '$apiBasePath/photos/edit/revert':
            isEdited = false;
            return http.Response('{}', 200);
          case '$apiBasePath/files/download':
            return http.Response.bytes(bytes, 200);
        }
        return http.Response('{}', 200);
      });
    }

    Future<void> openMenu(WidgetTester tester) async {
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
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
    }

    testWidgets('a photo never edited offers neither', (tester) async {
      fakeQuark(edited: false);
      await openMenu(tester);

      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Revert to original'), findsNothing);
      expect(find.text('Download original'), findsNothing);
    });

    testWidgets('Revert to original asks, reverts and drops the entry', (
      tester,
    ) async {
      fakeQuark(edited: true);
      await openMenu(tester);

      await tester.tap(find.text('Revert to original'));
      await tester.pumpAndSettle();
      expect(find.text('Revert to original?'), findsOneWidget);
      expect(
        requests.where((r) => r.url.path == '$apiBasePath/photos/edit/revert'),
        isEmpty,
      );

      await tester.tap(find.byKey(const ValueKey('photo_revert_confirm')));
      await tester.pumpAndSettle();

      final revert = requests.singleWhere(
        (r) => r.url.path == '$apiBasePath/photos/edit/revert',
      );
      expect(jsonDecode(revert.body), {
        'relPath': 'Trip/beach.png',
        'serial': 'USB1',
      });
      expect(find.text('Reverted to the original'), findsOneWidget);

      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Revert to original'), findsNothing);
    });

    testWidgets('canceling the confirmation reverts nothing', (tester) async {
      fakeQuark(edited: true);
      await openMenu(tester);

      await tester.tap(find.text('Revert to original'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('photo_revert_cancel')));
      await tester.pumpAndSettle();

      expect(
        requests.where((r) => r.url.path == '$apiBasePath/photos/edit/revert'),
        isEmpty,
      );
    });

    testWidgets('Download original saves the kept file under the photo name', (
      tester,
    ) async {
      final saves = <(String, String?, String?)>[];
      saveViewedFile = (path, {serial, fileName, strip}) async {
        saves.add((path, serial, fileName));
        return (savedAt: '/home/me/$fileName', locationKept: false);
      };
      fakeQuark(edited: true);
      await openMenu(tester);

      await tester.tap(find.text('Download original'));
      await tester.pumpAndSettle();

      expect(saves, [(originalPath, 'USB1', 'beach.png')]);
    });
  });

  // #4181: the viewer moves its photo into the shared library or back out,
  // and closes on the list it came from.
  group('shared library', () {
    const on = SharedLibrary(path: 'groups/everyone/Shared library');

    setUp(() => answer(200, const <String, Object>{}));

    Future<List<bool?>> openMenu(
      WidgetTester tester, {
      String relPath = 'Trip/beach.jpg',
      SharedLibrary library = on,
      required Future<void> Function(
        ({String serial, String relPath}) photo, {
        required bool add,
      })
      move,
    }) async {
      final closed = <bool?>[];
      await pumpApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => closed.add(
              await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ImageViewerPage(
                    bytes: bytes,
                    name: relPath.split('/').last,
                    relPath: relPath,
                    serial: '',
                    sharedLibrary: library,
                    moveToShared: move,
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
        size: const Size(390, 844),
        brightness: Brightness.light,
        scaffold: true,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(QuarkIcons.more_vert));
      await tester.pumpAndSettle();
      return closed;
    }

    final entry = find.byKey(
      const ValueKey('image_viewer_more_shared_library'),
    );

    for (final (relPath, add, label) in [
      ('Trip/beach.jpg', true, 'Add to shared library'),
      (
        'groups/everyone/Shared library/2026/08/beach.jpg',
        false,
        'Remove from shared library',
      ),
    ]) {
      testWidgets('"$label" moves the photo and closes', (tester) async {
        final moves = <(String, bool)>[];
        final closed = await openMenu(
          tester,
          relPath: relPath,
          move: (photo, {required add}) async =>
              moves.add((photo.relPath, add)),
        );
        expect(find.text(label), findsOneWidget);

        await tester.ensureVisible(entry);
        await tester.tap(entry);
        await tester.pumpAndSettle();

        expect(moves, [(relPath, add)]);
        expect(closed, [true]);
      });
    }

    testWidgets('a photo that stayed keeps the viewer open and says why', (
      tester,
    ) async {
      final closed = await openMenu(
        tester,
        move: (photo, {required add}) async =>
            throw Errors.sharedLibrarySkip('read_only'),
      );

      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(closed, isEmpty);
      expect(
        find.text('You can only move photos you have permission to change.'),
        findsOneWidget,
      );
    });

    testWidgets('offers nothing while the library is off', (tester) async {
      await openMenu(
        tester,
        library: const SharedLibrary.off(),
        move: (photo, {required add}) async {},
      );

      expect(entry, findsNothing);
    });
  });

  // #3567 in the photo viewer (#4554): the info panel lists every account's
  // tags on the photo, another account's read-only with its owner's name,
  // and Edit tags changes only the viewer's own.
  group('tags', () {
    Finder key(String value) => find.byKey(ValueKey(value));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(_kFrame);
      }
    }

    for (final (name, size) in [
      ('phone', narrowViewport),
      ('desktop', wideViewport),
    ]) {
      testWidgets("a $name shows another account's tag read-only", (
        tester,
      ) async {
        final asked = <PhotoTagTarget>[];
        final applied = <List<int>>[];
        var onPhoto = const [
          PhotoTagOnPhoto(id: 1, name: 'beach', owner: 'me', mine: true),
          PhotoTagOnPhoto(id: 9, name: 'sunset', owner: 'sam', mine: false),
        ];
        final tags = PhotoTagsController(
          listTags: () async => const [
            PhotoTag(id: 1, name: 'beach', count: 1),
          ],
          listTagsOnPhoto: (photo) async {
            asked.add(photo);
            return onPhoto;
          },
          applyTags: (photos, {add = const [], remove = const []}) async {
            applied.add(remove);
            onPhoto = [
              for (final tag in onPhoto)
                if (!remove.contains(tag.id)) tag,
            ];
            return PhotoTagsApplied(tagged: photos.length);
          },
        );

        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'beach.jpg',
            relPath: 'Trip/beach.jpg',
            serial: 'USB1',
            photoTags: tags,
          ),
          size: size,
          brightness: Brightness.light,
        );
        await settle(tester);
        // A phone opens on the photo alone; Info shows the panel (#4235).
        if (key('photo_viewer_action_info').evaluate().isNotEmpty) {
          await tester.tap(key('photo_viewer_action_info'));
          await settle(tester);
          // Drag the sheet up to its largest, to read past File Info.
          await tester.drag(key('photo_info_handle'), Offset(0, -size.height));
          await settle(tester);
        }
        await tester.scrollUntilVisible(
          key('photo_info_edit_tags'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        await settle(tester);

        expect(tester.takeException(), isNull);
        expect(asked, [(serial: 'USB1', relPath: 'Trip/beach.jpg')]);
        expect(find.text('beach'), findsOneWidget);
        expect(find.text('sunset · sam'), findsOneWidget);
        expect(key('photo_tag_chip_remove_1'), findsNothing);
        expect(key('photo_tag_chip_remove_9'), findsNothing);

        await tester.tap(key('photo_info_edit_tags'));
        await settle(tester);

        final editor = find.byType(PhotoTagEditor);
        expect(editor, findsOneWidget);
        Finder inEditor(String value) =>
            find.descendant(of: editor, matching: key(value));
        expect(inEditor('photo_tag_chip_9'), findsOneWidget);
        expect(inEditor('photo_tag_chip_remove_9'), findsNothing);
        await tester.tap(inEditor('photo_tag_chip_remove_1'));
        await settle(tester);

        expect(applied, [
          [1],
        ]);
        expect(inEditor('photo_tag_chip_1'), findsNothing);
        expect(inEditor('photo_tag_chip_9'), findsOneWidget);
      });
    }

    testWidgets('Edit tags button is readable in Classic Light theme', (
      tester,
    ) async {
      final tags = PhotoTagsController(
        listTags: () async => const [],
        listTagsOnPhoto: (_) async => const [],
      );

      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          serial: 'USB1',
          photoTags: tags,
        ),
        size: wideViewport,
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
      );
      await settle(tester);
      await tester.scrollUntilVisible(
        key('photo_info_edit_tags'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await settle(tester);

      final editButton = key('photo_info_edit_tags');
      final labelElement = tester.element(
        find.descendant(of: editButton, matching: find.text('Edit tags')),
      );
      final iconElement = tester.element(
        find.descendant(
          of: editButton,
          matching: find.byIcon(QuarkIcons.photo_tag),
        ),
      );
      expect(DefaultTextStyle.of(labelElement).style.color, Colors.white);
      expect(IconTheme.of(iconElement).color, Colors.white);
    });
  });
}
