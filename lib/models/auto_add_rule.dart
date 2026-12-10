import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_folders.dart';

/// An album's auto-add rule (#3568), as `/api/v0/albums` sends and takes it:
/// photos taken between [from] and [to], in one of [folders], and carrying one
/// of the owner's own [tags] (#4568), are put in the album as they arrive.
/// Each part is optional, but a rule has at least one.
class AutoAddRule {
  /// Creates the rule.
  const AutoAddRule({
    this.from,
    this.to,
    this.folders = const [],
    this.tags = const [],
  });

  /// Reads the rule as the Quark sends it.
  factory AutoAddRule.fromJson(Map<String, dynamic> json) {
    final folders = json['folders'];
    final tags = json['tags'];
    return AutoAddRule(
      from: DateTime.tryParse(json['from'] as String? ?? ''),
      to: DateTime.tryParse(json['to'] as String? ?? ''),
      folders: [
        if (folders is List)
          for (final f in folders)
            if (f is Map<String, dynamic>) PhotoFolderRule.fromJson(f),
      ],
      tags: [
        if (tags is List)
          for (final t in tags)
            if (t is String) t,
      ],
    );
  }

  /// The first day taken, or null for an open start.
  final DateTime? from;

  /// The last day taken, or null for an open end.
  final DateTime? to;

  /// The folders, or whole drives, a photo has to be in or beneath.
  final List<PhotoFolderRule> folders;

  /// Names of the owner's tags, any one of which a photo has to carry.
  /// Matched ignoring case; another account's tags never match.
  final List<String> tags;

  /// The rule as the Quark takes it.
  Map<String, dynamic> toJson() => {
    if (from case final from?) 'from': CollectionDateRange.day(from),
    if (to case final to?) 'to': CollectionDateRange.day(to),
    if (folders.isNotEmpty) 'folders': [for (final f in folders) f.toJson()],
    if (tags.isNotEmpty) 'tags': tags,
  };
}
