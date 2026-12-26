import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_gallery_io.dart' show sha256OfFile;
import 'package:quark/services/phone_icloud_downloads.dart';
import 'package:quark/services/upload_chunk_source_io.dart';
import 'package:quark/utils/phone_backup_config.dart';

bool get _isPhone => Platform.isIOS || Platform.isAndroid;

/// Photos and videos, with each photo's location: without
/// `ACCESS_MEDIA_LOCATION` Android strips the GPS from the EXIF it hands
/// over.
const _permission = PermissionRequestOption(
  androidPermission: AndroidPermission(
    type: RequestType.common,
    mediaLocation: true,
  ),
);

/// The assets of the last listing by id, so opening one does not ask the
/// library for it again.
final Map<String, AssetEntity> _listed = {};

/// iOS and Android: what the system's photo permission says. Desktop has no
/// phone library.
Future<PhoneBackupAccess> phoneBackupAccess({required bool request}) async {
  if (!_isPhone) return PhoneBackupAccess.denied;
  final state = request
      ? await PhotoManager.requestPermissionExtend(requestOption: _permission)
      : await PhotoManager.getPermissionState(requestOption: _permission);
  return switch (state) {
    PermissionState.authorized => PhoneBackupAccess.full,
    PermissionState.limited => PhoneBackupAccess.limited,
    _ => PhoneBackupAccess.denied,
  };
}

/// iOS and Android 14: the system sheet that changes which photos the app
/// may read.
Future<void> choosePhoneBackupPhotos() async {
  if (!_isPhone) return;
  await PhotoManager.presentLimited(type: RequestType.common);
}

/// The library's "all" album, a page at a time.
Future<List<PhoneBackupAsset>> listPhoneBackupAssets() async {
  if (!_isPhone) return const [];
  final albums = await PhotoManager.getAssetPathList(
    onlyAll: true,
    type: RequestType.common,
  );
  _listed.clear();
  if (albums.isEmpty) return const [];
  final assets = <PhoneBackupAsset>[];
  for (var page = 0; ; page++) {
    final entities = await albums.first.getAssetListPaged(
      page: page,
      size: PhoneBackupConfig.listPageSize,
    );
    for (final entity in entities) {
      _listed[entity.id] = entity;
      assets.add(
        PhoneBackupAsset(
          id: entity.id,
          modified: entity.modifiedDateTime,
          created: entity.createDateTime,
          isLivePhoto: entity.isLivePhoto,
          isFavorite: entity.isFavorite,
        ),
      );
    }
    if (entities.length < PhoneBackupConfig.listPageSize) return assets;
  }
}

/// The asset's original file, and a Live Photo's video beside it.
///
/// An original that is only in iCloud is not fetched, since asking for its
/// file would download it: [downloadPhoneBackupAsset] does that, once a run
/// has sent everything already on the phone (#5570).
Future<PhoneBackupOpened> openPhoneBackupAsset(PhoneBackupAsset asset) async {
  final entity = _listed[asset.id] ?? await AssetEntity.fromId(asset.id);
  if (entity == null) return const PhoneBackupUnreadable();
  final paths = <String>[];
  Future<void> release() => _deleteTemporaryCopies(paths);
  try {
    final live = Platform.isIOS && entity.isLivePhoto;
    if (Platform.isIOS &&
        (!await entity.isLocallyAvailable(isOrigin: true) ||
            (live &&
                !await entity.isLocallyAvailable(
                  isOrigin: true,
                  withSubtype: true,
                )))) {
      return const PhoneBackupInICloud();
    }
    final files = <PhoneBackupFile>[];
    final main = await _open(
      PhoneBackupFile.mainPart,
      await entity.originFile,
      await entity.titleAsync,
      paths,
    );
    if (main == null) {
      await release();
      return const PhoneBackupUnreadable();
    }
    files.add(main);
    if (live) {
      final video = await _open(
        PhoneBackupFile.livePart,
        await entity.originFileWithSubtype,
        await entity.titleAsyncWithSubtype,
        paths,
      );
      if (video == null) {
        await release();
        return const PhoneBackupUnreadable();
      }
      files.add(video);
    }
    return PhoneBackupFiles(files, release: release);
  } catch (e) {
    debugPrint('[phone_backup_library_io.dart] Cannot open ${asset.id}: $e');
    await release();
    return const PhoneBackupUnreadable();
  }
}

/// The asset's original file, and a Live Photo's video beside it, downloaded
/// from iCloud into the app's temporary folder.
Future<PhoneBackupDownload> downloadPhoneBackupAsset(
  PhoneBackupAsset asset, {
  required Future<void> canceled,
}) async {
  if (!Platform.isIOS) return const PhoneBackupDownloadFailed();
  final paths = <String>[];
  Future<void> release() => _deleteTemporaryCopies(paths);
  Future<PhoneBackupDownload> give(PhoneBackupDownload result) async {
    await release();
    return result;
  }

  try {
    final entity = _listed[asset.id] ?? await AssetEntity.fromId(asset.id);
    if (entity == null) return const PhoneBackupDownloadFailed();
    final files = <PhoneBackupFile>[];
    for (final part in [
      PhoneBackupFile.mainPart,
      if (entity.isLivePhoto) PhoneBackupFile.livePart,
    ]) {
      final isVideoOfLive = part == PhoneBackupFile.livePart;
      final fetched = await const PhoneICloudDownloads().fetch(
        asset.id,
        pairedVideo: isVideoOfLive,
        canceled: canceled,
      );
      switch (fetched) {
        case PhoneICloudFetched(:final path):
          paths.add(path);
          final file = await _open(
            part,
            File(path),
            isVideoOfLive
                ? await entity.titleAsyncWithSubtype
                : await entity.titleAsync,
            paths,
          );
          if (file == null) {
            return await give(const PhoneBackupDownloadFailed());
          }
          files.add(file);
        case PhoneICloudFailed():
          return await give(const PhoneBackupDownloadFailed());
        case PhoneICloudCanceled():
          return await give(const PhoneBackupDownloadCanceled());
        case PhoneICloudNoSpace():
          return await give(const PhoneBackupDownloadNoSpace());
      }
    }
    return PhoneBackupDownloaded(PhoneBackupFiles(files, release: release));
  } catch (e) {
    debugPrint('[phone_backup_library_io.dart] No download ${asset.id}: $e');
    return await give(const PhoneBackupDownloadFailed());
  }
}

/// The asset's thumbnail as the library makes it, a few kilobytes.
Future<Uint8List?> phoneBackupThumbnail(String assetId) async {
  if (!_isPhone) return null;
  try {
    final entity = _listed[assetId] ?? await AssetEntity.fromId(assetId);
    return await entity?.thumbnailDataWithSize(
      const ThumbnailSize.square(PhoneBackupConfig.thumbnailSize),
    );
  } catch (e) {
    debugPrint('[phone_backup_library_io.dart] No thumbnail: $e');
    return null;
  }
}

Future<PhoneBackupFile?> _open(
  String part,
  File? file,
  String title,
  List<String> paths,
) async {
  if (file == null) return null;
  paths.add(file.path);
  final source = await FileUploadChunkSource.open(file.path);
  if (source == null) return null;
  final path = file.path;
  return PhoneBackupFile(
    part: part,
    name: title.isEmpty ? path.split(Platform.pathSeparator).last : title,
    source: source,
    hash: () => sha256OfFile(path),
    path: path,
  );
}

/// Deletes those of [paths] that are copies the photo plugin exported into
/// the app's own temporary folders. A path anywhere else is the photo
/// itself, which backup never deletes.
Future<void> _deleteTemporaryCopies(List<String> paths) async {
  if (paths.isEmpty) return;
  try {
    final roots = <String>{};
    for (final dir in [Directory.systemTemp, await getTemporaryDirectory()]) {
      roots.add(_withSeparator(dir.path));
      roots.add(_withSeparator(await dir.resolveSymbolicLinks()));
    }
    for (final path in paths) {
      final file = File(path);
      if (!await file.exists()) continue;
      final resolved = await file.resolveSymbolicLinks();
      final temporary = roots.any(
        (root) => resolved.startsWith(root) || path.startsWith(root),
      );
      if (temporary) await file.delete();
    }
  } catch (e) {
    debugPrint('[phone_backup_library_io.dart] Could not tidy up: $e');
  }
}

/// [path] ending in exactly one separator, so a prefix match stops at a
/// folder boundary.
String _withSeparator(String path) {
  final separator = Platform.pathSeparator;
  return path.endsWith(separator) ? path : '$path$separator';
}

/// Removes [ids] from the library through the phone's own prompt (#4168).
///
/// iOS asks the person and moves the photos to Recently Deleted. Android 11
/// and later asks and moves them to the system trash. Android 10 and
/// earlier has no trash and would delete outright, so it is refused.
Future<PhoneFreeUpDeletion> deletePhoneBackupAssets(List<String> ids) async {
  if (!_isPhone) return const PhoneFreeUpUnsupported();
  if (ids.isEmpty) return const PhoneFreeUpDeleted([]);
  if (Platform.isIOS) {
    return PhoneFreeUpDeleted(await PhotoManager.editor.deleteWithIds(ids));
  }
  final entities = [
    for (final id in ids) ?(_listed[id] ?? await AssetEntity.fromId(id)),
  ];
  try {
    return PhoneFreeUpDeleted(
      await PhotoManager.editor.android.moveToTrash(entities),
    );
  } on PlatformException catch (e) {
    // The plugin's answer on Android 10 and earlier, which have no trash.
    debugPrint('[phone_backup_library_io.dart] No trash: $e');
    return const PhoneFreeUpUnsupported();
  }
}
