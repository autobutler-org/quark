import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('shows every band, the picked one named, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoHslPanel(
          values: const {PhotoColorBand.aqua: PhotoHsl(hue: 0.3)},
          band: PhotoColorBand.aqua,
          onBandChanged: (_) {},
          onChanged: (_, _) {},
        ),
      ),
      size: size,
    );

    for (final band in PhotoColorBand.values) {
      final swatch = find.byKey(ValueKey('photo_hsl_band_${band.jsonKey}'));
      expect(swatch, findsOneWidget);
      expect(tester.getRect(swatch).right, lessThanOrEqualTo(size.width));
    }
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('photo_hsl_band_label')))
          .data,
      'Aqua',
    );
    for (final key in ['hue', 'saturation', 'luminance']) {
      expect(find.byKey(ValueKey('photo_hsl_$key')), findsOneWidget);
    }
    expect(find.text('+30'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a swatch tapped picks its band', (tester) async {
    PhotoColorBand? picked;
    await pumpAt(
      tester,
      PhotoHslPanel(
        values: const {},
        band: PhotoColorBand.red,
        onBandChanged: (band) => picked = band,
        onChanged: (_, _) {},
      ),
    );

    await tester.tap(find.byKey(const ValueKey('photo_hsl_band_magenta')));
    expect(picked, PhotoColorBand.magenta);
  });

  testWidgets('a slider calls back with the band and its whole shift', (
    tester,
  ) async {
    PhotoColorBand? band;
    PhotoHsl? shift;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoHslPanel(
          values: const {PhotoColorBand.blue: PhotoHsl(hue: 0.5)},
          band: PhotoColorBand.blue,
          onBandChanged: (_) {},
          onChanged: (b, s) => (band, shift) = (b, s),
        ),
      ),
    );

    // The slider's right end is +1.
    final slider = find.byKey(const ValueKey('photo_hsl_luminance'));
    await tester.tapAt(tester.getTopRight(slider) + const Offset(-2, 12));
    expect(band, PhotoColorBand.blue);
    expect(shift, const PhotoHsl(hue: 0.5, luminance: 1));
  });

  testWidgets('a swatch reads its band, whether it is picked, and if set', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      PhotoHslPanel(
        values: const {PhotoColorBand.green: PhotoHsl(saturation: -1)},
        band: PhotoColorBand.yellow,
        onBandChanged: (_) {},
        onChanged: (_, _) {},
      ),
    );

    expect(
      tester.getSemantics(find.byKey(const ValueKey('photo_hsl_band_green'))),
      isSemantics(label: 'Green, changed', isButton: true, isSelected: false),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('photo_hsl_band_yellow'))),
      isSemantics(label: 'Yellow', isButton: true, isSelected: true),
    );
    handle.dispose();
  });
}
