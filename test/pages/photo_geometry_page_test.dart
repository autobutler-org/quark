import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_geometry_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/pages/photo_geometry_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 400, 300),
    Paint()..color = const Color(0xFF7F7F7F),
  );
  return recorder.endRecording().toImageSync(400, 300);
}

/// #4206: the perspective and lens editor, as the viewer opens it.
void main() {
  const save = ValueKey('photo_edit_save');
  const saveCopy = ValueKey('photo_edit_save_copy');
  const cancel = ValueKey('photo_edit_cancel');

  late List<bool> saves;
  late List<Map<String, Object?>> savedGeometries;
  late Object? saveError;

  const sampleProfile = PhotoLensProfile(
    name: 'Canon EF 16-35mm f/2.8L USM',
    distortion: PhotoLensDistortion(
      model: PhotoLensDistortionModel.ptlens,
      a: 0.016,
      b: -0.032,
      c: -0.028,
      scale: 1.8027756377319946,
    ),
  );

  PhotoGeometryController controller(
    String relPath, {
    PhotoLensProfile? lensProfile,
  }) => PhotoGeometryController(
    relPath: relPath,
    loadMetadata: (path, {serial}) async => PhotoMetadata(
      fileName: 'house.jpg',
      fileSize: 100,
      mtime: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      width: 400,
      height: 300,
      albums: const [],
      lensProfile: lensProfile,
    ),
    loadPreview: (path, geometry, {serial, maxSide = 0}) async => Uint8List(1),
    decode: (_) async => _image(),
    debounce: Duration.zero,
    saveGeometry: (path, geometry, {serial, asCopy = false}) async {
      saves.add(asCopy);
      savedGeometries.add(geometry);
      final error = saveError;
      if (error != null) throw error;
      return asCopy ? 'Trip/house (edited).jpg' : path;
    },
  );

  setUp(() {
    saves = [];
    savedGeometries = [];
    saveError = null;
  });

  /// Opens the editor from a page that shows what it popped with.
  Future<ValueNotifier<String?>> open(
    WidgetTester tester, {
    String relPath = 'Trip/house.jpg',
    PhotoLensProfile? lensProfile,
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    final popped = ValueNotifier<String?>('open');
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              popped.value = await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (_) => PhotoGeometryPage(
                    relPath: relPath,
                    controller: controller(relPath, lensProfile: lensProfile),
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  Future<void> bendTheTop(WidgetTester tester) async {
    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_vertical')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('fits every tool on the screen (${size.width})', (
      tester,
    ) async {
      await open(tester, size: size);
      for (final tool in PhotoGeometryTool.values) {
        await tester.tap(
          find.byKey(ValueKey('photo_geometry_tool_${tool.name}')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: tool.name);
        expect(find.byKey(save), findsOneWidget);
        final bar = tester.getRect(find.byKey(save));
        expect(bar.bottom, lessThanOrEqualTo(size.height));
        expect(
          find.byKey(const ValueKey('photo_geometry_corner_0')),
          tool == PhotoGeometryTool.corners ? findsOneWidget : findsNothing,
        );
      }
    });
  }

  testWidgets('saves over the photo and pops with its path', (tester) async {
    final popped = await open(tester);
    await bendTheTop(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(saves, [false]);
    expect(popped.value, 'Trip/house.jpg');
  });

  testWidgets('offers only the copy for a photo it cannot save over', (
    tester,
  ) async {
    final popped = await open(tester, relPath: 'Trip/house.webp');
    expect(find.byKey(save), findsNothing);
    await bendTheTop(tester);
    await tester.tap(find.byKey(saveCopy));
    await tester.pumpAndSettle();
    expect(saves, [true]);
    expect(popped.value, 'Trip/house (edited).jpg');
  });

  testWidgets('says why a save failed and stays open', (tester) async {
    saveError = ApiException(403, 'test');
    final popped = await open(tester);
    await bendTheTop(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoGeometryPage), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(popped.value, 'open');
  });

  testWidgets('asks before discarding changes', (tester) async {
    final popped = await open(tester);
    await bendTheTop(tester);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoGeometryPage), findsNothing);
    expect(popped.value, isNull);
    expect(saves, isEmpty);
  });

  testWidgets('leaves at once with nothing changed', (tester) async {
    final popped = await open(tester);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoGeometryPage), findsNothing);
    expect(popped.value, isNull);
  });

  testWidgets('auto lens profile starts on and can be toggled off or saved', (
    tester,
  ) async {
    final popped = await open(tester, lensProfile: sampleProfile);
    await tester.tap(find.byKey(const ValueKey('photo_geometry_tool_lens')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('photo_geometry_auto_lens')),
      findsOneWidget,
    );
    expect(find.text('Canon EF 16-35mm f/2.8L USM'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      findsNothing,
    );

    // Toggle off reveals manual sliders.
    await tester.tap(find.byKey(const ValueKey('photo_geometry_auto_lens')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      findsOneWidget,
    );

    // Toggle back on and save.
    await tester.tap(find.byKey(const ValueKey('photo_geometry_auto_lens')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();

    expect(saves, [false]);
    expect(savedGeometries.single['lensProfile'], sampleProfile.toJson());
    expect(popped.value, 'Trip/house.jpg');
  });
}
