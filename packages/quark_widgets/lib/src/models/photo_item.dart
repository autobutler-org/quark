import 'package:flutter/foundation.dart';

/// What makes several photos one stack (#4184).
enum PhotoStackKind {
  /// A camera's RAW+JPEG pair: the same picture saved twice.
  raw,

  /// A burst: frames taken within a second of each other that look alike.
  burst,
}

/// One photo or video as the widgets need it: an id, a name, and the flags
/// that change how its tile is drawn.
///
/// The package's own view of a photo, so no widget has to know where it is
/// stored. Controllers map their photo types into this at the edge and map
/// back by [id] when a callback comes out. The thumbnail itself is not here:
/// widgets ask a caller-supplied builder for it, because drawing one needs the
/// network or a device API the package does not depend on.
@immutable
class PhotoItem {
  /// Creates a photo.
  const PhotoItem({
    required this.id,
    required this.name,
    this.isRemote = true,
    this.hasLiveVideo = false,
    this.isFavorite = false,
    this.isVideo = false,
    this.duration,
    this.stackCount = 0,
    this.stackKind,
    this.stackExpanded = false,
  });

  /// The photo's stable identifier, unique across every source, and what
  /// selection sets and callbacks are matched on.
  final String id;

  /// The photo's display name.
  final String name;

  /// Whether the photo is stored on the server rather than only on this
  /// device. Only remote photos can be favorited.
  final bool isRemote;

  /// Whether the photo has a live video attached, which earns it a live badge.
  final bool hasLiveVideo;

  /// Whether the photo is a favorite, which earns it a star.
  final bool isFavorite;

  /// Whether this item is a video rather than a photo, which earns it a
  /// video badge.
  final bool isVideo;

  /// A video's length, shown on its badge. Null for a photo, and for a video
  /// whose length is unknown.
  final Duration? duration;

  /// How many photos the stack this item stands for holds (#4184), or 0 for
  /// a photo in no stack. Two or more, with [stackKind], earns a stack badge.
  final int stackCount;

  /// What kind of stack this item stands for, null for none.
  final PhotoStackKind? stackKind;

  /// Whether this item is one frame of a stack that is open in the grid,
  /// every frame its own tile, rather than the one tile the stack folds into.
  final bool stackExpanded;

  /// Whether this item stands for a stack, open or folded.
  bool get isStack => stackCount > 1 && stackKind != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoItem &&
          other.id == id &&
          other.name == name &&
          other.isRemote == isRemote &&
          other.hasLiveVideo == hasLiveVideo &&
          other.isFavorite == isFavorite &&
          other.isVideo == isVideo &&
          other.duration == duration &&
          other.stackCount == stackCount &&
          other.stackKind == stackKind &&
          other.stackExpanded == stackExpanded;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    isRemote,
    hasLiveVideo,
    isFavorite,
    isVideo,
    duration,
    stackCount,
    stackKind,
    stackExpanded,
  );
}
