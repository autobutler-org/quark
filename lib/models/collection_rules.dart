import 'package:quark/models/photo_folders.dart';

/// The rules of a rule-based collection (#3570), as `/api/v0/albums` sends
/// and takes them: plain rules over a file's name, type, place, dates, size,
/// the account's own tags, and how long ago a photo arrived on its own (the
/// To-Do collection, #978), combined so a photo passes every rule set, or any
/// one when [matchAny].
class CollectionRules {
  /// Creates the rules.
  const CollectionRules({
    this.matchAny = false,
    this.dates,
    this.folders = const [],
    this.folderNames = const [],
    this.favorites = false,
    this.fileTypes = const [],
    this.namePatterns = const [],
    this.tags = const [],
    this.dimensions,
    this.reviewDays,
  });

  /// Reads the rules as the Quark sends them.
  factory CollectionRules.fromJson(Map<String, dynamic> json) {
    List<String> strings(Object? list) => [
      if (list is List)
        for (final v in list)
          if (v is String) v,
    ];
    final dates = json['dates'];
    final tags = json['tags'];
    final dimensions = json['dimensions'];
    final folders = json['folders'];
    final imported = json['imported'];
    return CollectionRules(
      matchAny: json['match'] == 'any',
      dates: dates is Map<String, dynamic>
          ? CollectionDateRange.fromJson(dates)
          : null,
      folders: [
        if (folders is List)
          for (final f in folders)
            if (f is Map<String, dynamic>) PhotoFolderRule.fromJson(f),
      ],
      folderNames: strings(json['folderNames']),
      favorites: json['favorites'] == true,
      fileTypes: strings(json['fileTypes']),
      namePatterns: strings(json['namePatterns']),
      tags: [
        if (tags is List)
          for (final id in tags)
            if (id is num) id.toInt(),
      ],
      dimensions: dimensions is Map<String, dynamic>
          ? CollectionDimensionsRule.fromJson(dimensions)
          : null,
      reviewDays: imported is Map<String, dynamic>
          ? switch (imported['days']) {
              final num days when days > 0 => days.toInt(),
              _ => 0,
            }
          : null,
    );
  }

  /// Whether one rule is enough; otherwise every rule has to match.
  final bool matchAny;

  /// The range of days taken or added, or null for no date rule.
  final CollectionDateRange? dates;

  /// The folders a photo has to be in, or beneath.
  final List<PhotoFolderRule> folders;

  /// Folder names a photo's folder can have, at any depth.
  final List<String> folderNames;

  /// Whether only the account's favorites match.
  final bool favorites;

  /// File extensions without the dot.
  final List<String> fileTypes;

  /// Text a file name contains, or a glob with `*`.
  final List<String> namePatterns;

  /// Ids of the account's own tags (#4541); a photo carrying any one
  /// matches. A renamed tag keeps its id, and a deleted one matches nothing.
  final List<int> tags;

  /// The size and shape a photo has to have (#4540), or null for no such
  /// rule.
  final CollectionDimensionsRule? dimensions;

  /// How many days a photo that arrived on its own, by a phone backing up or
  /// a Google Photos import, stays matched after it arrived (#978): `0` for
  /// no limit, or null for no such rule. The To-Do collection is this rule.
  final int? reviewDays;

  /// These rules keeping only the tag ids among [ids], for when a tag they
  /// asked for has been deleted. Unchanged when every one is still there.
  CollectionRules keepingTags(Iterable<int> ids) {
    final kept = ids.toSet();
    if (tags.every(kept.contains)) return this;
    return CollectionRules(
      matchAny: matchAny,
      dates: dates,
      folders: folders,
      folderNames: folderNames,
      favorites: favorites,
      fileTypes: fileTypes,
      namePatterns: namePatterns,
      tags: [
        for (final id in tags)
          if (kept.contains(id)) id,
      ],
      dimensions: dimensions,
      reviewDays: reviewDays,
    );
  }

  /// The rules as the Quark takes them.
  Map<String, dynamic> toJson() => {
    if (matchAny) 'match': 'any',
    if (dates case final dates?) 'dates': dates.toJson(),
    if (folders.isNotEmpty) 'folders': [for (final f in folders) f.toJson()],
    if (folderNames.isNotEmpty) 'folderNames': folderNames,
    if (favorites) 'favorites': true,
    if (fileTypes.isNotEmpty) 'fileTypes': fileTypes,
    if (namePatterns.isNotEmpty) 'namePatterns': namePatterns,
    if (tags.isNotEmpty) 'tags': tags,
    if (dimensions case final dimensions?) 'dimensions': dimensions.toJson(),
    if (reviewDays case final days?) 'imported': {if (days > 0) 'days': days},
  };
}

/// A collection's size and shape rule (#4540): bounds on a photo's upright
/// width and height in pixels, and a shape, width over height, give or take
/// [aspectTolerance] of it. Every part is optional. A photo whose size the
/// Quark has not read yet does not match.
class CollectionDimensionsRule {
  /// Creates the rule.
  const CollectionDimensionsRule({
    this.minWidth,
    this.maxWidth,
    this.minHeight,
    this.maxHeight,
    this.aspect,
    this.aspectTolerance = 0,
  });

  /// Reads the rule as the Quark sends it, where 0 or a missing field is
  /// no bound.
  factory CollectionDimensionsRule.fromJson(Map<String, dynamic> json) {
    int? pixels(String key) => switch (json[key]) {
      final num n when n > 0 => n.toInt(),
      _ => null,
    };
    final aspect = json['aspect'];
    final tolerance = json['aspectTolerance'];
    return CollectionDimensionsRule(
      minWidth: pixels('minWidth'),
      maxWidth: pixels('maxWidth'),
      minHeight: pixels('minHeight'),
      maxHeight: pixels('maxHeight'),
      aspect: aspect is num && aspect > 0 ? aspect.toDouble() : null,
      aspectTolerance: tolerance is num ? tolerance.toDouble() : 0,
    );
  }

  /// The narrowest a photo can be, or null for no bound.
  final int? minWidth;

  /// The widest a photo can be, or null for no bound.
  final int? maxWidth;

  /// The shortest a photo can be, or null for no bound.
  final int? minHeight;

  /// The tallest a photo can be, or null for no bound.
  final int? maxHeight;

  /// Width over height, or null for any shape.
  final double? aspect;

  /// How far a photo's shape may be from [aspect], as a fraction of it.
  final double aspectTolerance;

  /// The rule as the Quark takes it.
  Map<String, dynamic> toJson() => {
    'minWidth': ?minWidth,
    'maxWidth': ?maxWidth,
    'minHeight': ?minHeight,
    'maxHeight': ?maxHeight,
    'aspect': ?aspect,
    if (aspect != null && aspectTolerance > 0)
      'aspectTolerance': aspectTolerance,
  };
}

/// A range of days a collection's photos were taken or added in, each end
/// inclusive and optional.
class CollectionDateRange {
  /// Creates the range over the date taken, or added when [added].
  const CollectionDateRange({this.added = false, this.from, this.to});

  /// Reads the range as the Quark sends it.
  factory CollectionDateRange.fromJson(Map<String, dynamic> json) =>
      CollectionDateRange(
        added: json['field'] == 'added',
        from: DateTime.tryParse(json['from'] as String? ?? ''),
        to: DateTime.tryParse(json['to'] as String? ?? ''),
      );

  /// Whether the range reads the date added rather than the date taken.
  final bool added;

  /// The first and last days, or null for an open end.
  final DateTime? from;

  /// The last day, or null for an open end.
  final DateTime? to;

  /// The range as the Quark takes it.
  Map<String, dynamic> toJson() => {
    'field': added ? 'added' : 'taken',
    if (from case final from?) 'from': day(from),
    if (to case final to?) 'to': day(to),
  };

  /// [date] as the Quark writes a day, `2024-07-01`.
  static String day(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}

/// A photo taken out of a collection by hand.
class CollectionExclusion {
  /// Creates the exclusion.
  const CollectionExclusion({
    required this.deviceSerial,
    required this.relPath,
  });

  /// Reads one as `GET /albums/{id}/exclusions` sends it.
  factory CollectionExclusion.fromJson(Map<String, dynamic> json) =>
      CollectionExclusion(
        deviceSerial: json['deviceSerial'] as String? ?? '',
        relPath: json['relPath'] as String? ?? '',
      );

  /// The photo's drive, `''` for the internal one.
  final String deviceSerial;

  /// The photo's path on the drive.
  final String relPath;

  /// What a list keys the photo by.
  String get id => '$deviceSerial:$relPath';
}
