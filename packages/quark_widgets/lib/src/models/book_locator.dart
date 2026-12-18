import 'package:flutter/foundation.dart';

/// A place in a book where reading can resume: a chapter, a block in it, and
/// how far into that block.
///
/// It addresses text, not pixels, so it survives a font-size or window change.
/// `QuarkBookView` reports the locator at the top of the screen and jumps to
/// one through its controller.
@immutable
class BookLocator implements Comparable<BookLocator> {
  /// Creates a locator at [block] of [chapter], [offset] characters in.
  const BookLocator({required this.chapter, this.block = 0, this.offset = 0})
    : assert(chapter >= 0, 'chapter cannot be negative'),
      assert(block >= 0, 'block cannot be negative'),
      assert(offset >= 0, 'offset cannot be negative');

  /// The chapter's index in the book's reading order (its spine index).
  final int chapter;

  /// The block's index in the chapter's block stream.
  final int block;

  /// How many of the block's characters lie above the top of the screen.
  ///
  /// The view estimates it from how much of the block is scrolled past, in
  /// proportion to the block's character count; 0 for a block with no text.
  final int offset;

  @override
  int compareTo(BookLocator other) {
    if (chapter != other.chapter) return chapter.compareTo(other.chapter);
    if (block != other.block) return block.compareTo(other.block);
    return offset.compareTo(other.offset);
  }

  @override
  bool operator ==(Object other) =>
      other is BookLocator &&
      other.chapter == chapter &&
      other.block == block &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(chapter, block, offset);

  @override
  String toString() => 'BookLocator($chapter, $block, $offset)';
}
