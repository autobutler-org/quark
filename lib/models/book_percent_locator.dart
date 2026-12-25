import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A place in a reflowable book known only as a share of the whole book: what
/// KOReader's progress sync leaves in a reading state (#4922).
///
/// KOReader addresses a book in its own engine's terms, which Quark cannot
/// read, so the Quark stores the place as `{"progress":0.4235}`, with
/// `"chapterHint":4` when KOReader also named the chapter it was in. [parse]
/// reads that spelling; [chapterIn] and [blockAt] turn it into the chapter and
/// block the book reader opens at. It lands within a few pages, not on the
/// sentence.
@immutable
class BookPercentLocator {
  /// Creates the place [progress] (0 to 1) of the way through the book, in
  /// the chapter at [chapterHint] when KOReader named one.
  const BookPercentLocator({required this.progress, this.chapterHint});

  /// How far through the whole book the place is, 0 to 1.
  final double progress;

  /// The 0-based chapter KOReader was in, or null when it named none. It
  /// counts chapters KOReader's way, so [chapterIn] trusts it only next to
  /// where [progress] falls.
  final int? chapterHint;

  /// How far into the chapter before it a place lands when [chapterHint] says
  /// the reader has not left that chapter yet.
  static const double endOfChapterShare = 0.95;

  /// Reads [locator], or null when it holds no percentage place: empty,
  /// another reader's spelling, or damaged.
  static BookPercentLocator? parse(String locator) {
    if (locator.isEmpty) return null;
    try {
      final json = jsonDecode(locator);
      if (json is! Map<String, dynamic>) return null;
      final progress = json['progress'];
      final hint = json['chapterHint'];
      if (progress is! num || !progress.isFinite) return null;
      return BookPercentLocator(
        progress: progress.toDouble().clamp(0.0, 1.0),
        chapterHint: hint is int && hint >= 0 ? hint : null,
      );
    } on FormatException {
      return null;
    }
  }

  /// The chapter this place falls in and the share of that chapter before it,
  /// given where each chapter starts ([starts], 0 to 1, ascending).
  ///
  /// [chapterHint] moves the place one chapter at most: forward to that
  /// chapter's start, or back to near the end of the one before. A hint
  /// further away is ignored, because a cover or an unlisted page shifts
  /// KOReader's chapter numbers against Quark's. Null when [starts] is empty.
  ({int chapter, double share})? chapterIn(List<double> starts) =>
      chapterAt(starts, progress, chapterHint: chapterHint);

  /// The chapter [fraction] of the way through a book falls in and the share
  /// of that chapter before it, given where each chapter starts ([starts]),
  /// moved by [chapterHint] as [chapterIn] describes. Null when [starts] is
  /// empty.
  static ({int chapter, double share})? chapterAt(
    List<double> starts,
    double fraction, {
    int? chapterHint,
  }) {
    if (starts.isEmpty) return null;
    final at = fraction.clamp(0.0, 1.0);
    var chapter = 0;
    for (final (index, start) in starts.indexed) {
      if (start <= at) chapter = index;
    }
    if (chapterHint != null && chapterHint < starts.length) {
      if (chapterHint == chapter + 1) return (chapter: chapterHint, share: 0.0);
      if (chapterHint == chapter - 1) {
        return (chapter: chapterHint, share: endOfChapterShare);
      }
    }
    final end = chapter + 1 < starts.length ? starts[chapter + 1] : 1.0;
    final share = end > starts[chapter]
        ? (at - starts[chapter]) / (end - starts[chapter])
        : 0.0;
    return (chapter: chapter, share: share);
  }

  /// The block [share] (0 to 1) of the way through a chapter, measured in the
  /// characters each block holds ([blockCharacters]) so a long paragraph
  /// counts for more than a picture. Blocks are counted evenly when none holds
  /// any characters; 0 for a chapter with no blocks.
  static int blockAt(List<int> blockCharacters, double share) {
    final count = blockCharacters.length;
    if (count == 0) return 0;
    final at = share.clamp(0.0, 1.0);
    final total = blockCharacters.fold<int>(0, (sum, n) => sum + n);
    if (total <= 0) return math.min(count - 1, (at * count).floor());
    final target = at * total;
    var before = 0;
    for (final (index, characters) in blockCharacters.indexed) {
      before += characters;
      if (before > target) return index;
    }
    return count - 1;
  }

  @override
  bool operator ==(Object other) =>
      other is BookPercentLocator &&
      other.progress == progress &&
      other.chapterHint == chapterHint;

  @override
  int get hashCode => Object.hash(progress, chapterHint);

  @override
  String toString() =>
      'BookPercentLocator(progress: $progress, chapterHint: $chapterHint)';
}
