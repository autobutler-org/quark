import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_quill/flutter_quill.dart' show Document;
import 'package:flutter_quill_to_pdf/flutter_quill_to_pdf.dart';
import 'package:pdf/widgets.dart' as pw;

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
/// dashes or euro sign, and draw a box in their place.
Future<Uint8List?> documentPdf(Document document) async {
  final fonts = await (_fonts ??= _loadFonts());
  final converter = PDFConverter(
    document: document.toDelta(),
    pageFormat: PDFPageFormat.a4,
    fallbacks: fonts.fallbacks,
    onRequestFontFamily: (_) => fonts,
    // Headings take theirs from here.
    themeData: pw.ThemeData.withFont(
      base: fonts.fontNormalV,
      bold: fonts.boldFontV,
      italic: fonts.italicFontV,
      boldItalic: fonts.boldItalicFontV,
    ).copyWith(overflow: pw.TextOverflow.span),
    // ignore: experimental_member_use
    isWeb: kIsWeb,
  );
  final pdf = await converter.createDocument();
  return pdf?.save();
}

Future<FontFamilyResponse>? _fonts;

Future<FontFamilyResponse> _loadFonts() async {
  Future<pw.Font> font(String name) async =>
      pw.Font.ttf(await rootBundle.load('packages/quark_widgets/fonts/$name'));
  return FontFamilyResponse(
    fontNormalV: await font('Geist-Regular.ttf'),
    boldFontV: await font('Geist-Bold.ttf'),
    italicFontV: await font('Geist-Italic.ttf'),
    boldItalicFontV: await font('Geist-BoldItalic.ttf'),
    // Greek and the rest of what Geist lacks.
    fallbacks: [await font('GoRegular.ttf')],
  );
}
