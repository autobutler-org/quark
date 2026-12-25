import 'package:flutter/foundation.dart';

/// One named household area grouping channels in `QuarkChannelList` (#3560).
///
/// The package's decoupled view of an area. Callbacks carry [id]. When
/// [isCollapsed] is true, `QuarkChannelList` folds the area's channel rows and
/// shows unread/mention badges when [unreadCount] or [mentionCount] (or the
/// summed counts of the area's channels when those are null) are above zero.
@immutable
class ChatChannelAreaItem {
  /// Creates an area value.
  const ChatChannelAreaItem({
    required this.id,
    required this.name,
    this.isCollapsed = false,
    this.unreadCount,
    this.mentionCount,
  });

  /// The area's id on the Quark, and what callbacks carry.
  final String id;

  /// The area's display name.
  final String name;

  /// Whether the signed-in reader has collapsed this area locally.
  final bool isCollapsed;

  /// Optional unread message total for non-muted channels inside this area,
  /// shown when [isCollapsed]. Null sums the area's channels in `channels`.
  final int? unreadCount;

  /// Optional unread mention total for non-muted channels inside this area,
  /// shown when [isCollapsed]. Null sums the area's channels in `channels`.
  final int? mentionCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatChannelAreaItem &&
          other.id == id &&
          other.name == name &&
          other.isCollapsed == isCollapsed &&
          other.unreadCount == unreadCount &&
          other.mentionCount == mentionCount;

  @override
  int get hashCode =>
      Object.hash(id, name, isCollapsed, unreadCount, mentionCount);
}
