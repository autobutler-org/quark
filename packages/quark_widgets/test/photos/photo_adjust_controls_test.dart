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

    for (final group in PhotoAdjustmentGroup.values) {
      expect(find.text(group.label), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('photo_levels_gamma')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_curve_editor')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_adjust_channel_curves_blue')),
      findsOneWidget,
    );
    for (final adjustment in PhotoAdjustment.values) {
      expect(
        find.byKey(ValueKey('photo_adjust_slider_${adjustment.jsonKey}')),
        findsOneWidget,
      );
    }
    expect(find.byKey(const ValueKey('photo_hsl_band_purple')), findsOneWidget);
    expect(find.text('+25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('puts each label, slider and value on one line', (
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

    final sliders = [
      for (final adjustment in PhotoAdjustment.values)
        tester.getRect(
          find.byKey(ValueKey('photo_adjust_slider_${adjustment.jsonKey}')),
        ),
      tester.getRect(find.byKey(const ValueKey('photo_levels_gamma'))),
      tester.getRect(find.byKey(const ValueKey('photo_hsl_hue'))),
    ];
    for (final slider in sliders) {
      expect(slider.left, sliders.first.left);
      expect(slider.right, sliders.first.right);
    }

    final shadows = tester.getRect(
      find.byKey(const ValueKey('photo_adjust_slider_shadows')),
    );
    for (final text in ['Shadows', '+25']) {
      final rect = tester.getRect(find.text(text));
      expect(rect.center.dy, closeTo(shadows.center.dy, 1));
    }
    expect(
      tester.getRect(find.text('Shadows')).right,
      lessThanOrEqualTo(shadows.left),
    );
    expect(
      tester.getRect(find.text('+25')).left,
      greaterThanOrEqualTo(shadows.right),
    );

    final longest = tester.getRect(find.text('Sharpening threshold'));
    final threshold = tester.getRect(
      find.byKey(const ValueKey('photo_adjust_slider_sharpenThreshold')),
    );
    expect(longest.top, greaterThanOrEqualTo(threshold.top));
    expect(longest.bottom, lessThanOrEqualTo(threshold.bottom));
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows detail and effects, an amount from 0 to 100', (
    tester,
    size,
  ) async {
    PhotoAdjustments? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments()
              .withValue(PhotoAdjustment.sharpenAmount, 0.4)
              .withValue(PhotoAdjustment.vignetteAmount, -0.35),
          onChanged: (value) => changed = value,
        ),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('photo_adjust_group_detail')), findsOne);
    expect(find.byKey(const ValueKey('photo_adjust_group_effects')), findsOne);
    expect(find.text('40'), findsOneWidget);
    expect(find.text('-35'), findsOneWidget);

    // The left end of an amount is 0, not -1.
    final sharpen = find.byKey(
      const ValueKey('photo_adjust_slider_sharpenAmount'),
    );
    await tester.ensureVisible(sharpen);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getTopLeft(sharpen) + const Offset(2, 12));
    expect(changed?[PhotoAdjustment.sharpenAmount], 0);
    expect(changed?[PhotoAdjustment.vignetteAmount], -0.35);

    // The right end of the vignette's midpoint is +1.
    final midpoint = find.byKey(
      const ValueKey('photo_adjust_slider_vignetteMidpoint'),
    );
    await tester.ensureVisible(midpoint);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getTopRight(midpoint) + const Offset(-2, 12));
    expect(changed?[PhotoAdjustment.vignetteMidpoint], greaterThan(0.9));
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

  testWidgets('a levels slider sets the level of the channel shown', (
    tester,
  ) async {
    PhotoAdjustments? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments(),
          channels: const {PhotoAdjustmentGroup.levels: PhotoChannel.green},
          onChanged: (value) => changed = value,
        ),
      ),
    );

    final black = find.byKey(const ValueKey('photo_levels_black'));
    await tester.ensureVisible(black);
    // Halfway along the black point's slider.
    await tester.tapAt(tester.getCenter(black));
    final green = changed!.level(PhotoChannel.green);
    expect(green.black, closeTo(0.5, 0.02));
    expect(green.white, 1);
    expect(changed!.level(PhotoChannel.rgb), const PhotoLevel());
  });

  testWidgets('the black point stays below the white point', (tester) async {
    PhotoAdjustments? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments().withLevel(
            PhotoChannel.rgb,
            const PhotoLevel(white: 0.4),
          ),
          onChanged: (value) => changed = value,
        ),
      ),
    );

    final black = find.byKey(const ValueKey('photo_levels_black'));
    await tester.ensureVisible(black);
    await tester.tapAt(tester.getTopRight(black) + const Offset(-2, 12));
    final rgb = changed!.level(PhotoChannel.rgb);
    expect(rgb.black, lessThan(rgb.white));
    expect(rgb.isValid, isTrue);
  });

  testWidgets('narrow level presets stay within 0 to 1 when adjusted', (
    tester,
  ) async {
    var adjustments = const PhotoAdjustments().withLevel(
      PhotoChannel.rgb,
      const PhotoLevel(black: 0, white: 0.002),
    );
    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => SingleChildScrollView(
          child: PhotoAdjustControls(
            adjustments: adjustments,
            onChanged: (value) => setState(() => adjustments = value),
          ),
        ),
      ),
    );

    final black = find.byKey(const ValueKey('photo_levels_black'));
    await tester.ensureVisible(black);
    await tester.tapAt(tester.getTopRight(black) + const Offset(-2, 12));
    await tester.pump();
    final lowLevel = adjustments.level(PhotoChannel.rgb);
    expect(lowLevel.black, greaterThanOrEqualTo(0));
    expect(lowLevel.black, lessThan(lowLevel.white));
    expect(lowLevel.isValid, isTrue);
    expect(tester.takeException(), isNull);

    adjustments = const PhotoAdjustments().withLevel(
      PhotoChannel.rgb,
      const PhotoLevel(black: 0.998, white: 1),
    );
    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => SingleChildScrollView(
          child: PhotoAdjustControls(
            adjustments: adjustments,
            onChanged: (value) => setState(() => adjustments = value),
          ),
        ),
      ),
    );

    final white = find.byKey(const ValueKey('photo_levels_white'));
    await tester.ensureVisible(white);
    await tester.tapAt(tester.getTopLeft(white) + const Offset(2, 12));
    await tester.pump();
    final highLevel = adjustments.level(PhotoChannel.rgb);
    expect(highLevel.white, lessThanOrEqualTo(1));
    expect(highLevel.white, greaterThan(highLevel.black));
    expect(highLevel.isValid, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a channel tapped goes out with its panel', (tester) async {
    final picked = <(PhotoAdjustmentGroup, PhotoChannel)>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments(),
          onChanged: (_) {},
          onChannelChanged: (group, channel) => picked.add((group, channel)),
        ),
      ),
    );

    final red = find.byKey(const ValueKey('photo_adjust_channel_curves_red'));
    await tester.ensureVisible(red);
    await tester.tap(red);
    expect(picked, [(PhotoAdjustmentGroup.curves, PhotoChannel.red)]);
  });

  testWidgets('a point placed on the curve sets the channel shown', (
    tester,
  ) async {
    PhotoAdjustments? changed;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments(),
          channels: const {PhotoAdjustmentGroup.curves: PhotoChannel.blue},
          onChanged: (value) => changed = value,
        ),
      ),
    );

    final square = find.byKey(const ValueKey('photo_curve_editor'));
    await tester.ensureVisible(square);
    await tester.pumpAndSettle();
    final box = tester.getRect(square);
    await tester.tapAt(box.topLeft + Offset(box.width / 2, box.height * 0.3));
    expect(changed!.curve(PhotoChannel.blue).points, hasLength(3));
    expect(changed!.curve(PhotoChannel.rgb), PhotoCurve.identity);
  });

  testWidgets('the color panel shifts the band shown and picks another', (
    tester,
  ) async {
    PhotoAdjustments? changed;
    PhotoColorBand? picked;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoAdjustControls(
          adjustments: const PhotoAdjustments(),
          onChanged: (value) => changed = value,
          hslBand: PhotoColorBand.orange,
          onHslBandChanged: (band) => picked = band,
        ),
      ),
      size: const Size(1280, 2400),
    );

    final slider = find.byKey(const ValueKey('photo_hsl_hue'));
    await tester.tapAt(tester.getTopLeft(slider) + const Offset(2, 12));
    expect(changed!.hsl(PhotoColorBand.orange), const PhotoHsl(hue: -1));
    expect(changed!.toJson()['hsl'], {
      'orange': {'hue': -1.0, 'saturation': 0.0, 'luminance': 0.0},
    });

    await tester.tap(find.byKey(const ValueKey('photo_hsl_band_green')));
    expect(picked, PhotoColorBand.green);
  });
}
