import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Maps an app [PhotoAlbum] onto the package's [AlbumItem], subtree included.
///
/// The one place the two album types meet, so a renamed field lands here and
/// nowhere else.
extension PhotoAlbumToItem on PhotoAlbum {
  /// The package's view of this album. With [childOrder], every level of
  /// sub-albums is sorted by it. With [includeChild], only matching
  /// descendants are kept.
  AlbumItem toAlbumItem({
    Comparator<PhotoAlbum>? childOrder,
    bool Function(PhotoAlbum)? includeChild,
  }) => AlbumItem(
    id: id,
    name: name,
    parentId: parentId,
    itemCount: itemCount,
    isSystem: isSystemAlbum,
    isFavorites: isFavorites,
    isCollection: isCollection,
    isInbox: isToDo,
    sharedBy: ownerUsername,
    isSharedByMe: isSharedByMe,
    canAddPhotos: canAddPhotos,
    // Ordinary owned and shared albums show a cover; Favorites, the inbox
    // and collections keep their glyphs (#4194, #1952).
    coverId: switch (cover) {
      (:final deviceSerial, :final relPath) when !fillsItself =>
        '$deviceSerial:$relPath',
      _ => null,
    },
    children: [
      for (final child
          in childOrder == null ? children : ([...children]..sort(childOrder)))
        if (includeChild == null || includeChild(child))
          child.toAlbumItem(childOrder: childOrder, includeChild: includeChild),
    ],
  );
}

/// The albums a photo can be put into, for an add-to-album picker.
extension PhotoAlbumsToPickerItems on Iterable<PhotoAlbum> {
  /// Every album the account can add photos to as the package's [AlbumItem]:
  /// owned ordinary albums and shared albums where the account is a
  /// contributor. System albums, collections, and view-only shared albums are
  /// left out (#992, #3570, #1952).
  List<AlbumItem> toUserAlbumItems() => [
    for (final album in this)
      if (album.canAddPhotos)
        album.toAlbumItem(includeChild: (child) => child.canAddPhotos),
  ];
}

/// Maps a collection's [CollectionRules] onto the package's
/// [CollectionRulesValue], for the rules form.
extension CollectionRulesToValue on CollectionRules {
  /// The form's view of these rules.
  CollectionRulesValue toValue() => CollectionRulesValue(
    matchAny: matchAny,
    dateField: dates?.added ?? false
        ? CollectionDateField.added
        : CollectionDateField.taken,
    from: dates?.from,
    to: dates?.to,
    folders: [for (final f in folders) f.toCollectionFolder()],
    folderNames: folderNames,
    favoritesOnly: favorites,
    fileTypes: fileTypes,
    namePatterns: namePatterns,
    tagIds: [for (final id in tags) '$id'],
    dimensions: switch (dimensions) {
      null => const CollectionDimensions(),
      final d => CollectionDimensions(
        minWidth: d.minWidth,
        maxWidth: d.maxWidth,
        minHeight: d.minHeight,
        maxHeight: d.maxHeight,
        aspect: d.aspect,
        aspectTolerance: d.aspectTolerance,
      ),
    },
    reviewDays: reviewDays,
  );
}

/// Maps the form's [CollectionRulesValue] back onto [CollectionRules].
extension CollectionValueToRules on CollectionRulesValue {
  /// The rules the form holds, as the Quark takes them.
  CollectionRules toRules() => CollectionRules(
    matchAny: matchAny,
    dates: from == null && to == null
        ? null
        : CollectionDateRange(
            added: dateField == CollectionDateField.added,
            from: from,
            to: to,
          ),
    folders: [
      for (final f in folders) PhotoFolderRule(serial: f.serial, path: f.path),
    ],
    folderNames: folderNames,
    favorites: favoritesOnly,
    fileTypes: fileTypes,
    namePatterns: namePatterns,
    tags: [for (final id in tagIds) ?int.tryParse(id)],
    dimensions: dimensions.isEmpty
        ? null
        : CollectionDimensionsRule(
            minWidth: dimensions.minWidth,
            maxWidth: dimensions.maxWidth,
            minHeight: dimensions.minHeight,
            maxHeight: dimensions.maxHeight,
            aspect: dimensions.aspect,
            aspectTolerance: dimensions.aspectTolerance,
          ),
    reviewDays: reviewDays,
  );
}

/// Maps a folder rule onto the form's [CollectionFolder].
extension PhotoFolderRuleToCollectionFolder on PhotoFolderRule {
  /// The form's view of this folder, named by its path and its drive.
  CollectionFolder toCollectionFolder() => CollectionFolder(
    serial: serial,
    path: path,
    label: path.isEmpty ? 'The whole drive' : path,
    driveName: serial.isEmpty ? 'Internal storage' : 'Another drive',
  );
}

/// Maps an app [StorageDevice] onto the package's [UploadTarget].
extension StorageDeviceToTarget on StorageDevice {
  /// The package's view of this device as somewhere to upload to. A device
  /// that is connected but not enabled is unavailable, and says what enables
  /// it (#3191). The one an admin gave the default storage role is the
  /// default (#3194). One that cannot be mounted until the Quark restarts
  /// says that instead (#4018).
  UploadTarget toUploadTarget() => UploadTarget(
    serial: serial,
    name: name,
    mountPoint: mountPoint,
    isInternal: isInternal,
    isDefault: role == 'default-storage',
    unavailableReason: isEnabled
        ? null
        : needsRestart
        ? Errors.driveNeedsRestart
        : 'Not enabled. Mount it under Settings > Storage.',
  );
}

/// Maps a [PhotoFilter] onto the chips `PhotoFilterBar` shows (#3567).
extension PhotoFilterToItems on PhotoFilter {
  /// Favorites first, then each tag in the order it was chosen, named from
  /// [tags]. A tag [tags] does not hold yet is left out until it does. The
  /// file name search has its own bar and no chip.
  List<PhotoFilterItem> items(List<PhotoTag> tags) {
    final names = {for (final tag in tags) tag.id: tag.name};
    return [
      if (favorites)
        const PhotoFilterItem(
          id: PhotoFilter.favoritesItemId,
          label: 'Favorites',
          icon: QuarkIcons.star,
        ),
      for (final id in tagIds)
        if (names[id] case final name?)
          PhotoFilterItem(
            id: PhotoFilter.tagItemId(id),
            label: name,
            icon: QuarkIcons.photo_tag,
          ),
    ];
  }
}
