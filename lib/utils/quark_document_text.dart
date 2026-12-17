import 'dart:convert';

import 'package:data_table/data_table.dart';
import 'package:flutter_quill/flutter_quill.dart' show Document;
import 'package:quark/utils/file_kind.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        QuarkDocument,
        QuarkDocumentBlock,
        QuarkDocumentHeading,
        QuarkDocumentImage,
        QuarkDocumentListItem,
        QuarkDocumentOmitted,
        QuarkDocumentPageBreak,
        QuarkDocumentParagraph,
        QuarkDocumentRun,
        QuarkDocumentSceneBreak,
        QuarkDocumentTable;

/// The words of a Quark document as lines a text diff can compare (#4715),
/// or null when [kind] is not one of the Quark's own formats.
///
/// - `.qdoc`: the document's text, one line per paragraph.
/// - `.qsheet`: a `Sheet: <name>` line per tab, then one line per row, its
///   cells joined by ` | `. Empty cells at the end of a row and empty rows at
///   the end of a sheet are left out, so an untouched blank grid reads as
///   nothing.
/// - `.qslide`: a `Slide <n>` line per slide, then the text of each text box
///   and table on it (inside groups too) and a `Notes:` line for its speaker
///   notes.
///
/// Throws a [FormatException] on bytes that are not a document of that kind.
String? quarkDocumentText(FileKind kind, List<int> bytes) {
  final source = utf8.decode(bytes, allowMalformed: true);
  return switch (kind) {
    FileKind.qdoc => _qdocText(source),
    FileKind.qsheet => _qsheetText(source),
    FileKind.qslide => _qslideText(source),
    _ => null,
  };
}

String _qdocText(String source) {
  if (source.trim().isEmpty) return '';
  final root = jsonDecode(source);
  final ops = root is Map<String, dynamic> ? root['ops'] : null;
  return ops is List ? Document.fromJson(ops).toPlainText() : '';
}

String _qsheetText(String source) {
  if (source.trim().isEmpty) return '';
  final root = jsonDecode(source);
  final tabs = root is Map<String, dynamic> ? root['tabs'] : null;
  final lines = <String>[];
  for (final tab in tabs is List ? tabs : const []) {
    if (tab is! Map<String, dynamic>) continue;
    lines.add('Sheet: ${tab['name'] ?? 'Sheet'}');
    final table = DataTable.fromJson(
      tab['data'] as Map<String, dynamic>? ?? const {},
    );
    final rows = [
      for (final row in table.rows)
        _trimEnd([for (final cell in row.cells) cell.value], '').join(' | '),
    ];
    lines.addAll(_trimEnd(rows, ''));
  }
  return lines.join('\n');
}

String _qslideText(String source) =>
    presentationText(QslideCodec.decode(source));

/// The words of [presentation] as lines a text diff can compare: a
/// `Slide <n>` line per slide, then the text of each text box and table on
/// it (inside groups too) and a `Notes:` line for its speaker notes. A
/// `.qslide` and a PowerPoint file the Quark converted read alike (#4738).
String presentationText(Presentation presentation) {
  final lines = <String>[];
  for (var i = 0; i < presentation.slides.length; i++) {
    final slide = presentation.slides[i];
    lines.add('Slide ${i + 1}');
    void addText(SlideElement element) {
      switch (element) {
        case TextBox(:final plainText) || TableElement(:final plainText):
          if (plainText.trim().isNotEmpty) lines.add(plainText);
        case GroupElement(:final children):
          children.forEach(addText);
        default:
          break;
      }
    }

    slide.elements.forEach(addText);
    if (slide.notes.trim().isNotEmpty) lines.add('Notes: ${slide.notes}');
  }
  return lines.join('\n');
}

/// The words of a word-processing document the Quark read (#4738) as lines
/// a text diff can compare: a line per heading, paragraph and list item (the
/// item's marker first), a line per table row with its cells joined by
/// ` | `, and a picture as `[Image: <alt>]`. Page breaks add nothing.
String documentText(QuarkDocument document) {
  final lines = <String>[];
  for (final block in document.blocks) {
    _blockLines(block, lines);
  }
  return lines.join('\n');
}

void _blockLines(QuarkDocumentBlock block, List<String> lines) {
  String text(List<QuarkDocumentRun> runs) => runs.map((r) => r.text).join();
  switch (block) {
    case QuarkDocumentParagraph(:final runs) ||
        QuarkDocumentHeading(:final runs):
      lines.add(text(runs));
    case QuarkDocumentListItem(:final marker, :final runs):
      lines.add('$marker ${text(runs)}');
    case QuarkDocumentTable(:final rows):
      for (final row in rows) {
        lines.add(
          [
            for (final cell in row.cells)
              [
                for (final inner in cell.blocks) _cellText(inner),
              ].where((t) => t.isNotEmpty).join(' '),
          ].join(' | '),
        );
      }
    case QuarkDocumentImage(:final alt):
      lines.add(alt.isEmpty ? '[Image]' : '[Image: $alt]');
    case QuarkDocumentOmitted(:final what):
      lines.add('[$what not shown]');
    case QuarkDocumentPageBreak() || QuarkDocumentSceneBreak():
      break;
  }
}

/// A table cell's block as one line.
String _cellText(QuarkDocumentBlock block) {
  final lines = <String>[];
  _blockLines(block, lines);
  return lines.join(' ');
}

/// [values] without the run of [empty] at its end.
List<String> _trimEnd(List<String> values, String empty) {
  var end = values.length;
  while (end > 0 && values[end - 1] == empty) {
    end--;
  }
  return values.sublist(0, end);
}
