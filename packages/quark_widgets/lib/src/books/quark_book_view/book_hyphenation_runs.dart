import 'package:material_ui/material_ui.dart';

import '../../document_view/quark_document.dart';
import '../../models/book_hyphenation.dart';

/// Unicode soft hyphen (`U+00AD`), inserted only at layout and paint time.
const String bookHyphenationSoftHyphen = '\u00AD';

/// UTF-16 code unit for [bookHyphenationSoftHyphen].
const int bookHyphenationSoftHyphenCodeUnit = 0x00AD;

/// One run paired with its layout-time display text and the sorted canonical
/// local UTF-16 offsets inside [run] where [bookHyphenationSoftHyphen] was
/// inserted.
class BookHyphenatedRun {
  /// Creates a layout-time run pairing.
  const BookHyphenatedRun({
    required this.run,
    required this.displayText,
    this.insertedOffsets = const [],
  });

  /// The unmodified canonical source run.
  final QuarkDocumentRun run;

  /// The text drawn for [run], carrying any layout-time soft hyphens.
  final String displayText;

  /// Sorted canonical local UTF-16 offsets within [run] where a soft hyphen
  /// was inserted (`0 < offset <= run.text.length`).
  final List<int> insertedOffsets;
}

/// Computes canonical UTF-16 break offsets across [runs] for [hyphenator] when
/// automatic hyphenation applies (justified prose, never headings, links, or
/// inline code).
///
/// Adjacent non-code, non-link runs are concatenated before calling
/// [BookHyphenator.breakOffsets] so words split across styled spans (such as
/// an italic prefix) hyphenate as one word.
List<int> bookHyphenateBlockBreakOffsets({
  required List<QuarkDocumentRun> runs,
  required BookHyphenator? hyphenator,
  required TextAlign textAlign,
  bool isHeading = false,
}) {
  if (hyphenator == null ||
      textAlign != TextAlign.justify ||
      isHeading ||
      runs.isEmpty) {
    return const [];
  }

  final breaks = <int>[];
  var cursor = 0;
  var i = 0;
  while (i < runs.length) {
    final run = runs[i];
    if (run.code || run.isLink) {
      cursor += run.text.length;
      i++;
      continue;
    }

    final segStart = cursor;
    final buf = StringBuffer();
    while (i < runs.length && !runs[i].code && !runs[i].isLink) {
      buf.write(runs[i].text);
      cursor += runs[i].text.length;
      i++;
    }
    final segText = buf.toString();
    if (segText.length < 5) continue;

    for (final offset in hyphenator.breakOffsets(segText)) {
      if (offset > 0 && offset < segText.length) {
        breaks.add(segStart + offset);
      }
    }
  }
  return breaks.isEmpty ? const [] : List<int>.unmodifiable(breaks);
}

/// Slices a full block's [blockBreaks] to the half-open canonical slice
/// `[startOffset, endOffset)`, returning offsets relative to [startOffset].
List<int> sliceBookHyphenBreakOffsets(
  List<int> blockBreaks,
  int startOffset,
  int endOffset,
) {
  if (blockBreaks.isEmpty || endOffset <= startOffset) return const [];
  final result = <int>[];
  for (final offset in blockBreaks) {
    if (offset <= startOffset) continue;
    if (offset >= endOffset) break;
    result.add(offset - startOffset);
  }
  return result.isEmpty ? const [] : List<int>.unmodifiable(result);
}

/// Distributes canonical [breakOffsets] across [runs] without mutating any
/// [QuarkDocumentRun], inserting [bookHyphenationSoftHyphen] into each
/// affected run's [BookHyphenatedRun.displayText].
List<BookHyphenatedRun> bookApplyHyphenBreaks(
  List<QuarkDocumentRun> runs,
  List<int> breakOffsets,
) {
  if (runs.isEmpty) return const [];
  if (breakOffsets.isEmpty) {
    return [
      for (final run in runs)
        BookHyphenatedRun(run: run, displayText: run.text),
    ];
  }

  final totalLength = runs.fold<int>(0, (sum, r) => sum + r.text.length);
  final result = <BookHyphenatedRun>[];
  var cursor = 0;
  var breakIdx = 0;

  for (final run in runs) {
    final len = run.text.length;
    final runStart = cursor;
    final runEnd = cursor + len;
    cursor = runEnd;

    while (breakIdx < breakOffsets.length &&
        breakOffsets[breakIdx] <= runStart) {
      breakIdx++;
    }

    if (len == 0 || run.code || run.isLink) {
      result.add(BookHyphenatedRun(run: run, displayText: run.text));
      continue;
    }

    final localOffsets = <int>[];
    while (breakIdx < breakOffsets.length) {
      final b = breakOffsets[breakIdx];
      if (b > runEnd) break;
      // Place a boundary break between two eligible runs at the end of the
      // preceding run so a line break there inherits the preceding run's style
      // and maps cleanly to the next run's canonical start.
      if (b < totalLength && b > runStart) {
        final local = b - runStart;
        if (localOffsets.isEmpty || localOffsets.last != local) {
          localOffsets.add(local);
        }
      }
      breakIdx++;
    }

    if (localOffsets.isEmpty) {
      result.add(BookHyphenatedRun(run: run, displayText: run.text));
      continue;
    }

    final buf = StringBuffer();
    var pos = 0;
    for (final local in localOffsets) {
      buf.write(run.text.substring(pos, local));
      buf.write(bookHyphenationSoftHyphen);
      pos = local;
    }
    buf.write(run.text.substring(pos));
    result.add(
      BookHyphenatedRun(
        run: run,
        displayText: buf.toString(),
        insertedOffsets: localOffsets,
      ),
    );
  }
  return result;
}
