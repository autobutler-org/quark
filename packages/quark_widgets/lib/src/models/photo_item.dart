import 'package:flutter/foundation.dart';

import 'panorama_kind.dart';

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
    this.projection,
    this.inSharedLibrary = false,
    this.addedByGuest = false,
    this.guestName,
    this.commentCount = 0,
    this.hasNewComments = false,
  }) : isPlaceholder = false;

  /// Creates a slot for a photo the caller knows is there but has not loaded
  /// yet (#4494). A `PhotoGrid` draws it as a plain card and asks for it,
  /// so a library can be laid out whole before every page arrives. [id] has
  /// to be unique among the grid's items, like any photo's.
  const PhotoItem.placeholder({required this.id})
    : name = '',
      isRemote = false,
      hasLiveVideo = false,
      isFavorite = false,
      isVideo = false,
      duration = null,
      stackCount = 0,
      stackKind = null,
      stackExpanded = false,
      projection = null,
      inSharedLibrary = false,
      addedByGuest = false,
      guestName = null,
      commentCount = 0,
      hasNewComments = false,
      isPlaceholder = true;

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

  /// Whether this item is a slot for a photo not loaded yet, made by
  /// [PhotoItem.placeholder].
  final bool isPlaceholder;

  /// Whether the photo is a panorama or a 360 photo, which earns it a
  /// compact `PanoramaBadge` (#4505). Null for a flat photo.
  final PanoramaKind? projection;

  /// Whether the photo is in the household's shared library, which earns it
  /// a `SharedLibraryBadge` (#4181).
  final bool inSharedLibrary;

  /// Whether the photo was added through a write-only guest upload link
  /// (#4183), which earns it a `GuestUploadBadge` ("Added by a guest").
  final bool addedByGuest;

  /// Optional display name typed by the guest who uploaded this photo (#4183).
  final String? guestName;

  /// How many comments the photo has in the shared album being shown (#4182).
  /// Above zero earns it a `PhotoCommentBadge`.
  final int commentCount;

  /// Whether some of those comments are new to the viewer, which adds a dot
  /// to the badge.
  final bool hasNewComments;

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
          other.stackExpanded == stackExpanded &&
          other.isPlaceholder == isPlaceholder &&
          other.projection == projection &&
          other.inSharedLibrary == inSharedLibrary &&
          other.addedByGuest == addedByGuest &&
          other.guestName == guestName &&
          other.commentCount == commentCount &&
          other.hasNewComments == hasNewComments;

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
    isPlaceholder,
    projection,
    inSharedLibrary,
    addedByGuest,
    guestName,
    commentCount,
    hasNewComments,
  );
}
