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

/// One bound of a [CollectionDimensions], in pixels of the photo as it
/// shows, turned upright.
enum CollectionSide {
  /// The narrowest a photo can be.
  minWidth,

  /// The widest a photo can be.
  maxWidth,

  /// The shortest a photo can be.
  minHeight,

  /// The tallest a photo can be.
  maxHeight,
}

/// A shape `CollectionRulesForm` offers as a chip: an [aspect], width over
/// height, give or take [tolerance] of it.
@immutable
class CollectionShape {
  /// Creates the shape [label], keyed by [slug].
  const CollectionShape({
    required this.slug,
    required this.label,
    required this.aspect,
    required this.tolerance,
  });

  /// The id in the chip's key: `collection_dimensions_shape_<slug>`.
  final String slug;

  /// What the chip reads.
  final String label;

  /// Width over height: 1 is square, under 1 taller than wide.
  final double aspect;

  /// How far a photo's shape may be from [aspect], as a fraction of it.
  final double tolerance;

  /// The shapes the form offers. The phone screens run from 9:16 to 9:21,
  /// so they catch screenshots however a phone names or files them.
  static const presets = [
    CollectionShape(
      slug: 'phone_tall',
      label: 'Tall phone screen',
      aspect: 0.49,
      tolerance: 0.15,
    ),
    CollectionShape(
      slug: 'phone_wide',
      label: 'Wide phone screen',
      aspect: 2.04,
      tolerance: 0.15,
    ),
    CollectionShape(
      slug: 'square',
      label: 'Square',
      aspect: 1,
      tolerance: 0.05,
    ),
    CollectionShape(
      slug: 'portrait',
      label: 'Portrait 3:4',
      aspect: 0.75,
      tolerance: 0.1,
    ),
    CollectionShape(
      slug: 'landscape',
      label: 'Landscape 4:3',
      aspect: 4 / 3,
      tolerance: 0.1,
    ),
  ];

  /// The preset [aspect] and [tolerance] make, or null for a shape the form
  /// does not offer.
  static CollectionShape? presetFor(double? aspect, double tolerance) {
    if (aspect == null) return null;
    for (final shape in presets) {
      if ((shape.aspect - aspect).abs() < 1e-9 &&
          (shape.tolerance - tolerance).abs() < 1e-9) {
        return shape;
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is CollectionShape &&
      other.slug == slug &&
      other.label == label &&
      other.aspect == aspect &&
      other.tolerance == tolerance;

  @override
  int get hashCode => Object.hash(slug, label, aspect, tolerance);
}

/// A collection's size and shape rule: bounds on a photo's width and height
/// in pixels, and a shape. Every part is optional; with none set there is
/// no rule. A photo whose size Quark has not read yet does not match.
@immutable
class CollectionDimensions {
  /// Creates the rule.
  const CollectionDimensions({
    this.minWidth,
    this.maxWidth,
    this.minHeight,
    this.maxHeight,
    this.aspect,
    this.aspectTolerance = 0,
  });

  /// The narrowest a photo can be, or null for no bound.
  final int? minWidth;

  /// The widest a photo can be, or null for no bound.
  final int? maxWidth;

  /// The shortest a photo can be, or null for no bound.
  final int? minHeight;

  /// The tallest a photo can be, or null for no bound.
  final int? maxHeight;

  /// The shape, width over height, or null for any shape.
  final double? aspect;

  /// How far a photo's shape may be from [aspect], as a fraction of it.
  final double aspectTolerance;

  /// Whether no part is set.
  bool get isEmpty =>
      CollectionSide.values.every((side) => this[side] == null) &&
      aspect == null;

  /// The bound on [side], or null for none.
  int? operator [](CollectionSide side) => switch (side) {
    CollectionSide.minWidth => minWidth,
    CollectionSide.maxWidth => maxWidth,
    CollectionSide.minHeight => minHeight,
    CollectionSide.maxHeight => maxHeight,
  };

  /// A copy bounding [side] at [pixels], or leaving it open for null.
  CollectionDimensions withSide(CollectionSide side, int? pixels) {
    int? pick(CollectionSide s) => s == side ? pixels : this[s];
    return CollectionDimensions(
      minWidth: pick(CollectionSide.minWidth),
      maxWidth: pick(CollectionSide.maxWidth),
      minHeight: pick(CollectionSide.minHeight),
      maxHeight: pick(CollectionSide.maxHeight),
      aspect: aspect,
      aspectTolerance: aspectTolerance,
    );
  }

  /// A copy with [shape]'s aspect and tolerance, or any shape for null.
  CollectionDimensions withShape(CollectionShape? shape) =>
      CollectionDimensions(
        minWidth: minWidth,
        maxWidth: maxWidth,
        minHeight: minHeight,
        maxHeight: maxHeight,
        aspect: shape?.aspect,
        aspectTolerance: shape?.tolerance ?? 0,
      );

  @override
  bool operator ==(Object other) =>
      other is CollectionDimensions &&
      other.minWidth == minWidth &&
      other.maxWidth == maxWidth &&
      other.minHeight == minHeight &&
      other.maxHeight == maxHeight &&
      other.aspect == aspect &&
      other.aspectTolerance == aspectTolerance;

  @override
  int get hashCode => Object.hash(
    minWidth,
    maxWidth,
    minHeight,
    maxHeight,
    aspect,
    aspectTolerance,
  );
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
    this.dimensions = const CollectionDimensions(),
    this.reviewDays,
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

  /// The size and shape a photo has to have; empty for no such rule.
  final CollectionDimensions dimensions;

  /// How many days a photo that arrived on its own, by a phone backing up or
  /// a Google Photos import, matches after it arrived: `0` for no limit, or
  /// null for no such rule. A To-Do collection is this rule.
  final int? reviewDays;

  /// Whether no rule is set, which a collection cannot be saved with.
  bool get isEmpty =>
      from == null &&
      to == null &&
      folders.isEmpty &&
      folderNames.isEmpty &&
      !favoritesOnly &&
      fileTypes.isEmpty &&
      namePatterns.isEmpty &&
      tagIds.isEmpty &&
      dimensions.isEmpty &&
      reviewDays == null;

  /// A copy with the fields given changed. [from], [to] and [reviewDays] are
  /// changed by [withFrom], [withTo] and [withReviewDays], since null is a
  /// value for them.
  CollectionRulesValue copyWith({
    bool? matchAny,
    CollectionDateField? dateField,
    List<CollectionFolder>? folders,
    List<String>? folderNames,
    bool? favoritesOnly,
    List<String>? fileTypes,
    List<String>? namePatterns,
    List<String>? tagIds,
    CollectionDimensions? dimensions,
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
    dimensions: dimensions ?? this.dimensions,
    reviewDays: reviewDays,
  );

  /// A copy starting its range on [day], or open at the start for null.
  CollectionRulesValue withFrom(DateTime? day) =>
      _with(from: day, to: to, reviewDays: reviewDays);

  /// A copy ending its range on [day], or open at the end for null.
  CollectionRulesValue withTo(DateTime? day) =>
      _with(from: from, to: day, reviewDays: reviewDays);

  /// A copy keeping photos that arrived on their own for [days], `0` for no
  /// limit, or with no such rule for null.
  CollectionRulesValue withReviewDays(int? days) =>
      _with(from: from, to: to, reviewDays: days);

  CollectionRulesValue _with({
    required DateTime? from,
    required DateTime? to,
    required int? reviewDays,
  }) => CollectionRulesValue(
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
    dimensions: dimensions,
    reviewDays: reviewDays,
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
      listEquals(other.tagIds, tagIds) &&
      other.dimensions == dimensions &&
      other.reviewDays == reviewDays;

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
    dimensions,
    reviewDays,
  );
}
