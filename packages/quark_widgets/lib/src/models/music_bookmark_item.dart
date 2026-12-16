import 'package:flutter/foundation.dart';

/// One bookmark in a long audio file, such as an audiobook: a position the
/// listener marked, with the note they wrote about it, if any.
@immutable
class MusicBookmarkItem {
  /// Creates the bookmark [id] at [position].
  const MusicBookmarkItem({
    required this.id,
    required this.position,
    this.note = '',
  });

  /// What names the bookmark, for keys and for deleting it.
  final int id;

  /// The marked position.
  final Duration position;

  /// What the listener wrote; empty when nothing.
  final String note;

  @override
  bool operator ==(Object other) =>
      other is MusicBookmarkItem &&
      other.id == id &&
      other.position == position &&
      other.note == note;

  @override
  int get hashCode => Object.hash(id, position, note);

  @override
  String toString() => 'MusicBookmarkItem($id, $position, $note)';
}
