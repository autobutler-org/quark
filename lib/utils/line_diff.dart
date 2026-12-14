import 'dart:typed_data';

import 'package:quark_widgets/quark_widgets.dart';

/// The line diff behind a version comparison (#2992): which lines of [before]
/// were removed and which lines of [after] were added, with [context]
/// unchanged lines kept around each change and longer unchanged runs folded
/// into a [TextDiffLine.gap]. Identical texts give an empty list.
///
/// The lines both sides start and end with are matched first, then the rest
/// by a longest common subsequence. That table is bounded by [maxCells]: a
/// middle too large for it is shown as every old line removed and every new
/// line added, which is still a true diff, just not the shortest one.
List<TextDiffLine> lineDiff(
  String before,
  String after, {
  int context = 3,
  int maxCells = 1 << 20,
}) {
  final a = _lines(before);
  final b = _lines(after);
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length;
  var endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  if (start == endA && start == endB) return const [];

  final rows = <TextDiffLine>[
    for (var i = 0; i < start; i++) _same(a, i, i),
    ..._middle(a, b, start, endA, endB, maxCells),
    for (var i = 0; i < a.length - endA; i++) _same(a, endA + i, endB + i),
  ];
  return _fold(rows, context);
}

TextDiffLine _same(List<String> a, int i, int j) => TextDiffLine(
  kind: TextDiffKind.unchanged,
  text: a[i],
  oldNumber: i + 1,
  newNumber: j + 1,
);

TextDiffLine _removed(List<String> a, int i) =>
    TextDiffLine(kind: TextDiffKind.removed, text: a[i], oldNumber: i + 1);

TextDiffLine _added(List<String> b, int j) =>
    TextDiffLine(kind: TextDiffKind.added, text: b[j], newNumber: j + 1);

/// Splits on `\n`, dropping a `\r` before it and the empty line after a
/// final break, so "a\n" and "a" are both one line.
List<String> _lines(String text) {
  if (text.isEmpty) return const [];
  final lines = text.split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  return [
    for (final line in lines)
      line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
  ];
}

/// Diffs `a[start, endA)` against `b[start, endB)`.
Iterable<TextDiffLine> _middle(
  List<String> a,
  List<String> b,
  int start,
  int endA,
  int endB,
  int maxCells,
) sync* {
  final n = endA - start;
  final m = endB - start;
  if ((n + 1) * (m + 1) > maxCells) {
    for (var i = start; i < endA; i++) {
      yield _removed(a, i);
    }
    for (var j = start; j < endB; j++) {
      yield _added(b, j);
    }
    return;
  }
  // lcs[i][j] is the common subsequence length of a[start+i..] and
  // b[start+j..], laid out row by row.
  final width = m + 1;
  final lcs = Uint32List((n + 1) * width);
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      lcs[i * width + j] = a[start + i] == b[start + j]
          ? lcs[(i + 1) * width + j + 1] + 1
          : _max(lcs[(i + 1) * width + j], lcs[i * width + j + 1]);
    }
  }
  var i = 0;
  var j = 0;
  while (i < n || j < m) {
    if (i < n && j < m && a[start + i] == b[start + j]) {
      yield _same(a, start + i++, start + j++);
    } else if (i < n &&
        (j == m || lcs[(i + 1) * width + j] >= lcs[i * width + j + 1])) {
      // Removals come before additions, so a changed line reads old, new.
      yield _removed(a, start + i++);
    } else {
      yield _added(b, start + j++);
    }
  }
}

int _max(int x, int y) => x > y ? x : y;

/// Keeps [context] unchanged rows on either side of a change and replaces
/// each longer unchanged run with one gap.
List<TextDiffLine> _fold(List<TextDiffLine> rows, int context) {
  final keep = List<bool>.filled(rows.length, false);
  for (var i = 0; i < rows.length; i++) {
    if (rows[i].kind == TextDiffKind.unchanged) continue;
    final from = i - context < 0 ? 0 : i - context;
    final to = i + context >= rows.length ? rows.length - 1 : i + context;
    for (var k = from; k <= to; k++) {
      keep[k] = true;
    }
  }
  final folded = <TextDiffLine>[];
  var hidden = 0;
  for (var i = 0; i < rows.length; i++) {
    if (keep[i]) {
      if (hidden > 0) folded.add(TextDiffLine.gap(hidden));
      hidden = 0;
      folded.add(rows[i]);
    } else {
      hidden++;
    }
  }
  if (hidden > 0) folded.add(TextDiffLine.gap(hidden));
  return folded;
}
