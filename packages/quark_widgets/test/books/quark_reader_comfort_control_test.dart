import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Comfort section of the book reader's Aa panel (#4913): reading ruler
/// switch, style, line height, palette-derived colors, and strength choices.
void main() {
  final toggle = find.byKey(const ValueKey('reader_ruler'));
  final tinted = find.byKey(const ValueKey('reader_ruler_style_tinted'));
  final dimmed = find.byKey(const ValueKey('reader_ruler_style_dimmed'));

  testBothViewports('hides ruler options while the switch is off', (
    tester,
    size,
  ) async {
    final changes = <ReadingRulerSettings>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderComfortControl(
          settings: ReadingRulerSettings.off,
          onChanged: changes.add,
        ),
      ),
      size: size,
    );
    expect(find.text('Comfort'), findsOneWidget);
    expect(find.text('Reading ruler'), findsOneWidget);
    expect(tinted, findsNothing);
    expect(dimmed, findsNothing);

    await tester.tap(toggle);
    await tester.pump();
    expect(changes, [const ReadingRulerSettings(enabled: true)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports style, height, color, and strength changes', (
    tester,
  ) async {
    final changes = <ReadingRulerSettings>[];
    const initial = ReadingRulerSettings(enabled: true);
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderComfortControl(
          settings: initial,
          palette: QuarkReaderPalettes.standard.sepia,
          onChanged: changes.add,
        ),
      ),
    );

    await tester.tap(dimmed);
    await tester.tap(find.byKey(const ValueKey('reader_ruler_lines_3')));
    await tester.tap(find.byKey(const ValueKey('reader_ruler_color_blue')));
    await tester.tap(
      find.byKey(const ValueKey('reader_ruler_strength_strong')),
    );
    await tester.pump();

    expect(changes, [
      initial.copyWith(style: ReadingRulerStyle.dimmed),
      initial.copyWith(lines: 3),
      initial.copyWith(color: ReadingRulerColor.blue),
      initial.copyWith(strength: ReadingRulerStrength.strong),
    ]);
  });

  testWidgets('emits every documented key when enabled', (tester) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderComfortControl(
          settings: const ReadingRulerSettings(enabled: true),
          onChanged: (_) {},
        ),
      ),
    );
    expect(toggle, findsOneWidget);
    for (final style in ReadingRulerStyle.values) {
      expect(
        find.byKey(ValueKey('reader_ruler_style_${style.name}')),
        findsOneWidget,
      );
    }
    for (final lines in ReadingRulerSettings.lineChoices) {
      expect(find.byKey(ValueKey('reader_ruler_lines_$lines')), findsOneWidget);
    }
    for (final color in ReadingRulerColor.values) {
      expect(
        find.byKey(ValueKey('reader_ruler_color_${color.name}')),
        findsOneWidget,
      );
    }
    for (final strength in ReadingRulerStrength.values) {
      expect(
        find.byKey(ValueKey('reader_ruler_strength_${strength.name}')),
        findsOneWidget,
      );
    }
  });

  for (final (label, brightness) in [
    ('dark', Brightness.dark),
    ('light', Brightness.light),
  ]) {
    testWidgets('$label: renders cleanly with theme tokens', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderComfortControl(
            settings: const ReadingRulerSettings(enabled: true),
            onChanged: (_) {},
          ),
        ),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testTextScales('holds together and meets tap target guidelines', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderComfortControl(
          settings: const ReadingRulerSettings(enabled: true),
          palette: QuarkReaderPalettes.standard.paper,
          onChanged: (_) {},
        ),
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
