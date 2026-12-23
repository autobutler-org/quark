import 'package:flutter/foundation.dart';

/// What renaming an author, or undoing it, did on the Quark (#5230).
@immutable
class AuthorRename {
  /// [changed] books changed and [leftAlone] did not; [before] undoes it.
  const AuthorRename({
    this.changed = 0,
    this.leftAlone = 0,
    this.before = const [],
  });

  /// Reads the answer of `/api/v0/books/authors/rename`.
  factory AuthorRename.fromJson(Map<String, dynamic> json) => AuthorRename(
    changed: (json['changed'] as num?)?.toInt() ?? 0,
    leftAlone: (json['leftAlone'] as num?)?.toInt() ?? 0,
    before: List.unmodifiable(json['before'] as List? ?? const []),
  );

  /// How many books changed.
  final int changed;

  /// How many of the author's books the reader can read but not change.
  final int leftAlone;

  /// What each changed book said before, as the Quark sent it: the app only
  /// hands it back to undo the rename.
  final List<Object?> before;
}
