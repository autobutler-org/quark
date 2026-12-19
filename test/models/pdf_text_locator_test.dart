import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_text_locator.dart';

/// Where a PDF highlight sits (#4906): its page, character offset into
/// pdfrx's page text, and the rectangles to draw, inside the Quark's
/// 512-byte locator.
void main() {
  test('round-trips page, offset and rectangles', () {
    const locator = PdfTextLocator(
      page: 3,
      offset: 120,
      rects: [Rect.fromLTRB(0.1, 0.2, 0.9, 0.23)],
    );
    expect(
      locator.encode(),
      '{"page":3,"char":120,"rects":[[0.1,0.2,0.9,0.23]]}',
    );
    expect(PdfTextLocator.parse(locator.encode()), locator);
  });

  test('an end locator without rectangles spells none', () {
    const end = PdfTextLocator(page: 3, offset: 180);
    expect(end.encode(), '{"page":3,"char":180}');
    expect(PdfTextLocator.parse(end.encode()), end);
  });

  test('the PDF reader place reads it as its page, at the first line', () {
    const locator = PdfTextLocator(
      page: 7,
      offset: 4,
      rects: [Rect.fromLTRB(0.1, 0.5, 0.9, 0.52)],
    );
    expect(PdfLocator.parse(locator.encode())?.page, 7);
    expect(locator.place, const PdfLocator(page: 7, offset: 0.5));
  });

  test('rounds rectangles to a ten-thousandth of the page', () {
    const locator = PdfTextLocator(
      page: 1,
      offset: 0,
      rects: [Rect.fromLTRB(0.123456, 0.2, 0.987654, 0.25)],
    );
    expect(
      PdfTextLocator.parse(locator.encode())!.rects.single,
      const Rect.fromLTRB(0.1235, 0.2, 0.9877, 0.25),
    );
  });

  test('a long highlight still fits the Quark locator limit', () {
    final rects = [
      for (var line = 0; line < 60; line++)
        Rect.fromLTRB(
          0.1234,
          0.05 + line * 0.015,
          0.8765,
          0.0612 + line * 0.015,
        ),
    ];
    final encoded = PdfTextLocator(
      page: 12,
      offset: 900,
      rects: rects,
    ).encode();
    expect(utf8.encode(encoded).length, lessThanOrEqualTo(512));
    final back = PdfTextLocator.parse(encoded)!;
    // Lines that do not fit fold into one block covering the rest.
    expect(back.rects.first, rects.first);
    expect(back.rects.last.bottom, closeTo(rects.last.bottom, 0.0001));
  });

  test('reads nothing from another reader or damaged JSON', () {
    for (final raw in [
      '',
      'not json',
      '{"chapter":1,"block":0,"offset":3}',
      '{"page":0,"char":1}',
      '{"page":2,"char":-1}',
      '{"page":2,"y":0.4}',
    ]) {
      expect(PdfTextLocator.parse(raw), isNull, reason: raw);
    }
  });

  test('orders by page, then character', () {
    const a = PdfTextLocator(page: 2, offset: 50);
    const b = PdfTextLocator(page: 2, offset: 60);
    const c = PdfTextLocator(page: 3, offset: 0);
    expect(a.compareTo(b), lessThan(0));
    expect(c.compareTo(b), greaterThan(0));
  });

  group('mergePdfLineRects', () {
    test('joins fragments on one line and keeps lines apart', () {
      expect(
        mergePdfLineRects(const [
          Rect.fromLTRB(0.1, 0.2, 0.3, 0.22),
          Rect.fromLTRB(0.31, 0.201, 0.6, 0.221),
          Rect.fromLTRB(0.1, 0.24, 0.5, 0.26),
        ]),
        const [
          Rect.fromLTRB(0.1, 0.2, 0.6, 0.221),
          Rect.fromLTRB(0.1, 0.24, 0.5, 0.26),
        ],
      );
    });
  });
}
