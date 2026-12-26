import 'package:flutter/foundation.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_library_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_backup_library_io.dart'
    as platform;

/// The phone's photo library as phone backup reads it (#4162): every photo
/// and video, originals only, on iOS and Android. Everywhere else the
/// library is empty and access is denied.
abstract final class PhoneBackupLibrary {
  /// How much of the library the app may read. With [request], asks the
  /// user for full access first when they have not answered yet.
  static Future<PhoneBackupAccess> access({bool request = false}) =>
      platform.phoneBackupAccess(request: request);

  /// Opens the system's picker for which photos the app may read, for a
  /// user who allowed only some.
  static Future<void> chooseAllowedPhotos() =>
      platform.choosePhoneBackupPhotos();

  /// Every photo and video the app may read, screenshots and Live Photos
  /// included. No file is opened.
  static Future<List<PhoneBackupAsset>> list() =>
      platform.listPhoneBackupAssets();

  /// Opens [asset]'s original files: the bytes as the camera wrote them,
  /// with no re-encoding and their EXIF intact.
  static Future<PhoneBackupOpened> open(PhoneBackupAsset asset) =>
      platform.openPhoneBackupAsset(asset);

  /// Downloads [asset]'s original files from iCloud into temporary copies,
  /// which releasing them deletes (#5570). Nothing is left behind when it
  /// fails or once [canceled] completes. Only an iPhone has any to download.
  static Future<PhoneBackupDownload> download(
    PhoneBackupAsset asset, {
    required Future<void> canceled,
  }) => platform.downloadPhoneBackupAsset(asset, canceled: canceled);

  /// Removes [ids] from the library through the phone's own prompt, into
  /// its recently deleted items or trash so they can still be recovered.
  /// The only call that deletes anything from the phone (#4168).
  static Future<PhoneFreeUpDeletion> delete(List<String> ids) =>
      platform.deletePhoneBackupAssets(ids);

  /// A small square thumbnail of the asset [assetId], for the Phone backup
  /// screen's list of failures (#4166). Null when the phone cannot make one.
  static Future<Uint8List?> thumbnail(String assetId) =>
      platform.phoneBackupThumbnail(assetId);
}
