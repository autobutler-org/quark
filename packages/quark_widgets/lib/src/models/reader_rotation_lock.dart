/// Which way a reader holds the screen while a book is open on a phone or
/// tablet (#4864).
enum ReaderRotationLock {
  /// The page turns with the device.
  followDevice,

  /// The page stays upright (portrait).
  portrait,

  /// The page stays sideways (landscape).
  landscape,
}
