/// The format of, and bounds on, the listing snapshots kept on disk so a cold launch has
/// something to show before the first listing answers (#1781).
abstract final class ListingSnapshotConfig {
  /// The folder under the app's support directory that holds the snapshots.
  static const String directoryName = 'listing_cache';

  /// How many of a folder's entries `FileBrowserCache` writes. A bigger
  /// folder shows its head until the refresh lands.
  static const int maxItemsPerFolder = 500;

  /// The shape snapshots are written in. Bump it whenever what a snapshot
  /// holds changes (a field renamed or retyped in a model's `toJson`, a
  /// snapshot restructured): a launch then deletes the old files rather than
  /// parsing them. Files written before versioning (#3053) read as another
  /// version too.
  static const int formatVersion = 1;

  /// How many albums, counting every nested one, `AlbumsCache` writes. A
  /// bigger tree is not written at all: half a sidebar would read as albums
  /// gone missing until the refresh lands.
  static const int maxAlbums = 2000;

  /// How many favorite keys `PhotosListCache` writes. More than this and none
  /// are written, for the same reason: a partial set would show favorites as
  /// not.
  static const int maxFavoriteKeys = 10000;

  /// The largest snapshot file written or read back. A file over this is
  /// deleted rather than parsed.
  static const int maxBytes = 1024 * 1024;
}
