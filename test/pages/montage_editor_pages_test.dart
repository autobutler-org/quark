import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/animation_editor_controller.dart';
import 'package:quark/controllers/collage_editor_controller.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/pages/animation_editor_page.dart';
import 'package:quark/pages/collage_editor_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A 1 × 1 PNG standing in for a photo preview.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

List<MontagePhoto> _photos(int n) => [
  for (var i = 0; i < n; i++)
    MontagePhoto(relPath: 'trip/p$i.jpg', name: 'p$i.jpg', serial: ''),
];

Future<MontagePreview> _loadPreview(MontagePhoto photo) async =>
    MontagePreview(bytes: Uint8List.fromList(_png), aspect: 4 / 3);

void main() {
  Future<void> pumpPage(WidgetTester tester, Widget page, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        home: page,
      ),
    );
    await tester.pump();
  }

  for (final size in const [Size(640, 360), Size(360, 640), Size(1280, 800)]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('CollageEditorPage lays out without overflow at $label', (
      tester,
    ) async {
      final controller = CollageEditorController(
        photos: _photos(4),
        loadPreview: _loadPreview,
      );
      await pumpPage(tester, CollageEditorPage(controller: controller), size);
      expect(find.byKey(const ValueKey('collage_save')), findsOneWidget);
      expect(find.byKey(const ValueKey('collage_tile_0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AnimationEditorPage lays out without overflow at $label', (
      tester,
    ) async {
      final controller = AnimationEditorController(
        photos: _photos(3),
        loadPreview: _loadPreview,
      );
      await pumpPage(tester, AnimationEditorPage(controller: controller), size);
      expect(find.byKey(const ValueKey('animation_save')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('animation_preview_play')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      // Pause the preview timer so no pending timer remains on teardown, and
      // confirm the play/pause button is unobstructed and tappable.
      await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
      await tester.pump();
      expect(find.byTooltip('Play the preview'), findsOneWidget);
    });
  }
}
