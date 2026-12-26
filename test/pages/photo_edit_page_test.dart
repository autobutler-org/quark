import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_edit_tool.dart';
import 'package:quark/pages/photo_adjust_page.dart';
import 'package:quark/pages/photo_edit_page.dart';
import 'package:quark/pages/photo_geometry_page.dart';
import 'package:quark/pages/photo_markup_page.dart';
import 'package:quark/pages/photo_retouch_page.dart';
import 'package:quark/pages/raw_develop_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #5492: the photo editor is one page whose tools are tabs, and a tool's
/// unsaved changes are asked about before another tool opens.
void main() {
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  useFakeQuark();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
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

  Finder tab(PhotoEditTool tool) =>
      find.byKey(ValueKey('photo_edit_tab_${tool.name}'));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();
  }

  Future<void> pumpEditor(
    WidgetTester tester, {
    required Size size,
    bool isRaw = false,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoEditPage(
          relPath: isRaw ? 'Trip/beach.dng' : 'Trip/beach.png',
          tools: PhotoEditTool.forPhoto(isRaw: isRaw),
        ),
      ),
    );
    await settle(tester);
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('opens on Adjust and a tab opens its tool at $size', (
      tester,
    ) async {
      await pumpEditor(tester, size: size);

      expect(find.byType(PhotoAdjustPage), findsOneWidget);
      expect(tab(PhotoEditTool.develop), findsNothing);
      for (final tool in PhotoEditTool.forPhoto(isRaw: false)) {
        expect(find.text(tool.label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);

      await tester.tap(tab(PhotoEditTool.markup));
      await settle(tester);
      expect(find.byType(PhotoMarkupPage), findsOneWidget);
      expect(find.byType(PhotoAdjustPage), findsNothing);

      await tester.tap(tab(PhotoEditTool.retouch));
      await settle(tester);
      expect(find.byType(PhotoRetouchPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a RAW photo opens on Develop with five tabs at $size', (
      tester,
    ) async {
      await pumpEditor(tester, size: size, isRaw: true);

      expect(find.byType(RawDevelopPage), findsOneWidget);
      for (final tool in PhotoEditTool.values) {
        expect(tab(tool), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('leaving a tool with changes asks before discarding them', (
    tester,
  ) async {
    await pumpEditor(tester, size: const Size(390, 844));
    await tester.tap(tab(PhotoEditTool.straighten));
    await settle(tester);
    expect(find.byType(PhotoGeometryPage), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_vertical')),
      const Offset(60, 0),
    );
    await settle(tester);

    await tester.tap(tab(PhotoEditTool.retouch));
    await settle(tester);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_cancel')));
    await settle(tester);
    expect(find.byType(PhotoGeometryPage), findsOneWidget);

    await tester.tap(tab(PhotoEditTool.retouch));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await settle(tester);
    expect(find.byType(PhotoRetouchPage), findsOneWidget);
    expect(find.byType(PhotoGeometryPage), findsNothing);
  });
}
