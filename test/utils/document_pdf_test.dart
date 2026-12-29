import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/document_pdf.dart';

// cspell:ignore Łódź Привет Ελλάδα

/// A Quark document as a PDF (#5875).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Uint8List qdoc(List<Map<String, Object?>> ops) =>
      utf8.encode(jsonEncode({'ops': ops}));

  test('draws curly quotes, dashes and other alphabets everywhere', () async {
    const text = 'Café “quotes” – dash … don’t € Łódź Привет Ελλάδα';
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
    // The pdf package prints a line for each character no font has.
    final missing = <String>[];
    final pdf = await runZoned(
      () => documentPdf(document),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) {
          if (line.startsWith('Unable to find a font')) missing.add(line);
        },
      ),
    );
    expect(ascii.decode(pdf!.sublist(0, 5)), '%PDF-');
    expect(missing, isEmpty);
  });

  test('an empty file is an empty document', () {
    expect(documentFromBytes(Uint8List(0)).toPlainText(), '\n');
  });
}
