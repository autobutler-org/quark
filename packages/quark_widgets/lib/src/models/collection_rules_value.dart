import 'package:flutter/foundation.dart';

/// Which date a collection's date range reads.
enum CollectionDateField {
  /// When the photo was taken, or added when that is not known.
  taken,

  /// When the photo arrived on the Quark.
  added,
}

/// One folder a collection's rules name, as the form shows it.
@immutable
class CollectionFolder {
  /// Creates the folder [path] on the drive [serial], shown as [label] with
  /// [driveName] beneath it.
  const CollectionFolder({
    required this.serial,
    required this.path,
    required this.label,
    this.driveName = '',
  });

  /// The drive, `''` for the internal one.
  final String serial;

  /// The folder on the drive, `''` for the whole drive.
  final String path;

  /// What the form shows for the folder.
  final String label;

  /// The drive's name, shown beneath [label]; empty shows none.
  final String driveName;

  @override
  bool operator ==(Object other) =>
      other is CollectionFolder &&
      other.serial == serial &&
      other.path == path &&
      other.label == label &&
      other.driveName == driveName;

  @override
  int get hashCode => Object.hash(serial, path, label, driveName);
}

/// The rules of a rule-based collection, as `CollectionRulesForm` edits them:
/// every rule is optional, and [matchAny] says whether a photo has to pass
/// every rule set or only one.
///
/// The package's own value: the app maps its model into this and back.
@immutable
class CollectionRulesValue {
  /// Creates the rules.
  const CollectionRulesValue({
    this.matchAny = false,
    this.dateField = CollectionDateField.taken,
    this.from,
    this.to,
    this.folders = const [],
    this.folderNames = const [],
    this.favoritesOnly = false,
    this.fileTypes = const [],
    this.namePatterns = const [],
    this.tagIds = const [],
  });

  /// Whether one rule is enough; otherwise every rule has to match.
  final bool matchAny;

  /// The date [from] and [to] read.
  final CollectionDateField dateField;

  /// The first day of the date range, inclusive; null leaves the start
  /// open. With [to] also null there is no date rule.
  final DateTime? from;

  /// The last day of the date range, inclusive; null leaves the end open.
  final DateTime? to;

  /// The folders a photo has to be in, or beneath.
  final List<CollectionFolder> folders;

  /// Folder names a photo's folder can have, at any depth: "Screenshots".
  final List<String> folderNames;

  /// Whether only favorites match.
  final bool favoritesOnly;

  /// File extensions without the dot: "png".
  final List<String> fileTypes;

  /// File-name patterns: text the name contains, or a glob with `*`.
  final List<String> namePatterns;

  /// The `PhotoTagItem.id`s of the account's own tags a photo can carry,
  /// any one of them.
  final List<String> tagIds;

  /// Whether no rule is set, which a collection cannot be saved with.
  bool get isEmpty =>
      from == null &&
      to == null &&
      folders.isEmpty &&
      folderNames.isEmpty &&
      !favoritesOnly &&
      fileTypes.isEmpty &&
      namePatterns.isEmpty &&
      tagIds.isEmpty;

  /// A copy with the fields given changed. [from] and [to] are changed by
  /// [withFrom] and [withTo], since null is a value for them.
  CollectionRulesValue copyWith({
    bool? matchAny,
    CollectionDateField? dateField,
    List<CollectionFolder>? folders,
    List<String>? folderNames,
    bool? favoritesOnly,
    List<String>? fileTypes,
    List<String>? namePatterns,
    List<String>? tagIds,
  }) => CollectionRulesValue(
    matchAny: matchAny ?? this.matchAny,
    dateField: dateField ?? this.dateField,
    from: from,
    to: to,
    folders: folders ?? this.folders,
    folderNames: folderNames ?? this.folderNames,
    favoritesOnly: favoritesOnly ?? this.favoritesOnly,
    fileTypes: fileTypes ?? this.fileTypes,
    namePatterns: namePatterns ?? this.namePatterns,
    tagIds: tagIds ?? this.tagIds,
  );

  /// A copy starting its range on [day], or open at the start for null.
  CollectionRulesValue withFrom(DateTime? day) => _withRange(from: day, to: to);

  /// A copy ending its range on [day], or open at the end for null.
  CollectionRulesValue withTo(DateTime? day) => _withRange(from: from, to: day);

  CollectionRulesValue _withRange({DateTime? from, DateTime? to}) =>
      CollectionRulesValue(
        matchAny: matchAny,
        dateField: dateField,
        from: from,
        to: to,
        folders: folders,
        folderNames: folderNames,
        favoritesOnly: favoritesOnly,
        fileTypes: fileTypes,
        namePatterns: namePatterns,
        tagIds: tagIds,
      );

  @override
  bool operator ==(Object other) =>
      other is CollectionRulesValue &&
      other.matchAny == matchAny &&
      other.dateField == dateField &&
      other.from == from &&
      other.to == to &&
      listEquals(other.folders, folders) &&
      listEquals(other.folderNames, folderNames) &&
      other.favoritesOnly == favoritesOnly &&
      listEquals(other.fileTypes, fileTypes) &&
      listEquals(other.namePatterns, namePatterns) &&
      listEquals(other.tagIds, tagIds);

  @override
  int get hashCode => Object.hash(
    matchAny,
    dateField,
    from,
    to,
    Object.hashAll(folders),
    Object.hashAll(folderNames),
    favoritesOnly,
    Object.hashAll(fileTypes),
    Object.hashAll(namePatterns),
    Object.hashAll(tagIds),
  );
}
