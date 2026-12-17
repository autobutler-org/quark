import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/utils/app_log_config.dart';
import 'package:share_plus/share_plus.dart';

/// Resolves the temporary directory where the scrubbed log file is staged
/// before handing it to the system share menu. A test swaps it for a temp dir.
@visibleForTesting
Future<Directory> Function() appLogShareDirectory = _defaultShareDirectory;

/// Opens the system share menu for [shareAppLogsPlatform]. A test swaps it so
/// no native share sheet runs.
@visibleForTesting
Future<ShareResult> Function(ShareParams params) appLogShareThroughSystem =
    SharePlus.instance.share;

Future<Directory> _defaultShareDirectory() async => Directory(
  '${(await getTemporaryDirectory()).path}/${AppLogConfig.shareDirectoryName}',
);

/// Writes the scrubbed [text] to `<temp>/quark_app_log_share/quark-app-logs.txt`
/// and opens the system share menu (#4927).
///
/// Reuses one file path in OS temp storage so previous shares do not pile up
/// on disk while still giving the chosen email or messaging app time to read
/// the attachment after the share menu returns.
Future<void> shareAppLogsPlatform(String text, {required Rect origin}) async {
  final dir = await appLogShareDirectory();
  await dir.create(recursive: true);
  final file = File('${dir.path}/${AppLogConfig.exportFileName}');
  await file.writeAsBytes(utf8.encode(text), flush: true);
  final result = await appLogShareThroughSystem(
    ShareParams(
      files: [
        XFile(
          file.path,
          mimeType: 'text/plain',
          name: AppLogConfig.exportFileName,
        ),
      ],
      subject: AppLogConfig.shareSubject,
      sharePositionOrigin: origin == Rect.zero ? null : origin,
    ),
  );
  if (result.status == ShareResultStatus.unavailable) {
    throw StateError('System share menu is unavailable');
  }
}
