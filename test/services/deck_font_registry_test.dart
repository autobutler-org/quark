import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/deck_font_registry.dart';
import 'package:quark_slides/quark_slides.dart';

// cspell:words Lato

/// Registering the fonts a presentation carries (#3657).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const regular = DeckFont(family: 'Lato', source: 'm/Lato-Regular.ttf');
  const bold = DeckFont(family: 'Lato', bold: true, source: '/m/Lato-Bold.ttf');
  const other = DeckFont(family: 'Montserrat', source: 'm/Montserrat.ttf');

  late List<String> fetched;
  late Map<String, List<Uint8List>> loaded;

  DeckFontRegistry registry({Set<String> failing = const {}}) =>
      DeckFontRegistry(
        download: (path, {serial}) async {
          fetched.add('$serial:$path');
          if (failing.contains(path)) throw Exception('gone');
          return Uint8List.fromList(path.codeUnits);
        },
        load: (family, files) async => loaded[family] = files,
      );

  setUp(() {
    fetched = [];
    loaded = {};
  });

  test('registers each family with all of its styles', () async {
    await registry().register(const [regular, bold, other], serial: 'usb1');
    expect(fetched, [
      'usb1:m/Lato-Regular.ttf',
      'usb1:m/Lato-Bold.ttf',
      'usb1:m/Montserrat.ttf',
    ]);
    expect(loaded.keys, ['Lato', 'Montserrat']);
    expect(String.fromCharCodes(loaded['Lato']![1]), 'm/Lato-Bold.ttf');
  });

  test('a font is fetched once however often the deck opens', () async {
    final fonts = registry();
    await fonts.register(const [regular]);
    await fonts.register(const [regular, bold]);
    expect(fetched, ['null:m/Lato-Regular.ttf', 'null:m/Lato-Bold.ttf']);
  });

  test(
    'a font that cannot be fetched is skipped, and tried again later',
    () async {
      final fonts = registry(failing: {'m/Lato-Regular.ttf'});
      await fonts.register(const [regular, other]);
      expect(loaded.keys, ['Montserrat']);
      await fonts.register(const [regular]);
      expect(
        fetched.where((f) => f.endsWith('Lato-Regular.ttf')),
        hasLength(2),
      );
    },
  );

  test('a font the engine refuses does not fail the deck', () async {
    final fonts = DeckFontRegistry(
      download: (path, {serial}) async => Uint8List(4),
      load: (family, files) async => throw Exception('not a font'),
    );
    await expectLater(fonts.register(const [regular]), completes);
  });

  // The default loader hands the bytes to the engine's FontLoader: text in
  // the family no longer draws in the test font every unknown family falls
  // back to.
  test('the default loader registers the family with the engine', () async {
    const family = 'Deck Font Registry Test';
    double width() {
      final painter = TextPainter(
        text: const TextSpan(
          text: 'Illuminate',
          style: TextStyle(fontFamily: family, fontSize: 20),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      return painter.width;
    }

    final before = width();
    final font = File('packages/quark_widgets/fonts/Geist-Regular.ttf');
    await DeckFontRegistry(
      download: (path, {serial}) => font.readAsBytes(),
    ).register(const [DeckFont(family: family, source: 'm/Geist.ttf')]);
    expect(width(), isNot(before));
  });
}
