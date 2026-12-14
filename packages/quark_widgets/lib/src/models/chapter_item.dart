import 'package:flutter/foundation.dart';

/// One chapter of a video: where it starts and what it is called.
@immutable
class ChapterItem {
  /// Creates a chapter starting at [start].
  const ChapterItem({required this.start, this.title = ''});

  /// Where the chapter starts.
  final Duration start;

  /// The chapter's name; empty when the file gives none.
  final String title;

  /// The index in [chapters] (in start order) of the chapter playing at
  /// [position]: the last one that has started. -1 before the first.
  static int indexAt(List<ChapterItem> chapters, Duration position) {
    var index = -1;
    for (var i = 0; i < chapters.length; i++) {
      if (chapters[i].start > position) break;
      index = i;
    }
    return index;
  }

  /// [title], or "Chapter n" (counting from 1 at [index]) when it is empty.
  String labelAt(int index) => title.isEmpty ? 'Chapter ${index + 1}' : title;

  @override
  bool operator ==(Object other) =>
      other is ChapterItem && other.start == start && other.title == title;

  @override
  int get hashCode => Object.hash(start, title);

  @override
  String toString() => 'ChapterItem($start, $title)';
}
