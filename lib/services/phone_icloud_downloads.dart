import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// What fetching one file from iCloud gave.
sealed class PhoneICloudFetch {
  const PhoneICloudFetch();
}

/// The whole file is in the app's temporary folder at [path], which the
/// caller deletes.
class PhoneICloudFetched extends PhoneICloudFetch {
  /// Creates the result.
  const PhoneICloudFetched(this.path);

  /// Where the file is.
  final String path;
}

/// iCloud did not hand the file over.
class PhoneICloudFailed extends PhoneICloudFetch {
  /// Creates the result.
  const PhoneICloudFailed();
}

/// The caller canceled the fetch.
class PhoneICloudCanceled extends PhoneICloudFetch {
  /// Creates the result.
  const PhoneICloudCanceled();
}

/// The file would leave the phone with less free space than asked for.
class PhoneICloudNoSpace extends PhoneICloudFetch {
  /// Creates the result.
  const PhoneICloudNoSpace();
}

/// Downloads photo library originals that are only in iCloud (#5570), over
/// the `org.autobutler.quark/phone_icloud` channel that
/// `PhoneICloudDownloads.swift` answers.
///
/// The photo plugin can fetch them too, but it cannot cancel a video, which
/// Wi-Fi only needs, and it takes a file an earlier download left half
/// written for the whole one. The native side deletes its file on anything
/// but success.
class PhoneICloudDownloads {
  /// Creates the bridge over [channel].
  const PhoneICloudDownloads([
    this._channel = const MethodChannel('org.autobutler.quark/phone_icloud'),
  ]);

  final MethodChannel _channel;

  static int _requests = 0;

  /// Fetches the file of the library's asset [assetId], or with
  /// [pairedVideo] a Live Photo's video, until [canceled] completes.
  Future<PhoneICloudFetch> fetch(
    String assetId, {
    required bool pairedVideo,
    required Future<void> canceled,
  }) async {
    final request = '${_requests++}';
    var isDone = false;
    unawaited(
      canceled.then((_) async {
        if (isDone) return;
        try {
          await _channel.invokeMethod<void>('cancel', {'request': request});
        } on PlatformException catch (e) {
          debugPrint('[phone_icloud_downloads.dart] Cannot cancel: $e');
        } on MissingPluginException {
          return;
        }
      }),
    );
    try {
      final path = await _channel.invokeMethod<String>('download', {
        'request': request,
        'id': assetId,
        'pairedVideo': pairedVideo,
        'minFreeBytes': PhoneBackupConfig.iCloudMinFreeBytes,
      });
      return path == null
          ? const PhoneICloudFailed()
          : PhoneICloudFetched(path);
    } on PlatformException catch (e) {
      debugPrint('[phone_icloud_downloads.dart] $assetId: $e');
      return switch (e.code) {
        'canceled' => const PhoneICloudCanceled(),
        'no_space' => const PhoneICloudNoSpace(),
        _ => const PhoneICloudFailed(),
      };
    } on MissingPluginException {
      return const PhoneICloudFailed();
    } finally {
      isDone = true;
    }
  }
}
