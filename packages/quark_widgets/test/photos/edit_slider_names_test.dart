import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/video/video_edit_controls/video_color_panel.dart';

import '../support/pump.dart';

/// Every slider of the photo and video editors tells a screen reader what it
/// sets and its value as the screen shows it, not a bare percentage (#5747).
void main() {
  /// What each slider of [panel] reads out, top to bottom.
  Future<List<String>> spoken(WidgetTester tester, Widget panel) async {
    final handle = tester.ensureSemantics();
    // Tall enough that no slider is scrolled out of the semantics tree.
    await pumpAt(
      tester,
      SingleChildScrollView(child: panel),
      size: const Size(800, 6000),
    );
    final values = [
      for (final node
          in find.semantics.byFlag(SemanticsFlag.isSlider).evaluate())
        node.value,
    ];
    handle.dispose();
    expect(values, hasLength(tester.widgetList(find.byType(Slider)).length));
    expect(values, isNotEmpty);
    expect(values, everyElement(matches(RegExp('^[A-Z][a-z]'))));
    return values;
  }

  testWidgets('photo adjustments', (tester) async {
    final values = await spoken(
      tester,
      PhotoAdjustControls(
        adjustments: const PhotoAdjustments().withValue(
          PhotoAdjustment.shadows,
          0.25,
        ),
        onChanged: (_) {},
      ),
    );

    expect(
      values,
      containsAll(['Shadows +25', 'White point 255', 'Gamma 1.00']),
    );
  });

  testWidgets('photo retouch', (tester) async {
    final values = await spoken(
      tester,
      PhotoRetouchControls(
        effect: PhotoRetouchEffect.blur,
        shape: PhotoRetouchShape.rectangle,
        strength: 0.4,
        onEffectChanged: (_) {},
        onShapeChanged: (_) {},
        onStrengthChanged: (_) {},
      ),
    );

    expect(values, contains('Strength 40%'));
  });

  testWidgets('photo geometry', (tester) async {
    final values = await spoken(
      tester,
      PhotoGeometryControls(
        geometry: const PhotoGeometry(),
        tool: PhotoGeometryTool.perspective,
        onToolChanged: (_) {},
        onChanged: (_) {},
      ),
    );

    expect(values, everyElement(endsWith(' 0')));
  });

  testWidgets('RAW developing', (tester) async {
    final values = await spoken(
      tester,
      RawDevelopControls(
        recipe: const RawDevelopRecipe(exposure: 0.5, highlights: 0.6),
        onAuto: () {},
        onChanged: (_) {},
      ),
    );

    expect(values, [
      'Brightness +0.5',
      'Warmth 0',
      'Bring back bright areas 60%',
    ]);
  });

  testWidgets('video color', (tester) async {
    final values = await spoken(
      tester,
      VideoColorPanel(
        color: const VideoColorValues(contrast: 0.25),
        onChanged: (_) {},
        onReset: null,
      ),
    );

    expect(values, contains('Contrast +25'));
  });
}
