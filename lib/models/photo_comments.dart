import 'package:quark_widgets/quark_widgets.dart';

/// One comment under a photo in a shared album, as
/// `/api/v0/albums/{id}/items/{itemId}/comments` sends it (#4182).
class PhotoComment {
  /// Creates a comment.
  const PhotoComment({
    required this.id,
    required this.username,
    required this.text,
    required this.createdAt,
    this.editedAt,
    this.canEdit = false,
    this.canDelete = false,
  });

  /// The comment's ID.
  final int id;

  /// Who wrote it.
  final String username;

  /// What they wrote.
  final String text;

  /// When they wrote it.
  final DateTime createdAt;

  /// When they last changed it, or null if never.
  final DateTime? editedAt;

  /// Whether this account may change the text: its own comment only.
  final bool canEdit;

  /// Whether this account may delete it: its own, or any in its own album.
  final bool canDelete;

  /// Reads a comment from the API's JSON.
  factory PhotoComment.fromJson(Map<String, dynamic> json) => PhotoComment(
    id: json['id'] as int,
    username: json['username'] as String? ?? '',
    text: json['text'] as String? ?? '',
    createdAt: DateTime.parse(json['createdAt'] as String),
    editedAt: DateTime.tryParse(json['editedAt'] as String? ?? ''),
    canEdit: json['canEdit'] == true,
    canDelete: json['canDelete'] == true,
  );
}

/// Everything said about one photo in a shared album: its comments oldest
/// first, and who reacted (#4182).
class PhotoCommentThread {
  /// Creates a thread.
  const PhotoCommentThread({
    required this.comments,
    required this.reactions,
    this.myReaction,
  });

  /// The comments, oldest first.
  final List<PhotoComment> comments;

  /// Everyone's reactions. One of a kind this app does not know is left out.
  final List<PhotoReactionEntry> reactions;

  /// This account's own reaction, or null for none.
  final PhotoReactionKind? myReaction;

  /// Reads a thread from the API's JSON.
  factory PhotoCommentThread.fromJson(Map<String, dynamic> json) =>
      PhotoCommentThread(
        comments: [
          for (final item in (json['comments'] as List<dynamic>? ?? const []))
            PhotoComment.fromJson(item as Map<String, dynamic>),
        ],
        reactions: [
          for (final item in (json['reactions'] as List<dynamic>? ?? const []))
            if (PhotoReactionKind.tryParse(
                  (item as Map<String, dynamic>)['reaction'],
                )
                case final kind?)
              PhotoReactionEntry(
                username: item['username'] as String? ?? '',
                kind: kind,
              ),
        ],
        myReaction: PhotoReactionKind.tryParse(json['myReaction']),
      );
}

/// How many comments and reactions one album item has gathered, from
/// `/api/v0/albums/{id}/comments` (#4182).
class PhotoCommentSummary {
  /// Creates a summary for the album item [itemId].
  const PhotoCommentSummary({
    required this.itemId,
    this.commentCount = 0,
    this.reactionCount = 0,
    this.unseenCount = 0,
  });

  /// The album item.
  final int itemId;

  /// How many comments it has.
  final int commentCount;

  /// How many people reacted to it.
  final int reactionCount;

  /// How many comments other people wrote since this account last looked.
  final int unseenCount;

  /// Reads a summary from the API's JSON.
  factory PhotoCommentSummary.fromJson(Map<String, dynamic> json) =>
      PhotoCommentSummary(
        itemId: json['itemId'] as int,
        commentCount: json['commentCount'] as int? ?? 0,
        reactionCount: json['reactionCount'] as int? ?? 0,
        unseenCount: json['unseenCount'] as int? ?? 0,
      );
}
