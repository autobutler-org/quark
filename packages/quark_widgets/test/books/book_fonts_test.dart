import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The bundled book fonts (#4854) load on first use, and an italic run uses
/// the italic cut rather than the upright letters slanted.
///
/// A slanted upright keeps the upright's letter widths; a real italic cut
/// has its own. So a line set in italic measures differently from the same
/// line upright only when the italic cut is drawn.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const line = 'The quick brown fox jumps over the lazy dog';

  double width(String family, {FontWeight? weight, bool italic = false}) {
    final painter = TextPainter(
      text: TextSpan(
        text: line,
        style: TextStyle(
          fontFamily: family,
          fontSize: 20,
          fontWeight: weight,
          fontStyle: italic ? FontStyle.italic : FontStyle.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    addTearDown(painter.dispose);
    return painter.width;
  }

  test('an upright face alone draws italics as the same letters', () async {
    // The control: what every book's italics looked like before (#4854).
    await (FontLoader('UprightOnly')..addFont(
          rootBundle.load(
            'packages/quark_widgets/fonts/Newsreader-Regular.ttf',
          ),
        ))
        .load();
    expect(width('UprightOnly', italic: true), width('UprightOnly'));
  });

  for (final font in BookFont.values) {
    test('${font.label} draws italics with its italic cut', () async {
      await BookFonts.load(font);
      expect(
        width(font.fontFamily, italic: true),
        isNot(width(font.fontFamily)),
      );
      expect(
        width(font.fontFamily, weight: FontWeight.w700, italic: true),
        isNot(width(font.fontFamily, weight: FontWeight.w700)),
      );
    });
  }

  test('a font loaded for its name gains its other faces later', () async {
    final font = BookFont.literata;
    final family = font.fontFamily;
    await BookFonts.load(font, regularOnly: true);
    await BookFonts.load(font);
    expect(width(family, italic: true), isNot(width(family)));
    expect(width(family, weight: FontWeight.w700), isNot(width(family)));
  });

  test('each font has a license beside its files', () async {
    for (final font in BookFont.values) {
      final name = font.files.first.split('-').first;
      final license = await rootBundle.loadString(
        'packages/quark_widgets/fonts/OFL-$name.txt',
      );
      expect(license, contains('SIL Open Font License'), reason: font.label);
    }
  });
}
