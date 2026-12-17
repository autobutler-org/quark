import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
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

  Future<List<Object>> pump(
    WidgetTester tester, {
    PhotoGeometry geometry = const PhotoGeometry(),
    PhotoGeometryTool tool = PhotoGeometryTool.perspective,
    PhotoLensProfile? matchedLensProfile,
    Size size = wideViewport,
  }) async {
    final events = <Object>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoGeometryControls(
          geometry: geometry,
          tool: tool,
          matchedLensProfile: matchedLensProfile,
          onToolChanged: events.add,
          onChanged: events.add,
        ),
      ),
      size: size,
    );
    return events;
  }

  testBothViewports('lays out every tool', (tester, size) async {
    for (final tool in PhotoGeometryTool.values) {
      await pump(
        tester,
        tool: tool,
        geometry: const PhotoGeometry(corners: PhotoGeometry.fullFrame),
        size: size,
      );
      expect(tester.takeException(), isNull, reason: tool.name);
      expect(find.byKey(const ValueKey('photo_geometry_crop')), findsOneWidget);
    }
  });

  testWidgets('picks a tool', (tester) async {
    final events = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('photo_geometry_tool_lens')));
    expect(events, [PhotoGeometryTool.lens]);
  });

  testWidgets('a keystone slider goes back from corners to the sliders', (
    tester,
  ) async {
    final events = await pump(
      tester,
      geometry: const PhotoGeometry(
        vertical: -0.4,
        horizontal: 0.6,
        corners: [Offset(0.1, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)],
      ),
    );
    expect(find.textContaining('Four corners are set'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_vertical')),
      const Offset(100, 0),
    );
    final afterVertical = events.last as PhotoGeometry;
    expect(afterVertical.vertical, greaterThan(0));
    expect(afterVertical.horizontal, 0);
    expect(afterVertical.corners, isNull);

    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_horizontal')),
      const Offset(100, 0),
    );
    final afterHorizontal = events.last as PhotoGeometry;
    expect(afterHorizontal.horizontal, greaterThan(0));
    expect(afterHorizontal.vertical, 0);
    expect(afterHorizontal.corners, isNull);
  });

  testWidgets(
    'keystone sliders keep the other slider when no corners are set',
    (tester) async {
      final events = await pump(
        tester,
        geometry: const PhotoGeometry(vertical: -0.4, horizontal: 0.6),
      );
      await tester.drag(
        find.byKey(const ValueKey('photo_geometry_vertical')),
        const Offset(100, 0),
      );
      final afterVertical = events.last as PhotoGeometry;
      expect(afterVertical.horizontal, 0.6);
      expect(afterVertical.corners, isNull);
    },
  );

  testWidgets('sets the lens sliders and the crop', (tester) async {
    final events = await pump(tester, tool: PhotoGeometryTool.lens);
    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      const Offset(-100, 0),
    );
    expect((events.last as PhotoGeometry).distortion, lessThan(0));
    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_vignette')),
      const Offset(100, 0),
    );
    expect((events.last as PhotoGeometry).vignette, greaterThan(0));
    await tester.tap(find.byKey(const ValueKey('photo_geometry_crop')));
    expect((events.last as PhotoGeometry).cropToClean, isTrue);
  });

  testWidgets('resets the corners only when there are some', (tester) async {
    const reset = ValueKey('photo_geometry_reset_corners');
    var events = await pump(tester, tool: PhotoGeometryTool.corners);
    await tester.tap(find.byKey(reset));
    expect(events, isEmpty);

    events = await pump(
      tester,
      tool: PhotoGeometryTool.corners,
      geometry: const PhotoGeometry(
        vertical: 0.3,
        corners: [Offset(0.1, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)],
        distortion: 0.2,
      ),
    );
    await tester.tap(find.byKey(reset));
    expect(events, [const PhotoGeometry(distortion: 0.2)]);
  });

  testBothViewports('lays out automatic lens correction on and off', (
    tester,
    size,
  ) async {
    await pump(
      tester,
      tool: PhotoGeometryTool.lens,
      matchedLensProfile: sampleProfile,
      geometry: const PhotoGeometry(lensProfile: sampleProfile),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('photo_geometry_auto_lens')),
      findsOneWidget,
    );
    expect(find.text('Canon EF 16-35mm f/2.8L USM'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('photo_geometry_vignette')), findsNothing);

    await pump(
      tester,
      tool: PhotoGeometryTool.lens,
      matchedLensProfile: sampleProfile,
      geometry: const PhotoGeometry(),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('photo_geometry_auto_lens')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_geometry_vignette')),
      findsOneWidget,
    );
  });

  testWidgets('toggles automatic lens correction off and back on', (
    tester,
  ) async {
    const autoKey = ValueKey('photo_geometry_auto_lens');
    // No matched profile: switch hidden, manual sliders only.
    await pump(tester, tool: PhotoGeometryTool.lens);
    expect(find.byKey(autoKey), findsNothing);
    expect(
      find.byKey(const ValueKey('photo_geometry_distortion')),
      findsOneWidget,
    );

    // Turning auto off clears lensProfile.
    var events = await pump(
      tester,
      tool: PhotoGeometryTool.lens,
      matchedLensProfile: sampleProfile,
      geometry: const PhotoGeometry(lensProfile: sampleProfile),
    );
    await tester.tap(find.byKey(autoKey));
    expect(events.single, const PhotoGeometry());

    // Turning auto back on restores lensProfile and resets manual sliders.
    events = await pump(
      tester,
      tool: PhotoGeometryTool.lens,
      matchedLensProfile: sampleProfile,
      geometry: const PhotoGeometry(distortion: 0.4, vignette: -0.2),
    );
    await tester.tap(find.byKey(autoKey));
    expect(events.single, const PhotoGeometry(lensProfile: sampleProfile));
  });
}
