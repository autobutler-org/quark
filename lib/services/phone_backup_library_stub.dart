import 'package:flutter/foundation.dart';
import 'package:quark/models/phone_backup.dart';

/// The web has no photo library to read.
Future<PhoneBackupAccess> phoneBackupAccess({required bool request}) async =>
    PhoneBackupAccess.denied;

/// The web has no photo picker to open.
Future<void> choosePhoneBackupPhotos() async {}

/// The web has no photo library to list.
Future<List<PhoneBackupAsset>> listPhoneBackupAssets() async => const [];

/// The web has no photo library to open.
Future<PhoneBackupOpened> openPhoneBackupAsset(PhoneBackupAsset asset) async =>
    const PhoneBackupUnreadable();

/// The web has no iCloud original to download.
Future<PhoneBackupDownload> downloadPhoneBackupAsset(
  PhoneBackupAsset asset, {
  required Future<void> canceled,
}) async => const PhoneBackupDownloadFailed();

/// The web has no photo library to remove anything from.
Future<PhoneFreeUpDeletion> deletePhoneBackupAssets(List<String> ids) async =>
    const PhoneFreeUpUnsupported();

/// The web has no photo library to draw thumbnails from.
Future<Uint8List?> phoneBackupThumbnail(String assetId) async => null;
