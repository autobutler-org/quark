import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/generic_file_viewer_open_stub.dart'
    if (dart.library.io) 'package:quark/pages/generic_file_viewer_open_native.dart'
    as native_open;
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_jpeg_download.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark/utils/error_text.dart';

/// Saves the file at [path] to this device and reports the outcome in a snack
/// bar: that it downloaded, or why it could not. Canceling the save dialog says
/// nothing (#3160).
///
/// The viewers that offer Download share this, so the action reads the same
/// in each. [serial] is the device the file is on; null lets the Quark pick.
/// A photo loses what [strip] names, by default the account's choice
/// (#4177), and the message says when its location could not be removed.
/// The save goes through [saveViewedFile].
///
/// A Quark document, spreadsheet or presentation goes through [downloadCopy]
/// instead, which saves a file other apps open (#5875).
Future<void> downloadViewedFile(
  BuildContext context, {
  required String path,
  required String? serial,
  required String name,
  DownloadStrip? strip,
}) async {
  if (CopyFormat.forDownload(path).isNotEmpty) {
    return downloadCopy(context, path: path, serial: serial);
  }
  final messenger = ScaffoldMessenger.of(context);
  String message;
  try {
    final saved = await saveViewedFile(
      path,
      serial: serial,
      fileName: name,
      strip: strip,
    );
    if (saved == null) return;
    message = saved.locationKept
        ? Errors.locationNotRemoved(name)
        : 'Downloaded $name';
  } catch (e) {
    message = Errors.message(e, 'download the file');
  }
  messenger.showSnackBar(SnackBar(content: Text(message)));
}

/// "Download as JPEG" for the HEIC photo at [path] (#4188), reported the way
/// [downloadViewedFile] reports: the JPEG it saved, or, when this device
/// could not convert it, that the original was saved instead and why.
/// Canceling the save dialog says nothing. The JPEG's EXIF loses what [strip]
/// names, by default the account's choice (#4496).
Future<void> downloadViewedPhotoAsJpeg(
  BuildContext context, {
  required String path,
  required String? serial,
  required String name,
  DownloadStrip? strip,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final choice = strip ?? AppSettings.instance.downloadStrip;
  String message;
  try {
    final saved = await savePhotoAsJpeg(
      path: path,
      serial: serial,
      name: name,
      strip: choice,
    );
    if (saved.savedAt == null) return;
    message = saved.converted
        ? 'Downloaded ${saved.fileName}'
        : Errors.jpegConversionUnavailable(
            name,
            locationKept: choice.keepsLocationOf(name),
          );
  } catch (e) {
    message = Errors.message(e, 'download the photo');
  }
  messenger.showSnackBar(SnackBar(content: Text(message)));
}

/// Download for the photo at [path], in the format chosen in Settings
/// (#4188): [downloadViewedPhotoAsJpeg] when [downloadsAsJpeg] says so,
/// [downloadViewedFile] otherwise. [otherFormat] picks the other one, for the
/// menu entry beside Download ([otherFormatDownloadLabel]). [strip] is what
/// the photo loses, by default the account's choice; the menu's "Download
/// with location" passes it flipped (#4496).
Future<void> downloadViewedPhoto(
  BuildContext context, {
  required String path,
  required String? serial,
  required String name,
  bool otherFormat = false,
  DownloadStrip? strip,
}) {
  final download = downloadsAsJpeg(name) != otherFormat
      ? downloadViewedPhotoAsJpeg
      : downloadViewedFile;
  return download(
    context,
    path: path,
    serial: serial,
    name: name,
    strip: strip,
  );
}

/// The menu entry beside Download that flips, for one download of the photo
/// [name], whether it keeps its location (#4496): its label, "Download with
/// location" while [strip] (by default the account's choice) removes it and
/// "Download without location" while it keeps it, and the choice to download
/// with. Null when a plain Download of [name] could not lose its location
/// anyway: a type the Quark cannot strip that Download does not convert to
/// JPEG on this device ([downloadsAsJpeg]).
({String label, DownloadStrip strip})? flippedLocationDownload(
  String name, {
  DownloadStrip? strip,
}) {
  if (!canRemoveLocation(name) && !downloadsAsJpeg(name)) return null;
  final choice = strip ?? AppSettings.instance.downloadStrip;
  return (
    label: choice.location
        ? 'Download with location'
        : 'Download without location',
    strip: choice.withLocation(!choice.location),
  );
}

/// What [downloadViewedPhotoAsJpeg] converts and saves with. A test, which
/// has no Quark or decoder, swaps it.
@visibleForTesting
Future<PhotoJpegDownload> Function({
  required String path,
  required String? serial,
  required String name,
  DownloadStrip? strip,
})
savePhotoAsJpeg = downloadPhotoAsJpeg;

/// What [downloadViewedFile] saves with: returns where the file landed and
/// whether its location stayed, or null when the user canceled. A test, which
/// has no save dialog, swaps it.
@visibleForTesting
Future<SavedDownload?> Function(
  String path, {
  String? serial,
  String? fileName,
  DownloadStrip? strip,
})
saveViewedFile = FilesService.saveFile;

/// Hands the file at [path] to whichever app the system picks for it, and
/// reports in a snack bar when that fails. Not available on web.
Future<void> openViewedFileWithSystem(
  BuildContext context, {
  required String path,
  required String? serial,
  required String name,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  String message;
  try {
    final local = await FilesService.downloadForOpenWith(
      path,
      serial: serial,
      fileName: name,
    );
    message = await native_open.openFileWithSystem(local);
  } catch (e) {
    message = Errors.message(e, 'open the file');
  }
  if (message.isNotEmpty) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Whether this app has a system share menu that takes a file: on Android, iOS,
/// macOS and Windows. Not on Linux, whose share menu takes only text, nor on
/// the web, where the browser decides (`browserSending`).
bool get hasFileShareMenu =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      TargetPlatform.fuchsia || TargetPlatform.linux => false,
    };
