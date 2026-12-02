import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/models/photo_backup_device.dart';

/// How many photos this device's own library holds and when the newest was
/// made, for the backup check to compare against the Quark (#3569).
///
/// Null wherever the app cannot know: on the web and on a computer, which
/// have no photo library to ask, and on a phone until the person has allowed
/// the whole library. A phone that shares only chosen photos would give a
/// count of those alone, so it counts as unknown too.
///
/// With [prompt] the phone asks for access if it has not yet; without, it
/// only reads what was already allowed.
Future<DeviceLibrary?> readDevicePhotoLibrary({bool prompt = false}) async {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS)) {
    return null;
  }
  final permission = prompt
      ? await PhotoManager.requestPermissionExtend()
      : await PhotoManager.getPermissionState(
          requestOption: const PermissionRequestOption(),
        );
  if (permission != PermissionState.authorized) return null;
  final paths = await PhotoManager.getAssetPathList(
    onlyAll: true,
    type: RequestType.image,
    filterOption: FilterOptionGroup(orders: const [OrderOption()]),
  );
  if (paths.isEmpty) return const DeviceLibrary(count: 0);
  final all = paths.first;
  final count = await all.assetCountAsync;
  if (count == 0) return const DeviceLibrary(count: 0);
  // Newest first, by the order asked for above.
  final newest = await all.getAssetListRange(start: 0, end: 1);
  return DeviceLibrary(
    count: count,
    newestAt: newest.isEmpty ? null : newest.first.createDateTime,
  );
}
