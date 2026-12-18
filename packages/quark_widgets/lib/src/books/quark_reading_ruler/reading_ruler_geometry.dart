import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../../models/reading_ruler.dart';

/// A contiguous index range `[start, end)` of lines that share one horizontal
/// column (one page of a two-page spread, or the whole single-page surface).
typedef RulerColumnSpan = ({int start, int end, double? left, double? right});

/// Splits [lines] into contiguous horizontal columns.
List<RulerColumnSpan> rulerColumnsFor(List<ReadingRulerLine> lines) {
  if (lines.isEmpty) return const [];
  final spans = <RulerColumnSpan>[];
  var start = 0;
  for (var i = 1; i < lines.length; i++) {
    if (!lines[i].sameColumnAs(lines[start])) {
      spans.add((
        start: start,
        end: i,
        left: lines[start].left,
        right: lines[start].right,
      ));
      start = i;
    }
  }
  spans.add((
    start: start,
    end: lines.length,
    left: lines[start].left,
    right: lines[start].right,
  ));
  return spans;
}

/// Clamps [index] to a valid band start line within its column for a ruler of
/// [heightLines] rendered lines.
int clampRulerIndex(List<ReadingRulerLine> lines, int index, int heightLines) {
  if (lines.isEmpty) return 0;
  final clamped = index.clamp(0, lines.length - 1);
  final spans = rulerColumnsFor(lines);
  for (final span in spans) {
    if (clamped >= span.start && clamped < span.end) {
      final maxStart = math.max(span.start, span.end - heightLines);
      return clamped.clamp(span.start, maxStart);
    }
  }
  return clamped;
}

/// Returns the next valid band start index one line step down, crossing from
/// the left page to the right page in a two-page spread, or `null` when the
/// band already covers the final line on the screen.
int? nextRulerIndex(
  List<ReadingRulerLine> lines,
  int activeIndex,
  int heightLines,
) {
  if (lines.isEmpty) return null;
  final current = clampRulerIndex(lines, activeIndex, heightLines);
  final spans = rulerColumnsFor(lines);
  for (var c = 0; c < spans.length; c++) {
    final span = spans[c];
    if (current >= span.start && current < span.end) {
      final maxStart = math.max(span.start, span.end - heightLines);
      if (current < maxStart) return current + 1;
      if (c + 1 < spans.length) return spans[c + 1].start;
      return null;
    }
  }
  return null;
}

/// Returns the previous valid band start index one line step up, crossing back
/// to the bottom of the left page in a two-page spread, or `null` when the
/// band is already at the first line.
int? previousRulerIndex(
  List<ReadingRulerLine> lines,
  int activeIndex,
  int heightLines,
) {
  if (lines.isEmpty) return null;
  final current = clampRulerIndex(lines, activeIndex, heightLines);
  final spans = rulerColumnsFor(lines);
  for (var c = 0; c < spans.length; c++) {
    final span = spans[c];
    if (current >= span.start && current < span.end) {
      if (current > span.start) return current - 1;
      if (c > 0) {
        final prev = spans[c - 1];
        return math.max(prev.start, prev.end - heightLines);
      }
      return null;
    }
  }
  return null;
}

/// Computes the band's snapped [Rect] for [activeIndex] covering [heightLines]
/// rendered lines inside a viewport of [viewportWidth] by [viewportHeight].
Rect? rulerBandRect({
  required List<ReadingRulerLine> lines,
  required int activeIndex,
  required int heightLines,
  required double viewportWidth,
  required double viewportHeight,
}) {
  if (lines.isEmpty) return null;
  final start = clampRulerIndex(lines, activeIndex, heightLines);
  final spans = rulerColumnsFor(lines);
  late RulerColumnSpan activeSpan;
  for (final span in spans) {
    if (start >= span.start && start < span.end) {
      activeSpan = span;
      break;
    }
  }
  final end = math.min(activeSpan.end - 1, start + heightLines - 1);
  final first = lines[start];
  final last = lines[end];
  final covered = end - start + 1;
  final top = first.top;
  final double bottom;
  if (covered == heightLines) {
    bottom = last.bottom;
  } else {
    final avgHeight = (last.bottom - first.top) / covered;
    bottom = math.min(
      viewportHeight,
      math.max(last.bottom, top + avgHeight * heightLines),
    );
  }
  final left = first.left ?? 0.0;
  final right = first.right ?? viewportWidth;
  return Rect.fromLTRB(left, top, right, bottom);
}

/// Finds the valid band start index whose top is nearest to [targetTop],
/// optionally selecting the column containing [targetX] on a two-page spread.
int nearestRulerIndex({
  required List<ReadingRulerLine> lines,
  required double targetTop,
  required int heightLines,
  required int fallbackIndex,
  double? targetX,
  double viewportWidth = 0,
}) {
  if (lines.isEmpty) return 0;
  final spans = rulerColumnsFor(lines);
  RulerColumnSpan? span;
  if (targetX != null && spans.length > 1) {
    for (final candidate in spans) {
      final left = candidate.left ?? 0.0;
      final right = candidate.right ?? viewportWidth;
      if (targetX >= left && targetX <= right) {
        span = candidate;
        break;
      }
    }
  }
  if (span == null) {
    final clamped = clampRulerIndex(lines, fallbackIndex, heightLines);
    for (final candidate in spans) {
      if (clamped >= candidate.start && clamped < candidate.end) {
        span = candidate;
        break;
      }
    }
  }
  span ??= spans.first;
  final maxStart = math.max(span.start, span.end - heightLines);
  var best = span.start;
  var bestDistance = (lines[best].top - targetTop).abs();
  for (var i = span.start + 1; i <= maxStart; i++) {
    final dist = (lines[i].top - targetTop).abs();
    if (dist < bestDistance) {
      bestDistance = dist;
      best = i;
    }
  }
  return best;
}
