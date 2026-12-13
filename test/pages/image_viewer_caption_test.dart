import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #4176 in the photo viewer: the info panel's Caption section is a field
/// for an account that may change the photo, saved on blur or Enter and
/// never per keystroke, and the caption alone for one that may not. A
/// caption the file carries shows until one is typed.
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

  /// Opens the viewer on beach.jpg with [meta], and its info panel.
  Future<void> open(
    WidgetTester tester,
    Size size,
    PhotoMetadata meta, {
    List<String>? saved,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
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
      ),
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
    testWidgets('a $name saves a typed caption on Enter, once', (tester) async {
      final saved = <String>[];
      await open(
        tester,
        size,
        metadata(embeddedCaption: 'Fjord at sunset'),
        saved: saved,
      );

      expect(tester.takeException(), isNull);
      expect(key('photo_info_caption_field'), findsOneWidget);
      // The file's caption shows, marked as the file's, until one is typed.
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
    // The file's caption shows again.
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
    setViewport(tester, wideViewport);
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.jpg',
          relPath: 'Trip/beach.jpg',
          photoTags: noTags(),
          getPhotoMetadata: (relPath, {serial}) async => metadata(),
          savePhotoCaption: (relPath, {serial, required caption}) async =>
              throw Exception('boom'),
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(key('photo_info_caption_field'), 'Beach');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(key('photo_info_caption_error'), findsOneWidget);
    expect(find.textContaining('boom'), findsNothing);
  });
}
