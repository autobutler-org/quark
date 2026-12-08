/// The words for albums kept for offline viewing (#4222), in one place so the
/// album menu, the keep dialog, the messages and Settings agree.
///
/// Albums are kept on iOS, Android, macOS, Linux and Windows, so the wording
/// says "device", never "phone" (#4522).
abstract final class KeptAlbumsText {
  /// The album menu entry that keeps an album.
  static const String keepEntry = 'Keep on this device';

  /// The album menu entry that stops keeping a kept album.
  static const String stopKeepingEntry = 'Stop keeping on this device';

  /// The title of the dialog that asks how to keep [albumName].
  static String keepDialogTitle(String albumName) =>
      'Keep "$albumName" on this device';

  /// The snackbar shown once [albumName] starts downloading.
  static String downloadingMessage(String albumName) =>
      'Downloading "$albumName" to this device. Settings shows how it is '
      'going.';

  /// The snackbar shown once [albumName] is no longer kept.
  static String noLongerKeptMessage(String albumName) =>
      '"$albumName" is no longer kept on this device';

  /// The title of the Settings section listing the kept albums.
  static const String settingsTitle = 'Albums kept on this device';

  /// What the Settings section says while no album is kept.
  static const String settingsEmpty =
      'No albums are kept on this device. To look at an album with no '
      'connection, open its menu in Photos and choose "$keepEntry".';
}
