import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests `QuarkReaderWarmthFilter` (#4861): bypassed with zero ColorFiltered
/// overhead at 0.0, multiplicative color-temperature matrix when active, true
/// black preservation, WCAG contrast on every built-in palette, and instant
/// single-frame updates under reduced motion.
void main() {
  const steps = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0];

  test('bypasses ColorFiltered when warmth is 0.0 or negative', () {
    expect(QuarkReaderWarmthFilter.matrixFor(0.0), [
      1.0,
      0,
      0,
      0,
      0,
      0,
      1.0,
      0,
      0,
      0,
      0,
      0,
      1.0,
      0,
      0,
      0,
      0,
      0,
      1.0,
      0,
    ]);
    expect(
      QuarkReaderWarmthFilter.applyToColor(const Color(0xFFFFFFFF), 0.0),
      const Color(0xFFFFFFFF),
    );
    expect(
      QuarkReaderWarmthFilter.applyToColor(const Color(0xFF000000), 1.0),
      const Color(0xFF000000),
    );
  });

  test('every built-in palette keeps WCAG AAA body and AA link contrast', () {
    for (final palette in QuarkReaderPalettes.standard.all) {
      for (final w in steps) {
        final page = QuarkReaderWarmthFilter.applyToColor(palette.page, w);
        final text = QuarkReaderWarmthFilter.applyToColor(palette.text, w);
        final link = QuarkReaderWarmthFilter.applyToColor(palette.link, w);
        expect(
          contrastRatio(text, page),
          greaterThanOrEqualTo(7.0),
          reason: '${palette.id} body text at warmth $w',
        );
        expect(
          contrastRatio(link, page),
          greaterThanOrEqualTo(QuarkReaderPalette.minimumContrast),
          reason: '${palette.id} link at warmth $w',
        );
      }
    }
  });

  testBothViewports('renders child directly at 0.0 and wraps when active', (
    tester,
    size,
  ) async {
    final filterFinder = find.byKey(const ValueKey('reader_warmth_filter'));

    await pumpAt(
      tester,
      const QuarkReaderWarmthFilter(warmth: 0.0, child: Text('Chapter 1')),
      size: size,
    );
    expect(find.text('Chapter 1'), findsOneWidget);
    expect(filterFinder, findsNothing);

    await pumpAt(
      tester,
      const QuarkReaderWarmthFilter(warmth: 0.5, child: Text('Chapter 1')),
      size: size,
    );
    expect(find.text('Chapter 1'), findsOneWidget);
    expect(filterFinder, findsOneWidget);
    final filtered = tester.widget<ColorFiltered>(filterFinder);
    expect(
      filtered.colorFilter,
      ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.5)),
    );
  });

  testWidgets('updates immediately in one frame under reduced motion', (
    tester,
  ) async {
    final filterFinder = find.byKey(const ValueKey('reader_warmth_filter'));

    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: QuarkReaderWarmthFilter(warmth: 0.2, child: Text('Chapter 1')),
      ),
      size: narrowViewport,
    );
    expect(
      tester.widget<ColorFiltered>(filterFinder).colorFilter,
      ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.2)),
    );

    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: QuarkReaderWarmthFilter(warmth: 0.9, child: Text('Chapter 1')),
      ),
      size: narrowViewport,
    );
    // Applied on the very first frame without any animation ticks.
    expect(
      tester.widget<ColorFiltered>(filterFinder).colorFilter,
      ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.9)),
    );
  });
}
