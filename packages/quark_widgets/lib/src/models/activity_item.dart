import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show IconData;

/// One line of an [ActivityList]: something that happened to an account, as
/// a sentence the caller wrote.
///
/// The package's own view of an audit event, so no widget imports the app's
/// model. The caller writes [text] and [when]; the widget only lays them out.
@immutable
class ActivityItem {
  /// Creates an activity line.
  const ActivityItem({
    required this.id,
    required this.icon,
    required this.text,
    required this.when,
    this.detail = '',
  });

  /// The event's id, which keys its row.
  final int id;

  /// What kind of thing happened, as a glyph.
  final IconData icon;

  /// What happened, as one sentence: "Alex made you an admin."
  final String text;

  /// When it happened, already written out: "2 hours ago".
  final String when;

  /// More about it, such as the reason the person gave. Empty shows nothing.
  final String detail;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ActivityItem &&
          other.id == id &&
          other.icon == icon &&
          other.text == text &&
          other.when == when &&
          other.detail == detail;

  @override
  int get hashCode => Object.hash(id, icon, text, when, detail);
}
