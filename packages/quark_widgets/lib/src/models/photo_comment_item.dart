import 'package:flutter/foundation.dart';

/// A reaction someone can leave on a photo in a shared album (#4182). The set
/// is small and fixed so it fits on one row of large buttons.
enum PhotoReactionKind {
  /// A heart.
  heart(apiValue: 'heart', emoji: '❤️', label: 'Love'),

  /// A thumbs up.
  thumbsUp(apiValue: 'thumbs_up', emoji: '👍', label: 'Like'),

  /// A smiling face.
  smile(apiValue: 'smile', emoji: '😊', label: 'Smile'),

  /// A surprised face.
  surprised(apiValue: 'surprised', emoji: '😮', label: 'Wow');

  /// Creates a reaction with its wire spelling, its picture and its name.
  const PhotoReactionKind({
    required this.apiValue,
    required this.emoji,
    required this.label,
  });

  /// The spelling the Quark API accepts and returns.
  final String apiValue;

  /// The picture shown on the button.
  final String emoji;

  /// The word shown under the picture and read by a screen reader.
  final String label;

  /// The reaction the API spells [raw], or null for one this app does not
  /// know.
  static PhotoReactionKind? tryParse(Object? raw) {
    for (final kind in values) {
      if (kind.apiValue == raw) return kind;
    }
    return null;
  }
}

/// One comment under a photo in a shared album (#4182).
@immutable
class PhotoCommentEntry {
  /// Creates a comment.
  const PhotoCommentEntry({
    required this.id,
    required this.author,
    required this.text,
    required this.timeLabel,
    this.edited = false,
    this.canEdit = false,
    this.canDelete = false,
  });

  /// The comment's stable ID.
  final int id;

  /// Who wrote it.
  final String author;

  /// What they wrote.
  final String text;

  /// When they wrote it, already written out by the app ("Today, 3:40 PM").
  final String timeLabel;

  /// Whether the author changed the text after posting it.
  final bool edited;

  /// Whether the viewer may change the text: their own comment only.
  final bool canEdit;

  /// Whether the viewer may delete it: their own, or any in an album they own.
  final bool canDelete;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoCommentEntry &&
          other.id == id &&
          other.author == author &&
          other.text == text &&
          other.timeLabel == timeLabel &&
          other.edited == edited &&
          other.canEdit == canEdit &&
          other.canDelete == canDelete;

  @override
  int get hashCode =>
      Object.hash(id, author, text, timeLabel, edited, canEdit, canDelete);
}

/// One person's reaction to a photo in a shared album (#4182).
@immutable
class PhotoReactionEntry {
  /// Creates a reaction by [username].
  const PhotoReactionEntry({required this.username, required this.kind});

  /// Who reacted.
  final String username;

  /// What they reacted with.
  final PhotoReactionKind kind;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoReactionEntry &&
          other.username == username &&
          other.kind == kind;

  @override
  int get hashCode => Object.hash(username, kind);
}
