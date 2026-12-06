import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('shows every slider under its heading and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments().withValue(
            PhotoAdjustment.shadows,
            0.25,
          ),
          onChanged: (_) {},
        ),
      ),
      size: size,
    );

    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Color'), findsOneWidget);
    for (final adjustment in PhotoAdjustment.values) {
      expect(
        find.byKey(ValueKey('photo_adjust_slider_${adjustment.jsonKey}')),
        findsOneWidget,
      );
    }
    expect(find.text('+25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a slider calls back with the whole set', (tester) async {
    PhotoAdjustments? changed;
    final start = const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.5);
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: start,
          onChanged: (value) => changed = value,
        ),
      ),
    );

    // The slider's right end is +1.
    final slider = find.byKey(const ValueKey('photo_adjust_slider_shadows'));
    await tester.tapAt(tester.getTopRight(slider) + const Offset(-2, 12));
    expect(changed?[PhotoAdjustment.shadows], greaterThan(0.9));
    expect(changed?[PhotoAdjustment.tint], 0.5);
  });

  testWidgets('Reset shows only once something is set, and clears it', (
    tester,
  ) async {
    PhotoAdjustments? changed;
    Future<void> pump(PhotoAdjustments adjustments) => pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: adjustments,
          onChanged: (value) => changed = value,
        ),
      ),
    );

    await pump(const PhotoAdjustments());
    expect(find.byKey(const ValueKey('photo_adjust_reset')), findsNothing);

    await pump(
      const PhotoAdjustments().withValue(PhotoAdjustment.vibrance, -0.3),
    );
    await tester.tap(find.byKey(const ValueKey('photo_adjust_reset')));
    expect(changed, const PhotoAdjustments());
  });
}
