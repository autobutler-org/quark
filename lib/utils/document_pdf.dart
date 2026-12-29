import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_quill/flutter_quill.dart' show Attribute, Document;
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_quill_to_pdf/flutter_quill_to_pdf.dart';
import 'package:pdf/pdf.dart' show TtfParser;
import 'package:pdf/widgets.dart' as pw;

// cspell:ignore Noto FEFF

/// The document a `.qdoc` file's [bytes] hold. An empty file is an empty
/// document.
Document documentFromBytes(Uint8List bytes) {
  if (bytes.isEmpty) return Document();
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>?;
  final ops = json?['ops'];
  return ops is List ? Document.fromJson(ops) : Document();
}

/// [document] as an A4 PDF, for exporting, printing and sending. Null when it
/// could not be laid out.
///
/// Set in the app's own fonts: the PDF's built-in ones have no curly quotes,
/// dashes or euro sign, and draw a box in their place. Emoji come out in black
/// and white. Characters [pdfShowsAllOf] misses are still boxes.
Future<Uint8List?> documentPdf(Document document) async {
  final fonts = await (_textFonts ??= _loadTextFonts());
  final [regular, bold, italic, boldItalic, more] = fonts.all;
  final fallbacks = [
    more,
    // Big, and few documents need it.
    if (!fonts.show(_drawnCharacters(document)))
      (await (_emojiFont ??= _loadFont('NotoEmoji-Regular.ttf'))).font,
  ];
  final converter = PDFConverter(
    document: _forConverter(document.toDelta()),
    pageFormat: PDFPageFormat.a4,
    fallbacks: fallbacks,
    onRequestFontFamily: (_) => FontFamilyResponse(
      fontNormalV: regular,
      boldFontV: bold,
      italicFontV: italic,
      boldItalicFontV: boldItalic,
      fallbacks: fallbacks,
    ),
    // Headings take theirs from here.
    themeData: pw.ThemeData.withFont(
      base: regular,
      bold: bold,
      italic: italic,
      boldItalic: boldItalic,
    ).copyWith(overflow: pw.TextOverflow.span),
    // ignore: experimental_member_use
    isWeb: kIsWeb,
  );
  final pdf = await converter.createDocument();
  return pdf?.save();
}

/// Whether [documentPdf] can draw every character of [document].
///
/// It has no font for Chinese, Japanese and Korean, whose fonts are too big to
/// carry, or for scripts such as Arabic, Hebrew, Hindi and Thai, which the PDF
/// library does not lay out properly (#5886). Word shows them all.
Future<bool> pdfShowsAllOf(Document document) async {
  final characters = _drawnCharacters(document);
  final fonts = await (_textFonts ??= _loadTextFonts());
  if (fonts.show(characters)) return true;
  final emoji = await (_emojiFont ??= _loadFont('NotoEmoji-Regular.ttf'));
  return fonts.show(characters.difference(emoji.characters));
}

/// Characters that draw nothing themselves, which a font without them would
/// box: joiners, direction marks, the choice between a colored and a plain
/// emoji, and an emoji's skin tone and flag tags.
final _invisible = RegExp(
  '[\u00AD\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF\uFE00-\uFE0F'
  '\u{1F3FB}-\u{1F3FF}\u{E0020}-\u{E007F}]',
  unicode: true,
);

/// [delta] as the converter can take it: without [_invisible] characters, and
/// with no bold or other text style on a line break, where the converter drops
/// the whole line.
Delta _forConverter(Delta delta) {
  final result = Delta();
  for (final op in delta.toList()) {
    final data = op.data;
    if (data is! String) {
      result.insert(data, op.attributes);
      continue;
    }
    final lineStyle = {...?op.attributes}
      ..removeWhere((key, _) => Attribute.inlineKeys.contains(key));
    for (final (i, line)
        in data.replaceAll(_invisible, '').split('\n').indexed) {
      if (i > 0) result.insert('\n', lineStyle.isEmpty ? null : lineStyle);
      if (line.isNotEmpty) result.insert(line, op.attributes);
    }
  }
  return result;
}

/// Every character of [document] that a font has to draw.
Set<int> _drawnCharacters(Document document) => {
  for (final op in document.toDelta().toList())
    if (op.data case final String text)
      ...text
          .replaceAll(_invisible, '')
          .replaceAll(RegExp(r'\s', unicode: true), '')
          .runes,
};

/// A font for a PDF and the characters it has.
typedef _PdfFont = ({pw.Font font, Set<int> characters});

/// The fonts a document's words are set in: Geist's four styles, then one for
/// Greek and the rest of what Geist lacks.
class _TextFonts {
  _TextFonts(List<_PdfFont> fonts)
    : all = [for (final font in fonts) font.font],
      _characters = fonts
          .take(4)
          .map((font) => font.characters)
          .reduce((a, b) => a.intersection(b))
          .union(fonts.last.characters);

  final List<pw.Font> all;

  /// What they show in every style.
  final Set<int> _characters;

  bool show(Set<int> characters) => _characters.containsAll(characters);
}

Future<_TextFonts>? _textFonts;
Future<_PdfFont>? _emojiFont;

Future<_TextFonts> _loadTextFonts() async => _TextFonts([
  for (final name in const [
    'Geist-Regular.ttf',
    'Geist-Bold.ttf',
    'Geist-Italic.ttf',
    'Geist-BoldItalic.ttf',
    'GoRegular.ttf',
  ])
    await _loadFont(name),
]);

Future<_PdfFont> _loadFont(String name) async {
  final data = await rootBundle.load('packages/quark_widgets/fonts/$name');
  return (
    font: pw.Font.ttf(data),
    characters: TtfParser(data).charToGlyphIndexMap.keys.toSet(),
  );
}
