import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The font control: one button per font, its name drawn in that font, the
/// chosen one filled and checked, each calling back with its font.
void main() {
  late List<BookFont> picked;

  setUp(() => picked = []);

  Widget control(BookFont selected) => SingleChildScrollView(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderFontControl(
      fonts: BookFont.values,
      selected: selected,
      onChanged: picked.add,
    ),
  );

  testBothViewports('each button calls back with its font', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(BookFont.newsreader), size: size);
    for (final font in BookFont.values) {
      final button = find.byKey(ValueKey('reader_font_${font.name}'));
      await tester.ensureVisible(button);
      await tester.tap(button);
    }
    expect(picked, BookFont.values);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills and checks the chosen font', (tester) async {
    await pumpAt(tester, control(BookFont.openDyslexic));
    expect(
      tester.widget(find.byKey(const ValueKey('reader_font_openDyslexic'))),
      isA<FilledButton>(),
    );
    expect(find.byType(FilledButton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader_font_openDyslexic')),
        matching: find.byIcon(QuarkIcons.check),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('reader_font_openDyslexic')),
      ),
      matchesSemantics(
        isSelected: true,
        hasSelectedState: true,
        isButton: true,
        hasTapAction: true,
        label: 'OpenDyslexic. Made for readers with dyslexia',
      ),
    );
  });

  testWidgets('draws each name in its own font', (tester) async {
    await pumpAt(tester, control(BookFont.newsreader));
    for (final font in BookFont.values) {
      final name = tester.widget<Text>(find.text(font.label));
      expect(name.style?.fontFamily, font.fontFamily);
    }
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(BookFont.literata), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together', (tester, size) async {
    await pumpAt(tester, control(BookFont.literata), size: size);
    await expectHoldsTogether(tester, size);
  });
}
