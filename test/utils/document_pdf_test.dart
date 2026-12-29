import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_quill/flutter_quill.dart' show Document;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/document_pdf.dart';

// cspell:ignore Łódź Привет Ελλάδα Tiếng Việt สวัสดี नमस्ते سلام שלום Bwidth

/// A Quark document as a PDF (#5875).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Uint8List qdoc(List<Map<String, Object?>> ops) =>
      utf8.encode(jsonEncode({'ops': ops}));

  /// The PDF of [document] and what the pdf package printed for each character
  /// no font has.
  Future<({Uint8List? pdf, List<String> missing})> build(
    Document document,
  ) async {
    final missing = <String>[];
    final pdf = await runZoned(
      () => documentPdf(document),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) {
          if (line.startsWith('Unable to find a font')) missing.add(line);
        },
      ),
    );
    return (pdf: pdf, missing: missing);
  }

  test('draws curly quotes, dashes and other alphabets everywhere', () async {
    const text =
        'Café “quotes” – dash … don’t € Łódź Привет Ελλάδα Tiếng Việt '
        '😀 🎉 ❤️ 👍🏽 👩‍👧 ✅ → ½ zero\u200Bwidth';
    final document = documentFromBytes(
      qdoc([
        {'insert': '$text\n'},
        for (final style in ['bold', 'italic'])
          {
            'insert': '$text\n',
            'attributes': {style: true},
          },
        for (final (name, value) in [
          ('header', 1),
          ('header', 2),
          ('list', 'bullet'),
          ('list', 'checked'),
          ('blockquote', true),
          ('code-block', true),
        ]) ...[
          {'insert': text},
          {
            'insert': '\n',
            'attributes': {name: value},
          },
        ],
      ]),
    );
    final (:pdf, :missing) = await build(document);
    expect(ascii.decode(pdf!.sublist(0, 5)), '%PDF-');
    expect(missing, isEmpty);
    expect(await pdfShowsAllOf(document), isTrue);
  });

  test('keeps a line whose line break is bold or italic', () async {
    // Characters no font has: drawing them is what gets them reported.
    final (:missing, pdf: _) = await build(
      documentFromBytes(
        qdoc([
          for (final (text, style) in [
            ('一', 'bold'),
            ('二', 'italic'),
            ('三', 'underline'),
          ])
            {
              'insert': '$text\n',
              'attributes': {style: true},
            },
        ]),
      ),
    );
    expect(missing, [
      for (final text in ['一', '二', '三']) contains(text),
    ]);
  });

  for (final text in ['中文', '日本語', '한국어', 'سلام', 'שלום', 'नमस्ते', 'สวัสดี']) {
    test('knows a PDF does not show $text', () async {
      final document = documentFromBytes(
        qdoc([
          {'insert': 'Dinner with $text 🎉\n'},
        ]),
      );
      expect(await pdfShowsAllOf(document), isFalse);
    });
  }

  test('an empty file is an empty document', () {
    expect(documentFromBytes(Uint8List(0)).toPlainText(), '\n');
  });
}
