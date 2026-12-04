import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/download_destination.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/phone_gallery.dart';
import 'package:quark/utils/phone_backup_config.dart';

bool get _isPhone => Platform.isIOS || Platform.isAndroid;

/// Pictures and videos on Android. iOS reads [IosAccessLevel] instead.
const _android = AndroidPermission(
  type: RequestType.common,
  mediaLocation: false,
);

/// iOS and Android: full or limited access already lets the app add, so
/// only a phone that has granted neither is asked, and on iOS only for
/// add-only access, which is all a save needs.
Future<bool> requestGalleryAddAccess() async {
  if (!_isPhone) return false;
  final current = await PhotoManager.getPermissionState(
    requestOption: const PermissionRequestOption(androidPermission: _android),
  );
  if (current.hasAccess) return true;
  final asked = await PhotoManager.requestPermissionExtend(
    requestOption: const PermissionRequestOption(
      iosAccessLevel: IosAccessLevel.addOnly,
      androidPermission: _android,
    ),
  );
  return asked.hasAccess;
}

/// The library's "all" album by creation date, when the app may read it.
/// Listing opens no file; an asset's size is asked only when its date
/// matches a photo being saved.
Future<PhoneGalleryIndex> openGalleryIndex() async {
  if (!_isPhone) return const EmptyPhoneGalleryIndex();
  try {
    final state = await PhotoManager.getPermissionState(
      requestOption: const PermissionRequestOption(androidPermission: _android),
    );
    if (!state.hasAccess) return const EmptyPhoneGalleryIndex();
    final albums = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.common,
    );
    final listed = <String, AssetEntity>{};
    if (albums.isNotEmpty) {
      for (var page = 0; ; page++) {
        final entities = await albums.first.getAssetListPaged(
          page: page,
          size: PhoneBackupConfig.listPageSize,
        );
        for (final entity in entities) {
          listed[entity.id] = entity;
        }
        if (entities.length < PhoneBackupConfig.listPageSize) break;
      }
    }
    return DatedPhoneGalleryIndex(
      created: [
        for (final entity in listed.values)
          (id: entity.id, created: entity.createDateTime),
      ],
      sizeOf: (id) async {
        try {
          return await listed[id]?.fileSize;
        } catch (_) {
          return null;
        }
      },
    );
  } catch (e) {
    debugPrint('[phone_gallery_io.dart] Cannot read the library: $e');
    return const EmptyPhoneGalleryIndex();
  }
}

/// Streams the file to a temporary folder of its own and gives it [name],
/// since the library reads the format from the extension.
Future<PhoneGalleryFile> downloadForGallery(
  String serial,
  String path,
  String name,
) async {
  final downloaded = await FilesService.downloadToTemporaryFile(
    path,
    serial: serial.isEmpty ? null : serial,
  );
  try {
    final source = File(downloaded.path);
    final named = await source.rename('${source.parent.path}/$name');
    return PhoneGalleryFile(path: named.path, delete: downloaded.delete);
  } catch (_) {
    await downloaded.delete();
    rethrow;
  }
}

/// Streams the file at [path] through SHA-256 on another isolate, so hashing
/// a long video neither holds it in memory nor stalls the screen.
Future<String> sha256OfFile(String path) => Isolate.run(
  () async => (await sha256.bind(File(path).openRead()).first).toString(),
);

/// Adds [save] to Apple Photos or the Android gallery.
///
/// The file goes in as it is, so its EXIF, capture date included, stays
/// inside it. The asset's own creation date is set to [PhoneGallerySave.takenAt]
/// as well, which is what iOS sorts by.
Future<String> saveToGallery(PhoneGallerySave save) async {
  final takenAt = save.takenAt;
  final live = save.liveVideo;
  if (live != null && Platform.isIOS) {
    final dot = save.name.lastIndexOf('.');
    final entity = await PhotoManager.editor.darwin.saveLivePhoto(
      imageFile: File(save.file.path),
      videoFile: File(live.path),
      title: dot > 0 ? save.name.substring(0, dot) : save.name,
    );
    if (takenAt != null) {
      try {
        await PhotoManager.editor.darwin.updateCreationDate(
          entity: entity,
          creationDate: takenAt,
        );
      } catch (e) {
        // Add-only access may not change an asset; the EXIF still dates it.
        debugPrint('[phone_gallery_io.dart] Creation date not set: $e');
      }
    }
    return entity.id;
  }
  final id = await _saveOne(save.file.path, save.name, takenAt);
  if (live != null) {
    await _saveOne(live.path, save.liveVideoName ?? save.name, takenAt);
  }
  return id;
}

Future<String> _saveOne(String path, String name, DateTime? takenAt) async {
  final entity = switch (downloadDestinationFor(name)) {
    DownloadDestination.photoLibraryImage =>
      await PhotoManager.editor.saveImageWithPath(
        path,
        title: name,
        creationDate: takenAt,
      ),
    DownloadDestination.photoLibraryVideo =>
      await PhotoManager.editor.saveVideo(
        File(path),
        title: name,
        creationDate: takenAt,
      ),
    DownloadDestination.files => throw UnsupportedError(
      'The photo library does not take $name',
    ),
  };
  return entity.id;
}
