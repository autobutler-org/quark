// cspell:ignore nendobj startxref nendstream
import 'dart:convert';
import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';
import 'package:quark/utils/pdf_reader_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Builds a valid PDF 1.4 byte buffer from raw PDF object bodies (1-based).
Uint8List _assemblePdf(List<String> objects, {int rootObject = 1}) {
  final buffer = BytesBuilder(copy: false);
  void writeAscii(String text) => buffer.add(ascii.encode(text));

  writeAscii('%PDF-1.4\n');
  final offsets = <int>[0];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    writeAscii('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefOffset = buffer.length;
  writeAscii('xref\n0 ${objects.length + 1}\n');
  writeAscii('0000000000 65535 f \n');
  for (var i = 1; i <= objects.length; i++) {
    final offset = offsets[i].toString().padLeft(10, '0');
    writeAscii('$offset 00000 n \n');
  }
  writeAscii(
    'trailer\n<< /Size ${objects.length + 1} /Root $rootObject 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return buffer.toBytes();
}

String _streamObject(String body) {
  final length = latin1.encode(body).length;
  return '<< /Length $length >>\nstream\n$body\nendstream';
}

/// Pure-Dart valid 3-page PDF 1.4 fixture with a nested `/Outlines` tree and
/// searchable text streams on every page (#4905).
///
/// Outline structure:
/// - Part One (no destination — heading)
///   - Chapter One -> Page 1
///   - Chapter Two -> Page 2
/// - Appendix -> Page 3
Uint8List buildOutlinedTextPdfBytes() {
  const page1Stream =
      'BT /F1 12 Tf 72 720 Td '
      '(Chapter One: Treasure map on the first page.) Tj ET';
  const page2Stream =
      'BT /F1 12 Tf 72 720 Td '
      '(Chapter Two: Hidden treasure cove details.) Tj ET';
  const page3Stream =
      'BT /F1 12 Tf 72 720 Td '
      '(Appendix: Final notes and treasure index.) Tj ET';

  return _assemblePdf([
    // 1: Catalog
    '<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R >>',
    // 2: Pages
    '<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>',
    // 3: Page 1
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 6 0 R >> >> /Contents 7 0 R >>',
    // 4: Page 2
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 6 0 R >> >> /Contents 8 0 R >>',
    // 5: Page 3
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 6 0 R >> >> /Contents 9 0 R >>',
    // 6: Font
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    // 7-9: Page content streams
    _streamObject(page1Stream),
    _streamObject(page2Stream),
    _streamObject(page3Stream),
    // 10: Outlines root
    '<< /Type /Outlines /First 11 0 R /Last 14 0 R /Count 4 >>',
    // 11: Part One (no destination — plain heading with two children)
    '<< /Title (Part One) /Parent 10 0 R /First 12 0 R /Last 13 0 R '
        '/Next 14 0 R /Count 2 >>',
    // 12: Chapter One -> Page 1 (obj 3)
    '<< /Title (Chapter One) /Parent 11 0 R /Next 13 0 R '
        '/Dest [3 0 R /Fit] >>',
    // 13: Chapter Two -> Page 2 (obj 4)
    '<< /Title (Chapter Two) /Parent 11 0 R /Prev 12 0 R '
        '/Dest [4 0 R /Fit] >>',
    // 14: Appendix -> Page 3 (obj 5)
    '<< /Title (Appendix) /Parent 10 0 R /Prev 11 0 R '
        '/Dest [5 0 R /Fit] >>',
  ]);
}

/// Pure-Dart valid 2-page scanned/image-only PDF 1.4 fixture with no
/// `/Outlines` and no text streams (#4905).
Uint8List buildScannedImageOnlyPdfBytes() {
  const drawImage = 'q 100 0 0 100 72 600 cm /Im1 Do Q';
  return _assemblePdf([
    // 1: Catalog (no /Outlines)
    '<< /Type /Catalog /Pages 2 0 R >>',
    // 2: Pages
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    // 3: Page 1 (image only)
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /XObject << /Im1 5 0 R >> >> /Contents 6 0 R >>',
    // 4: Page 2 (image only)
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /XObject << /Im1 5 0 R >> >> /Contents 7 0 R >>',
    // 5: 1x1 RGB Image XObject
    '<< /Type /XObject /Subtype /Image /Width 1 /Height 1 '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 3 >>\n'
        'stream\nRGB\nendstream',
    // 6-7: Page content streams drawing only the image
    _streamObject(drawImage),
    _streamObject(drawImage),
  ]);
}

/// Pure-Dart parser for fixture PDFs built with [buildOutlinedTextPdfBytes] and
/// [buildScannedImageOnlyPdfBytes], keeping headless `flutter test` runs free
/// of native PDFium binaries while still validating real PDF structure.
class ParsedFixturePdf {
  const ParsedFixturePdf({
    required this.bytes,
    required this.pageTexts,
    required this.outlineNodes,
  });

  /// Raw PDF bytes.
  final Uint8List bytes;

  /// Extracted plain text per 1-based page (empty string for image-only pages).
  final List<String> pageTexts;

  /// Parsed `pdfrx` [PdfOutlineNode] tree from `/Outlines`.
  final List<PdfOutlineNode> outlineNodes;

  /// Number of pages in the fixture PDF.
  int get pageCount => pageTexts.length;

  /// Whether any page contains non-whitespace text.
  bool get hasSearchableText => pageTexts.any((text) => text.trim().isNotEmpty);

  /// Maps [outlineNodes] through production [mapPdfOutline].
  List<BookContentsEntry> get contents => mapPdfOutline(outlineNodes);

  /// Searches [pageTexts] case-insensitively using production
  /// [buildPdfSearchHit], matching `searchPdfDocument`'s contract.
  Future<PdfSearchResultSet> search(
    String query, {
    required bool Function() isCanceled,
  }) async {
    if (isCanceled()) {
      return const PdfSearchResultSet(matches: [], hasSearchableText: true);
    }
    final matches = <PdfSearchMatch>[];
    final lowerQuery = query.toLowerCase();
    for (var i = 0; i < pageTexts.length; i++) {
      if (isCanceled()) {
        return const PdfSearchResultSet(matches: [], hasSearchableText: true);
      }
      final fullText = pageTexts[i];
      if (fullText.trim().isEmpty) continue;
      final lowerText = fullText.toLowerCase();
      var from = 0;
      while (true) {
        final index = lowerText.indexOf(lowerQuery, from);
        if (index < 0) break;
        final end = index + query.length;
        matches.add(
          PdfSearchMatch(
            hit: buildPdfSearchHit(
              pageNumber: i + 1,
              fullText: fullText,
              start: index,
              end: end,
            ),
            pageNumber: i + 1,
            rects: const [PdfRect(72, 732, 160, 720)],
          ),
        );
        from = end;
      }
    }
    return PdfSearchResultSet(
      matches: matches,
      hasSearchableText: hasSearchableText,
    );
  }

  /// Parses raw PDF 1.4 [bytes] produced by the fixture builders.
  static ParsedFixturePdf parse(Uint8List bytes) {
    final text = latin1.decode(bytes);
    if (!text.startsWith('%PDF-1.4') ||
        !text.contains('xref') ||
        !text.trimRight().endsWith('%%EOF')) {
      throw const FormatException('Not a valid PDF 1.4 fixture');
    }
    final objects = <int, String>{};
    for (final match in RegExp(
      r'(\d+)\s+0\s+obj\n([\s\S]*?)\nendobj',
    ).allMatches(text)) {
      objects[int.parse(match.group(1)!)] = match.group(2)!;
    }

    final catalog = objects.values.firstWhere(
      (body) => body.contains('/Type /Catalog'),
    );
    final pagesId = _refAfter(catalog, '/Pages')!;
    final pagesObj = objects[pagesId]!;
    final kidsMatch = RegExp(r'/Kids\s*\[([^\]]+)\]').firstMatch(pagesObj)!;
    final pageIds = [
      for (final m in RegExp(r'(\d+)\s+0\s+R').allMatches(kidsMatch.group(1)!))
        int.parse(m.group(1)!),
    ];
    final pageNumberById = <int, int>{
      for (var i = 0; i < pageIds.length; i++) pageIds[i]: i + 1,
    };

    final pageTexts = <String>[];
    for (final pageId in pageIds) {
      final pageObj = objects[pageId]!;
      final contentId = _refAfter(pageObj, '/Contents');
      final contentObj = contentId == null ? '' : (objects[contentId] ?? '');
      final buffer = StringBuffer();
      for (final bt in RegExp(r'BT([\s\S]*?)ET').allMatches(contentObj)) {
        for (final tj in RegExp(r'\(([^)]*)\)\s*Tj').allMatches(bt.group(1)!)) {
          buffer.write(tj.group(1));
        }
      }
      pageTexts.add(buffer.toString());
    }

    final outlinesId = _refAfter(catalog, '/Outlines');
    final outlineNodes = outlinesId == null
        ? const <PdfOutlineNode>[]
        : _parseOutlineSiblings(
            objects,
            _refAfter(objects[outlinesId]!, '/First'),
            pageNumberById,
          );

    return ParsedFixturePdf(
      bytes: bytes,
      pageTexts: pageTexts,
      outlineNodes: outlineNodes,
    );
  }

  static int? _refAfter(String body, String key) {
    final match = RegExp('$key\\s+(\\d+)\\s+0\\s+R').firstMatch(body);
    return match == null ? null : int.parse(match.group(1)!);
  }

  static List<PdfOutlineNode> _parseOutlineSiblings(
    Map<int, String> objects,
    int? firstId,
    Map<int, int> pageNumberById,
  ) {
    final nodes = <PdfOutlineNode>[];
    var currentId = firstId;
    while (currentId != null) {
      final obj = objects[currentId];
      if (obj == null) break;
      final titleMatch = RegExp(r'/Title\s*\(([^)]*)\)').firstMatch(obj);
      final destMatch = RegExp(r'/Dest\s*\[(\d+)\s+0\s+R').firstMatch(obj);
      final destPage = destMatch == null
          ? null
          : pageNumberById[int.parse(destMatch.group(1)!)];
      final children = _parseOutlineSiblings(
        objects,
        _refAfter(obj, '/First'),
        pageNumberById,
      );
      nodes.add(
        PdfOutlineNode(
          title: titleMatch?.group(1) ?? '',
          dest: destPage == null
              ? null
              : PdfDest(destPage, PdfDestCommand.fit, null),
          children: children,
        ),
      );
      currentId = _refAfter(obj, '/Next');
    }
    return nodes;
  }
}
