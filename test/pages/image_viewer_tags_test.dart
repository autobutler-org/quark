import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #3567 in the photo viewer (#4554): the info panel lists every account's
/// tags on the photo, another account's read-only with its owner's name,
/// and Edit tags changes only the viewer's own.
void main() {
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  for (final (name, size) in [
    ('phone', narrowViewport),
    ('desktop', wideViewport),
  ]) {
    testWidgets('a $name shows another account\'s tag read-only', (
      tester,
    ) async {
      setViewport(tester, size);
      final asked = <PhotoTagTarget>[];
      final applied = <List<int>>[];
      var onPhoto = const [
        PhotoTagOnPhoto(id: 1, name: 'beach', owner: 'me', mine: true),
        PhotoTagOnPhoto(id: 9, name: 'sunset', owner: 'sam', mine: false),
      ];
      final tags = PhotoTagsController(
        listTags: () async => const [PhotoTag(id: 1, name: 'beach', count: 1)],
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

      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            bytes: bytes,
            name: 'beach.jpg',
            relPath: 'Trip/beach.jpg',
            serial: 'USB1',
            photoTags: tags,
          ),
        ),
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
      // The panel's chips never remove, the viewer's own included.
      expect(key('photo_tag_chip_remove_1'), findsNothing);
      expect(key('photo_tag_chip_remove_9'), findsNothing);

      await tester.tap(key('photo_info_edit_tags'));
      await settle(tester);

      // In the editor, only the viewer's own tag comes off.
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
    setViewport(tester, wideViewport);
    final tags = PhotoTagsController(
      listTags: () async => const [],
      listTagsOnPhoto: (_) async => const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          serial: 'USB1',
          photoTags: tags,
        ),
      ),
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
}
