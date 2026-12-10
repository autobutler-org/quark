import 'package:flutter/foundation.dart';

import 'collection_rules_value.dart';

/// An album's auto-add rule, as `AutoAddRuleForm` edits it: photos taken
/// between [from] and [to], in one of [folders], and carrying one of [tags],
/// each part optional but at least one set, and whether the rule is [paused].
///
/// The package's own value: the app maps its model into this and back.
@immutable
class AutoAddRuleValue {
  /// Creates the rule.
  const AutoAddRuleValue({
    this.from,
    this.to,
    this.folders = const [],
    this.tags = const [],
    this.paused = false,
  });

  /// The first day taken, inclusive; null leaves the start open.
  final DateTime? from;

  /// The last day taken, inclusive; null leaves the end open.
  final DateTime? to;

  /// The folders, or whole drives, a photo has to be in or beneath.
  final List<CollectionFolder> folders;

  /// Names of the owner's tags, any one of which a photo has to carry.
  final List<String> tags;

  /// Whether the rule is kept but adds nothing.
  final bool paused;

  /// Whether no part is set, which a rule cannot be saved with.
  bool get isEmpty =>
      from == null && to == null && folders.isEmpty && tags.isEmpty;

  /// A copy with [folders], [tags] or [paused] changed. [from] and [to] are
  /// changed by [withFrom] and [withTo], since null is a value for them.
  AutoAddRuleValue copyWith({
    List<CollectionFolder>? folders,
    List<String>? tags,
    bool? paused,
  }) => AutoAddRuleValue(
    from: from,
    to: to,
    folders: folders ?? this.folders,
    tags: tags ?? this.tags,
    paused: paused ?? this.paused,
  );

  /// A copy starting on [day], or open at the start for null.
  AutoAddRuleValue withFrom(DateTime? day) => AutoAddRuleValue(
    from: day,
    to: to,
    folders: folders,
    tags: tags,
    paused: paused,
  );

  /// A copy ending on [day], or open at the end for null.
  AutoAddRuleValue withTo(DateTime? day) => AutoAddRuleValue(
    from: from,
    to: day,
    folders: folders,
    tags: tags,
    paused: paused,
  );

  @override
  bool operator ==(Object other) =>
      other is AutoAddRuleValue &&
      other.from == from &&
      other.to == to &&
      listEquals(other.folders, folders) &&
      listEquals(other.tags, tags) &&
      other.paused == paused;

  @override
  int get hashCode => Object.hash(
    from,
    to,
    Object.hashAll(folders),
    Object.hashAll(tags),
    paused,
  );
}
